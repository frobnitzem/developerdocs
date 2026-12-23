#!/usr/bin/env python3
"""Side-by-side table of runs that follow the label convention NAME-pN or
NAME-bB-pN (B = batch size).

    compare.py DIR [DIR ...]       DIR holds <site>/<LABEL>-<time>Z run directories
                                   (or is itself such a site directory)

Rows are NAME (test_rng, test_frozen, ...), columns the parallelism N.  With
NAME-bB-pN labels, rows are NAME-pN and columns the batch size B.  Each cell
is the consumer rate in GB/s, with `!` after it if the run lost data, received other than
the expected message count, or failed its checks.  When two runs share a label the newest wins.
"""
import csv
import json
import re
import sys
from pathlib import Path

LABEL = re.compile(r"^(?P<name>.+?)(?:-b(?P<b>\d+))?-p(?P<n>\d+)-\d{8}T\d{6}Z$")


def cell(run):
    rows = {r["stage"]: r for r in csv.DictReader(open(run / "tables/summary.csv"))}
    if "consumer" not in rows:
        return None                 # no consumer records: not comparable
    stages = [s for s in ("producer", "fastcache.in", "fastcache.out", "consumer") if s in rows]
    drops = int(rows[stages[0]]["messages"]) - int(rows["consumer"]["messages"])
    equal = len({rows[s]["bytes"] for s in stages}) == 1
    want = json.loads((run / "args.json").read_text()).get("expect_messages") if (run / "args.json").exists() else None
    short = want is not None and int(rows["consumer"]["messages"]) != want
    return float(rows["consumer"]["mean_MBps"]) / 1e3, (drops != 0 or not equal or short)


def main():
    cells = {}
    head = "p="
    for d in map(Path, sys.argv[1:]):
        for run in sorted(d.glob("**/tables/summary.csv")):
            m = LABEL.match(run.parent.parent.name)
            c = cell(run.parent.parent) if m else None
            if c:
                if m["b"]:
                    cells[(f"{m['name']}-p{m['n']}", int(m["b"]))] = c
                    head = "b="
                else:
                    cells[(m["name"], int(m["n"]))] = c
                    head = "p="
    if not cells:
        sys.exit("compare: no runs named NAME-pN-<time>Z found")
    names = sorted({k[0] for k in cells})
    ns = sorted({k[1] for k in cells})
    print(f"{'consumer GB/s':<22}" + "".join(f"{head + str(n):>9}" for n in ns))
    for name in names:
        print(f"{name:<22}" + "".join(
            f"{cells[(name, n)][0]:>8.2f}{'!' if cells[(name, n)][1] else ' '}" if (name, n) in cells else f"{'-':>9}"
            for n in ns))


if __name__ == "__main__":
    main()
