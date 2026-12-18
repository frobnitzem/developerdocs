#!/usr/bin/env python3
"""Copy a run directory from the host that ran collected.py.

    fetch.py [--via HOST] [--path DIR] [--all] REMOTE LABEL

Fetches HOST:DIR/REMOTE/LABEL-<time>Z (the newest, or every one with --all)
into benchmarks/REMOTE/ here, with rsync.  HOST defaults to $FETCH_VIA or
sdfdtn002; DIR to $FETCH_PATH or the developerdocs checkout there.
"""
import argparse
import os
import subprocess
import sys
from pathlib import Path

DEST = Path(__file__).resolve().parent.parent
PATH = "/sdf/home/r/rogersdd/lclstream/src/developerdocs/benchmarks"


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--via", default=os.environ.get("FETCH_VIA", "sdfdtn002"))
    ap.add_argument("--path", default=os.environ.get("FETCH_PATH", PATH))
    ap.add_argument("--all", action="store_true")
    ap.add_argument("remote")
    ap.add_argument("label")
    a = ap.parse_args()
    base = f"{a.path}/{a.remote}"
    ls = subprocess.run(["ssh", a.via, f"ls -d {base}/{a.label}-2*Z"], capture_output=True, text=True)
    runs = ls.stdout.split()
    if not runs:
        sys.exit(f"fetch: no {a.label}-*Z under {a.via}:{base}")
    for r in (runs if a.all else runs[-1:]):
        (DEST / a.remote).mkdir(exist_ok=True)
        subprocess.run(["rsync", "-a", f"{a.via}:{r}", str(DEST / a.remote) + "/"], check=True)
        print(f"fetched {a.via}:{r}")


if __name__ == "__main__":
    main()
