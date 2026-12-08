#!/usr/bin/env python3
"""Check a local qw-sender handshake, decode a PNG, and optionally exercise input."""
import argparse
import hashlib
import json
from pathlib import Path
import select
import socket
import struct
import subprocess
import tempfile
import time


def exact(sock, length):
    data = bytearray()
    while len(data) < length:
        chunk = sock.recv(min(65536, length - len(data)))
        if not chunk:
            raise EOFError("sender disconnected")
        data.extend(chunk)
    return bytes(data)


def message(sock):
    length, = struct.unpack(">I", exact(sock, 4))
    if length < 1:
        raise ValueError("empty message")
    kind = exact(sock, 1)[0]
    return kind, exact(sock, length - 1)


def send(sock, kind, payload):
    sock.sendall(struct.pack(">IB", len(payload) + 1, kind) + payload)


def handshake(sock):
    kind, payload = message(sock)
    if kind != 0x01 or json.loads(payload) != {"version": 1}:
        raise ValueError("expected HELLO v1")
    kind, payload = message(sock)
    if kind != 0x02:
        raise ValueError("expected WINDOWS")
    return json.loads(payload)


def decode(png, width, height):
    if png[:8] != b"\x89PNG\r\n\x1a\n" or struct.unpack_from(">II", png, 16) != (width, height):
        raise ValueError("PNG dimensions differ from FRAME header")
    # Converting to BMP forces macOS ImageIO to decode the actual pixel data.
    with tempfile.TemporaryDirectory() as directory:
        src, dst = Path(directory, "frame.png"), Path(directory, "decoded.bmp")
        src.write_bytes(png)
        subprocess.run(["/usr/bin/sips", "-s", "format", "bmp", src, "--out", dst],
                       check=True, stdout=subprocess.DEVNULL)
        bitmap = dst.read_bytes()
        if bitmap[:2] != b"BM" or len(bitmap) < width * height:
            raise ValueError("incomplete decoded image")


def run(args):
    with socket.create_connection(("127.0.0.1", args.port), timeout=10) as sock:
        windows = handshake(sock)
        print(f"HELLO version=1 WINDOWS count={len(windows)}", flush=True)
        if args.window is None:
            print(json.dumps(windows, ensure_ascii=False, indent=2))
            return
        window = next((w for w in windows if w["id"] == args.window), None)
        if window is None:
            raise ValueError(f"window {args.window} is unavailable")
        send(sock, 0x10, struct.pack(">I", args.window))
        start = time.monotonic()
        last_seq = None
        count = 0
        deadline = start + 10
        while True:
            remaining = max(0, deadline - time.monotonic())
            if not select.select([sock], [], [], remaining)[0]:
                if not count:
                    raise TimeoutError("no initial FRAME")
                break
            kind, payload = message(sock)
            if kind == 0x02:
                print(f"WINDOWS count={len(json.loads(payload))}", flush=True)
                continue
            if kind == 0x04:
                print(f"CLOSED window={struct.unpack('>I', payload)[0]}", flush=True)
                if not count:
                    raise ValueError("window closed before first FRAME")
                break
            if kind != 0x03:
                raise ValueError(f"unexpected type {kind}")
            wid, seq, width, height = struct.unpack_from(">IIHH", payload)
            if wid != args.window or (last_seq is not None and seq <= last_seq):
                raise ValueError("unexpected window or non-increasing frame sequence")
            png = payload[12:]
            if count == 0:
                decode(png, width, height)
                if args.save:
                    args.save.write_bytes(png)
                if args.input:
                    for action in (0, 2):
                        send(sock, 0x11, struct.pack(">IBBff", wid, action, 0, 0.5, 0.5))
                    send(sock, 0x12, struct.pack(">Iffff", wid, 0.5, 0.5, 0, 48))
                deadline = time.monotonic() + args.watch
            count += 1
            last_seq = seq
            digest = hashlib.sha256(png).hexdigest()[:16]
            print(f"FRAME t={time.monotonic()-start:.3f} window={wid} seq={seq} "
                  f"pixels={width}x{height} png_bytes={len(png)} sha256={digest}", flush=True)
            if time.monotonic() >= deadline:
                break
        print(f"frames={count}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=47390)
    parser.add_argument("--window", type=int, help="CGWindowID; omit to print WINDOWS")
    parser.add_argument("--input", action="store_true", help="send a center click and 48-point downward scroll")
    parser.add_argument("--watch", type=float, default=0, help="seconds to observe after the first frame")
    parser.add_argument("--save", type=Path, help="write the first decoded and verified PNG here")
    run(parser.parse_args())
