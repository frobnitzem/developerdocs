#!/usr/bin/env python3
"""Join one run's raw records onto a common clock; write figures and tables.

    analyze.py RUN_DIR [RUN_DIR ...]

Writes RUN_DIR/figures/cumulative.png and RUN_DIR/tables/summary.csv.

Stages and what each raw file gives:
  fastcache.in / fastcache.out   one record per message window (exact steps)
  producer / consumer            windowed records: bytes over [t0, ts] per window
                                 (LCLSTREAM_TIMING_WINDOW); windows are summed as
                                 ramps into one dashed aggregate curve.

Event time: the record's "ts" (the cache's own clock) for fastcache, which is
1 ms resolution; "ts" for wrapper stages.  Everything is shifted by the
host's measured clock offset (per host, before/after mean); the reported bound is the
larger of the ping bound and half the before/after drift.
"""
import csv
import glob
import json
import os
import sys

try:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
except ImportError:                 # tables only (e.g. on sdfdtn002)
    from unittest.mock import MagicMock
    plt = MagicMock()
    plt.subplots.return_value = (MagicMock(), (MagicMock(), MagicMock()))
    print("analyze: matplotlib not available, skipping figures", file=sys.stderr)

STAGES = ["producer", "fastcache.in", "fastcache.out", "consumer"]
STYLE = {"producer": ("#4c78a8", "--"), "fastcache.in": ("#f58518", "-"),
         "fastcache.out": ("#54a24b", "-"), "consumer": ("#b279a2", "--")}


def load_offsets(run_dir):
    """{host: (offset s, bound s)} of each host's clock vs the reference, from
    clock_*.json (before/after pair per host: mean offset, bound = larger of the
    ping bound and half the drift)."""
    by_host = {}
    for f in sorted(glob.glob(os.path.join(run_dir, "clock_*.json"))):
        c = json.load(open(f))
        by_host.setdefault(c["host"], []).append(c)
    out = {}
    for h, cs in by_host.items():
        offs = [c["offset"] for c in cs]
        out[h] = (sum(offs) / len(offs),
                  max(max(c["bound"] for c in cs), (max(offs) - min(offs)) / 2))
    return out


def load_stage(run_dir, stage, offsets):
    """Return [(time, bytes, n, t_start_or_None, lag)] sorted by time; each raw
    file (raw/STAGE.HOST.jsonl) is shifted by its host's offset (0 if none)."""
    out = []
    for f in glob.glob(os.path.join(run_dir, "raw", stage + ".*.jsonl")):
        host = os.path.basename(f)[len(stage) + 1:-len(".jsonl")]
        off = offsets.get(host, (0.0, float("nan")))[0]
        for line in open(f):
            r = json.loads(line)
            if r.get("ev") not in ("rx", "tx"):
                continue
            t0 = r.get("t0")
            out.append((r["ts"] + off, r["bytes"], r.get("n", 1),
                        None if t0 is None else t0 + off,
                        r["rts"] - r["ts"] if "rts" in r else None))
    return sorted(out)


def curve(recs):
    """Step points (t, cumulative bytes).  Per-message records are steps; windowed
    records (bytes over [t0, t]) are summed as overlapping ramps, so many ranks
    or dials give one aggregate curve."""
    ev = []                      # (time, d_rate, d_jump)
    for t, b, n, t0, _ in recs:
        if t0 is not None and t > t0:
            r = b / (t - t0)
            ev += [(t0, r, 0.0), (t, -r, 0.0)]
        else:
            ev.append((t, 0.0, b))
    ev.sort()
    pts, total, rate, tprev = [], 0.0, 0.0, None
    for t, dr, dj in ev:
        if tprev is not None:
            total += rate * (t - tprev)
        pts.append((t, total))
        total += dj
        rate += dr
        if dj:
            pts.append((t, total))
        tprev = t
    return pts


def analyze(run_dir):
    meta = json.load(open(os.path.join(run_dir, "meta.json")))
    offsets = load_offsets(run_dir)
    bound = max((b for _, b in offsets.values()), default=float("nan"))
    data = {s: load_stage(run_dir, s, offsets) for s in STAGES}
    data = {s: r for s, r in data.items() if r}
    t_ref = min(min(r[0][3] or r[0][0] for r in [rs]) for rs in data.values())
    os.makedirs(os.path.join(run_dir, "figures"), exist_ok=True)
    os.makedirs(os.path.join(run_dir, "tables"), exist_ok=True)

    rows = []
    fig, (ax1, ax2) = plt.subplots(2, 1, figsize=(8, 6.5), sharex=True,
                                   gridspec_kw={"height_ratios": [3, 2]})
    curves = {}
    for s, recs in data.items():
        pts = curve(recs)
        curves[s] = pts
        col, ls = STYLE[s]
        wide = s == "fastcache.in"      # drawn under fastcache.out, which it overlaps
        ax1.plot([(t - t_ref) * 1e3 for t, _ in pts], [b / 1e6 for _, b in pts],
                 color=col, ls=ls, lw=4 if wide else 1.6, alpha=.55 if wide else 1,
                 zorder=1 if wide else 2, label=s)
        total = round(pts[-1][1])
        first = (recs[0][3] or recs[0][0]) - t_ref
        last = recs[-1][0] - t_ref
        dur = last - first
        lat = [r[4] for r in recs if r[4] is not None]
        rows.append({"stage": s, "bytes": total, "messages": sum(r[2] for r in recs),
                     "first_s": round(first, 6), "last_s": round(last, 6),
                     "duration_s": round(dur, 6),
                     "mean_MBps": round(total / dur / 1e6, 1) if dur > 0 else "",
                     "measured": "per-message" if recs[0][3] is None else (f"{len(recs)} windows" if len(recs) > 1 else "aggregate"),
                     "gatherer_lag_ms_max": round(max(lat) * 1e3, 2) if lat else ""})
    ax1.set_ylabel("cumulative MB")
    what = (f"{meta['size']} B x {meta['count']}" if meta.get("size") and meta.get("count")
            else meta.get("run", ""))
    ax1.set_title(f"{meta['test']}  {what}  (clock bound ±{bound*1e6:.0f} µs)", fontsize=10)
    ax1.legend(frameon=False)
    ax1.grid(alpha=.25)

    # Buffer occupancy inside the cache: in minus out, evaluated at every event.
    if "fastcache.in" in curves and "fastcache.out" in curves:
        ts = sorted({t for s in ("fastcache.in", "fastcache.out") for t, _ in curves[s]})

        def at(pts, t):
            v = 0
            for tt, b in pts:
                if tt <= t:
                    v = b
                else:
                    break
            return v
        occ = [(at(curves["fastcache.in"], t) - at(curves["fastcache.out"], t)) / 1e6 for t in ts]
        ax2.step([(t - t_ref) * 1e3 for t in ts], occ, where="post", color="#e45756")
        ax2.set_ylabel("in the cache (MB)\nin − out, 1 ms resolution")
        rows.append({"stage": "cache.peak_occupancy", "bytes": int(max(occ) * 1e6)})
    ax2.set_xlabel("ms since first byte on any stage (common clock)")
    ax2.grid(alpha=.25)
    fig.tight_layout()
    fig.savefig(os.path.join(run_dir, "figures", "cumulative.png"), dpi=130)
    plt.close(fig)

    cols = ["stage", "bytes", "messages", "first_s", "last_s", "duration_s",
            "mean_MBps", "measured", "gatherer_lag_ms_max"]
    with open(os.path.join(run_dir, "tables", "summary.csv"), "w", newline="") as f:
        w = csv.DictWriter(f, cols, extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)
    print(run_dir)
    for r in rows:
        print("  ", {k: r[k] for k in r if r[k] != ""})
    return rows


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    for d in sys.argv[1:]:
        analyze(d)
