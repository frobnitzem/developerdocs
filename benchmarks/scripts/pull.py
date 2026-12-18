#!/usr/bin/env python3
"""Receive a stream with NPROC separate `lclstream pull` processes; discard the payload.

    pull.py [-p NPROC] [-n NDIAL] URL

Each process dials URL with NDIAL connections (`lclstream pull -d URL -n NDIAL`),
so NPROC*NDIAL connections share the stream.  Separate processes avoid a shared
interpreter.  Timing goes where $LCLSTREAM_TIMING says (passed as --timing, so any lclstream works).  URL is the last
argument so that with_lcls.py and with_cache.py can append it.  Exit status is
non-zero if any receiver failed.
"""
import argparse
import os
import subprocess
import sys


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("-p", "--nproc", type=int, default=1)
    ap.add_argument("-n", "--ndial", type=int, default=1)
    ap.add_argument("url")
    a = ap.parse_args()
    timing = os.environ.get("LCLSTREAM_TIMING")
    cmd = ["lclstream", "pull", "-q", "-d", a.url, "-n", str(a.ndial)] + (["--timing", timing] if timing else [])
    procs = [subprocess.Popen(cmd, stdout=subprocess.DEVNULL) for _ in range(a.nproc)]
    rc = [p.wait() for p in procs]
    sys.exit(1 if any(rc) else 0)


if __name__ == "__main__":
    main()
