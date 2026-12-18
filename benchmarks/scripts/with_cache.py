#!/usr/bin/env python3
"""Run a fastcache between a producer and a consumer.

    with_cache.py [--in-port N] [--out-port N] [--public-ip IP] PRODUCER CONSUMER

PRODUCER and CONSUMER are command strings.  The producer gets SEND_URL (the
cache's input) appended as its last argument, the consumer gets RECV_URL (the
cache's output).  The consumer starts first so its dial is complete before the
producer connects.  Reports to the timing collector through
$LCLSTREAM_TIMING, which collected.py sets.  Exit status is non-zero if any
part failed.

Environment: FASTCACHE_BIN, PUBLIC_IP (the address consumers dial).
"""
import argparse
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SRC = HERE.parents[2]


def python():
    exe = shutil.which("lclstream")
    return str(Path(exe).parent / "python") if exe else sys.executable


def wait_for(path, text, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if text in Path(path).read_text():
            return
        time.sleep(0.2)
    sys.exit(f"with_cache: '{text}' not seen in {path}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--in-port", type=int, default=31001)
    ap.add_argument("--out-port", type=int, default=31002)
    ap.add_argument("--public-ip", default=os.environ.get("PUBLIC_IP", "127.0.0.1"))
    ap.add_argument("--cache-id", type=int, default=12345)
    ap.add_argument("--hwm", type=int, default=10)
    ap.add_argument("--settle", type=float, default=2.0)
    ap.add_argument("producer")
    ap.add_argument("consumer")
    a = ap.parse_args()
    fastcache = os.environ.get("FASTCACHE_BIN", str(SRC / "fastcache/lclstream-fastcache"))
    timing = os.environ.get("LCLSTREAM_TIMING")
    send = f"tcp://127.0.0.1:{a.in_port}"
    recv = f"tcp://{a.public_ip}:{a.out_port}"

    tmp = Path(tempfile.mkdtemp(prefix="with_cache."))
    cfg = tmp / "cache.json"
    cfg.write_text(json.dumps({
        "inurl": send, "outurl": f"tcp://{a.public_ip}:{a.out_port}", "type": "LockFreePush",
        "helper_threads": 0, "io_threads": 2, "hwm": a.hwm, "verbose": False, "metrics": True,
        "metrics_interval": 1, "cache_id": a.cache_id, "expected_producers": 1}))
    cache_log = tmp / "cache.log"
    procs = []
    try:
        if timing:
            procs.append(subprocess.Popen([python(), str(HERE / "gather_fastcache.py"),
                                           "--cache-id", str(a.cache_id), "--timing", timing,
                                           "--idle", "5"]))
        cache = subprocess.Popen([fastcache, str(cfg)], stdout=cache_log.open("w"), stderr=subprocess.STDOUT)
        procs.append(cache)
        wait_for(cache_log, "Starting Lockfree forward. Receiver", 30)
        consumer = subprocess.Popen([*shlex.split(a.consumer), recv])
        procs.append(consumer)
        time.sleep(a.settle)                       # let its dial complete
        if "Producer connected" in cache_log.read_text():
            sys.exit(f"with_cache: a producer connected before ours (stale process on port {a.in_port}?)")
        rc = subprocess.run([*shlex.split(a.producer), send]).returncode
        rc |= consumer.wait()
        cache.wait(timeout=120)
        sys.exit(1 if rc else 0)
    finally:
        for p in procs:
            if p.poll() is None:
                p.terminate()
        shutil.copy(cache_log, os.environ.get("WITH_CACHE_LOG", os.devnull)) if cache_log.exists() else None
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
