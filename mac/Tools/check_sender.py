#!/usr/bin/env python3
"""Inspect a v2 sender and record one display's Annex-B HEVC stream."""
import argparse
from contextlib import ExitStack
import json
from pathlib import Path
import re
import select
import socket
import struct
import time


def exact(sock, count):
    data = bytearray(count)
    view = memoryview(data)
    while view:
        got = sock.recv_into(view)
        if not got:
            raise EOFError("sender disconnected")
        view = view[got:]
    return data


def message(sock):
    size, tag = struct.unpack(">IB", exact(sock, 5))
    if not 1 <= size <= 128 * 1024 * 1024:
        raise ValueError(f"invalid message size {size}")
    return tag, exact(sock, size - 1)


def nal_types(annex_b):
    units = re.split(b"\x00\x00(?:\x00)?\x01", annex_b)
    if units[0] or len(units) < 2 or any(len(unit) < 2 for unit in units[1:]):
        raise ValueError("invalid Annex-B access unit")
    return [unit[0] >> 1 & 63 for unit in units[1:]]


def run(args):
    with ExitStack() as stack:
        sock = stack.enter_context(socket.create_connection(("127.0.0.1", args.port), timeout=10))
        tag, payload = message(sock)
        if tag != 1 or json.loads(payload) != {"version": 2}:
            raise ValueError("expected HELLO v2")
        tag, payload = message(sock)
        if tag != 2:
            raise ValueError("expected DISPLAYS")
        displays = json.loads(payload)
        if args.display is None:
            print(json.dumps(displays, ensure_ascii=False, indent=2))
            return
        if args.display not in [d["id"] for d in displays]:
            raise ValueError("display absent from DISPLAYS")
        output = stack.enter_context(args.save.open("wb")) if args.save else None
        sock.sendall(struct.pack(">IBI", 5, 0x10, args.display))
        start = time.monotonic()
        deadline = start + args.seconds
        frames = idrs = total = largest = 0
        have_format = False
        need_idr = True
        while (remaining := deadline - time.monotonic()) > 0:
            if not select.select([sock], [], [], remaining)[0]:
                break
            tag, payload = message(sock)
            if tag == 2:
                continue
            display, = struct.unpack_from(">I", payload)
            if display != args.display:
                raise ValueError(f"unexpected display {display}")
            if tag == 3:
                width, height = struct.unpack_from(">HH", payload, 4)
                data = payload[8:]
                if nal_types(data) != [32, 33, 34]:
                    raise ValueError("expected VPS, SPS, PPS")
                have_format = need_idr = True
                print(f"VIDEO_FORMAT display={display} pixels={width}x{height} csd_bytes={len(data)}", flush=True)
            elif tag == 4:
                seq, micros, flags = struct.unpack_from(">IQB", payload, 4)
                data = payload[17:]
                idr = bool(flags & 1)
                if not have_format or (need_idr and not idr):
                    raise ValueError("expected VIDEO_FORMAT followed by IDR")
                if idr != any(t in (19, 20) for t in nal_types(data)):
                    raise ValueError("IDR flag differs from HEVC NAL type")
                need_idr = False
                frames += 1
                idrs += int(idr)
                total += len(data)
                largest = max(largest, len(data))
                print(f"VIDEO_FRAME seq={seq} capture_us={micros} bytes={len(data)} idr={int(idr)}", flush=True)
            elif tag == 5:
                raise ValueError("DISPLAY_GONE")
            else:
                raise ValueError(f"unexpected message {tag}")
            if output:
                output.write(data)
        if not frames:
            raise TimeoutError("subscription produced no frames")
        elapsed = time.monotonic() - start
        print(f"seconds={elapsed:.2f} frames={frames} fps={frames/elapsed:.2f} idr={idrs} "
              f"avg_bytes={total/frames:.0f} max_bytes={largest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=47380)
    parser.add_argument("--display", type=int, help="CGDirectDisplayID; omit to list")
    parser.add_argument("--seconds", type=float, default=10)
    parser.add_argument("--save", type=Path, help="write Annex-B .h265")
    run(parser.parse_args())
