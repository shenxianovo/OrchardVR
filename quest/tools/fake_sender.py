"""Quest Windows protocol v1 loopback sender. Run with python3 -I."""
import argparse
import asyncio
import json
import struct
import time
import zlib

WINDOWS = [
    dict(id=101, app="Terminal", bundleId="dev.fake.terminal", title="Build monitor",
         width=800, height=500, scale=1.0),
    dict(id=202, app="Preview", bundleId="dev.fake.preview", title="Portrait counter",
         width=400, height=600, scale=1.0),
]

DIGITS = [
    ("111", "101", "101", "101", "111"), ("010", "110", "010", "010", "111"),
    ("111", "001", "111", "100", "111"), ("111", "001", "111", "001", "111"),
    ("101", "101", "111", "001", "001"), ("111", "100", "111", "001", "111"),
    ("111", "100", "111", "101", "111"), ("111", "001", "001", "001", "001"),
    ("111", "101", "111", "101", "111"), ("111", "101", "111", "001", "111"),
]


def png(width, height, digit, accent):
    def chunk(name, data):
        return (struct.pack(">I", len(data)) + name + data
                + struct.pack(">I", zlib.crc32(name + data)))

    cell = min(width, height) // 10
    left, top = (width - 3 * cell) // 2, (height - 5 * cell) // 2
    rows = bytearray()
    for y in range(height):
        row = bytearray(width)
        if y < 4 or y >= height - 4:
            row[:] = b'\x01' * width
        else:
            row[:4] = row[-4:] = b'\x01' * 4
        if top <= y < top + 5 * cell:
            for x, bit in enumerate(DIGITS[digit][(y - top) // cell]):
                if bit == "1":
                    row[left + x * cell:left + (x + 1) * cell] = b'\x02' * cell
        rows.append(0)  # PNG filter: none
        rows.extend(row)
    header = struct.pack(">IIBBBBB", width, height, 8, 3, 0, 0, 0)
    palette = bytes((23, 35, 45, *accent, 237, 243, 250))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b"IHDR", header) + chunk(b"PLTE", palette)
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def packet(kind, payload):
    return struct.pack(">IB", 1 + len(payload), kind) + payload


async def serve(port):
    start = time.monotonic()
    clips = {}
    for window, accent in zip(WINDOWS, [(76, 208, 162), (238, 160, 60)]):
        w, h = window["width"], window["height"]
        clips[window["id"]] = (w, h, [png(w, h, n, accent) for n in range(10)])

    async def client(reader, writer):
        peer = writer.get_extra_info("peername")
        print(f"connected {peer}", flush=True)
        subscription = None

        async def frames(window_id):
            w, h, clip = clips[window_id]
            while True:
                seq = int((time.monotonic() - start) * 5)
                data = struct.pack(">IIHH", window_id, seq, w, h) + clip[seq % 10]
                writer.write(packet(3, data))
                await writer.drain()
                await asyncio.sleep(0.2)

        async def stop_frames():
            if subscription is not None:
                subscription.cancel()
                await asyncio.gather(subscription, return_exceptions=True)

        try:
            writer.write(packet(1, b'{"version":1}') + packet(2, json.dumps(WINDOWS).encode()))
            await writer.drain()
            while True:
                size, kind = struct.unpack(">IB", await reader.readexactly(5))
                expected = {0x10: 5, 0x11: 15, 0x12: 21}
                if size != expected.get(kind):
                    raise ValueError(f"unknown type/length {kind}/{size}")
                data = await reader.readexactly(size - 1)
                if kind == 0x10:
                    window_id, = struct.unpack(">I", data)
                    print(f"SUBSCRIBE id={window_id} peer={peer}", flush=True)
                    await stop_frames()
                    subscription = None
                    if window_id in clips:
                        subscription = asyncio.create_task(frames(window_id))
                    else:
                        writer.write(packet(4, data))
                        await writer.drain()
                elif kind == 0x11:
                    wid, action, button, x, y = struct.unpack(">IBBff", data)
                    print(f"POINTER id={wid} action={action} button={button} x={x:.4f} y={y:.4f}", flush=True)
                else:
                    wid, x, y, dx, dy = struct.unpack(">Iffff", data)
                    print(f"SCROLL id={wid} x={x:.4f} y={y:.4f} dx={dx:g} dy={dy:g}", flush=True)
        except (asyncio.IncompleteReadError, ConnectionError, ValueError) as error:
            print(f"disconnected {peer}: {error}", flush=True)
        finally:
            await stop_frames()
            writer.close()

    async with await asyncio.start_server(client, "127.0.0.1", port) as server:
        print(f"listening 127.0.0.1:{port}", flush=True)
        await server.serve_forever()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", default=47381, type=int)
    try:
        asyncio.run(serve(parser.parse_args().port))
    except KeyboardInterrupt:
        pass
