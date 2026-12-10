#!/usr/bin/env python3
"""Forward fastcache metrics to a timing sink.

    gather_fastcache.py --cache-id 12345 --timing tcp://HOST:30777/RUN

Run on the cache host (the metrics sockets are ipc).  Subscribes to

    ipc://<dir>/fastcache-metrics-receiver-<id>    -> src fastcache.in,  ev rx
    ipc://<dir>/fastcache-metrics-sender-<id>      -> src fastcache.out, ev tx

fastcache (type 4, "metrics": true) publishes, every `metrics_interval`
messages, {"type", "timestamp" (ms, cache host clock), "rc_count" (bytes
since the last message), "msg_count", "metrics_count"}.  The counters are
increments, so cumulative curves are running sums.  A final partial
interval is never published; use "metrics_interval": 1 for short tests.

Records: {"ts" (the cache's timestamp, seconds), "rts" (when this process
received it), "bytes", "n", "seq", ...}.  Start this before the cache; ipc
connects lazily.  Exits on SIGTERM/SIGINT, or after --idle seconds without
a message once one has arrived.
"""
import argparse
import json
import signal
import time

import zmq

from sink import open_sink

ROLES = {"receiver": ("fastcache.in", "rx"), "sender": ("fastcache.out", "tx")}


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--cache-id", type=int, required=True)
    p.add_argument("--timing", required=True, help="FILE, '-', or tcp://HOST:PORT/RUN")
    p.add_argument("--ipc-dir", default="/tmp")
    p.add_argument("--idle", type=float, default=0.0,
                   help="exit this many seconds after the last message (0: never)")
    args = p.parse_args()

    emits = {r: open_sink(args.timing, src) for r, (src, _) in ROLES.items()}
    ctx = zmq.Context()
    poller = zmq.Poller()
    socks = {}
    for role in ROLES:
        s = ctx.socket(zmq.SUB)
        s.setsockopt(zmq.SUBSCRIBE, b"")
        s.connect(f"ipc://{args.ipc_dir}/fastcache-metrics-{role}-{args.cache_id}")
        poller.register(s, zmq.POLLIN)
        socks[s] = role

    stop = False

    def handler(*_):
        nonlocal stop
        stop = True

    signal.signal(signal.SIGTERM, handler)
    signal.signal(signal.SIGINT, handler)

    for e in emits.values():
        e("start", cache_id=args.cache_id)
    last = None
    while not stop:
        for s, _ in poller.poll(500):
            m = json.loads(s.recv())
            role = socks[s]
            _, ev = ROLES[role]
            emits[role](ev, ts=m["timestamp"] / 1000.0, rts=time.time(),
                        bytes=m["rc_count"], n=m["msg_count"], seq=m["metrics_count"])
            last = time.time()
        if args.idle and last is not None and time.time() - last > args.idle:
            break
    for e in emits.values():
        e("stop")


if __name__ == "__main__":
    main()
