#!/usr/bin/env python3
"""Timing collector: clock pings and JSON-line sinks on one TCP port.

    collector.py [--port 30777] [--out DIR]

Protocol: line-oriented.  The first line selects the mode.

    {"op": "ping"}                      -> replies {"t": time.time()} to every
                                           line received afterwards.
    {"op": "log", "run": R, "src": S, "host": H}
                                        -> every later line is appended to
                                           DIR/R/raw/S.H.jsonl as received.

Standard library only, so it runs on any host.
"""
import argparse
import asyncio
import json
import re
import time
from pathlib import Path

SAFE = re.compile(r"^[A-Za-z0-9_.-]{1,64}$")


async def handle(reader, writer, out: Path):
    peer = writer.get_extra_info("peername")
    try:
        first = await reader.readline()
        if not first.strip():
            return  # a bare TCP probe (e.g. wait_port) sends nothing useful
        hello = json.loads(first)
        op = hello.get("op")
        if op == "ping":
            # Reply as soon as the line is read; no work between recv and send.
            while True:
                line = await reader.readline()
                if not line:
                    break
                writer.write(b'{"t": %.9f}\n' % time.time())
                await writer.drain()
        elif op == "log":
            fields = [str(hello.get(k, "")) for k in ("run", "src", "host")]
            if not all(SAFE.match(f) for f in fields):
                writer.write(b'{"error": "bad run/src/host"}\n')
                await writer.drain()
                return
            run, src, host = fields
            d = out / run / "raw"
            d.mkdir(parents=True, exist_ok=True)
            with open(d / f"{src}.{host}.jsonl", "ab") as f:
                while True:
                    line = await reader.readline()
                    if not line:
                        break
                    f.write(line if line.endswith(b"\n") else line + b"\n")
                    f.flush()
        else:
            writer.write(b'{"error": "unknown op"}\n')
            await writer.drain()
    except (json.JSONDecodeError, ConnectionError) as e:
        print(f"{peer}: {e!r}", flush=True)
    finally:
        writer.close()


async def main_async(args):
    out = Path(args.out)
    server = await asyncio.start_server(
        lambda r, w: handle(r, w, out), args.bind, args.port
    )
    print(f"collector on {args.bind}:{args.port}, writing {out}", flush=True)
    async with server:
        await server.serve_forever()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--bind", default="0.0.0.0")
    p.add_argument("--port", type=int, default=30777)
    p.add_argument("--out", default="collected")
    args = p.parse_args()
    try:
        asyncio.run(main_async(args))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
