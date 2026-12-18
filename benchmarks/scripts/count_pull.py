#!/usr/bin/env python3
"""Diagnostic consumer: `lclstream get`, but with a minimal receiver.

    python count_pull.py --mtls --ndial 16 --server URL --timing T CONFIG

Takes the same arguments as `lclstream get`; only the receiving side differs.
It opens NDIAL PULL sockets, reads until nothing arrives for IDLE seconds
(env COUNT_PULL_IDLE, default 20), and never calls disconnect() or reads the
monitor.  It reports messages and bytes per socket on stderr.  If this
receives everything `lclstream get` loses, the loss is in lclstream's puller;
if it loses the same messages, the loss is upstream of the consumer.
"""
import os
import sys
import time

import zmq
import lclstream.lclstream as m


def count_pull(dial, ndial, timing=None, **_):
    idle = float(os.environ.get("COUNT_PULL_IDLE", "20"))
    ctx = zmq.Context.instance()
    socks = [ctx.socket(zmq.PULL) for _ in range(max(ndial, 1))]
    poller = zmq.Poller()
    for s in socks:
        s.connect(dial)
        poller.register(s, zmq.POLLIN)
    n = [0] * len(socks)
    nbytes = [0] * len(socks)
    t0 = last = time.time()
    while True:
        ready = dict(poller.poll(1000))
        for i, s in enumerate(socks):
            while s in ready:
                try:
                    b = s.recv(flags=zmq.NOBLOCK)
                except zmq.Again:
                    break
                n[i] += 1
                nbytes[i] += len(b)
                last = time.time()
        if sum(n) and time.time() - last > idle:
            break
    print(f"count_pull: {sum(n)} messages, {sum(nbytes)} bytes in "
          f"{last - t0:.1f} s; per socket {n}", file=sys.stderr)


if __name__ == "__main__":
    m.pull = count_pull
    m.app()
