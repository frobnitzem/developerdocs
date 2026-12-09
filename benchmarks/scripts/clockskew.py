#!/usr/bin/env python3
"""Measure this host's clock offset relative to the collector's clock.

    clockskew.py HOST:PORT --name laptop [--n 200] [--out clock_laptop.json]

offset = server_time - (t0 + t1)/2, taken from the sample with the smallest
round trip.  bound = rtt_min/2.  Add `offset` to a local timestamp to get
reference-clock time.  Run before and after every test, through the same
tunnel the data will use.
"""
import argparse
import json
import socket
import time


def measure(host: str, port: int, n: int):
    samples = []
    with socket.create_connection((host, port), timeout=10) as s:
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        f = s.makefile("rwb", buffering=0)
        f.write(b'{"op": "ping"}\n')  # selects ping mode; also the first sample
        for _ in range(n):
            t0 = time.time()
            f.write(b"x\n")
            line = f.readline()
            t1 = time.time()
            if not line:
                raise ConnectionError("collector closed the connection")
            if "t" not in (reply := json.loads(line)):
                raise ValueError(reply)
            samples.append((t1 - t0, reply["t"] - (t0 + t1) / 2))
    rtt, offset = min(samples)
    rtts = sorted(r for r, _ in samples)
    return {
        "offset": offset,
        "bound": rtt / 2,
        "rtt_min": rtt,
        "rtt_median": rtts[len(rtts) // 2],
        "n": len(samples),
    }


def main():
    p = argparse.ArgumentParser()
    p.add_argument("server", help="HOST:PORT of collector.py")
    p.add_argument("--name", required=True, help="name of this host in results")
    p.add_argument("--n", type=int, default=200)
    p.add_argument("--out")
    args = p.parse_args()
    host, _, port = args.server.rpartition(":")
    res = measure(host, int(port), args.n)
    res.update(host=args.name, measured_at=time.time(), server=args.server)
    text = json.dumps(res)
    print(text)
    if args.out:
        with open(args.out, "w") as f:
            f.write(text + "\n")


if __name__ == "__main__":
    main()
