#!/usr/bin/env python3
"""Run one command with timing collection, and print whether it worked.

    collected.py [--remote R] [--out DIR] [--port N] [--collector-host H]
                 [--timeout S] [--expect-messages N] LABEL CMD [ARG...]

CMD runs on this host, or on R through remote-cmd (`remote shell R --env
default`).  This host runs the timing collector and is the reference clock.
Every stage that CMD starts reports to it, because the command sees
LCLSTREAM_TIMING / LCLSTREAMER_TIMING = tcp://HOST:PORT/RUN.

Output: DIR/<R or this host>/<LABEL>-<UTC time>Z/ with raw/ (timing records),
clock_*.json, meta.json, args.json, output.log (CMD's stdout+stderr), figures/,
tables/.  --expect-messages N is written to args.json; the verdict (and
compare.py) fail a run whose consumer saw a different message count.
Last line printed: ok|FAIL, drops, rates, start latency, runtime.
"""
import argparse
import contextlib
import io
import json
import os
import shlex
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import analyze  # noqa: E402

SRC = HERE.parents[2]          # the checkout holding lclstream, fastcache, ...


def remote_bin():
    return os.environ.get("REMOTE_BIN") or shutil.which("remote") or \
        str(Path.home() / "src/remote-cmd/.venv/bin/remote")


def lcl_python():
    exe = shutil.which("lclstream")
    return str(Path(exe).parent / "python") if exe else sys.executable


def git(name):
    r = subprocess.run(["git", "-C", str(SRC / name), "describe", "--always", "--dirty"],
                       capture_output=True, text=True)
    return r.stdout.strip() or None


def sysctl(key):
    r = subprocess.run(["sysctl", "-n", key], capture_output=True, text=True)
    return " ".join(r.stdout.split()) or None


def wait_port(port, seconds=10):
    end = time.time() + seconds
    while time.time() < end:
        try:
            socket.create_connection(("127.0.0.1", port), timeout=1).close()
            return
        except OSError:
            time.sleep(0.2)
    sys.exit(f"collector did not start on port {port}")


def remote_clock(remote, server, when, run_dir):
    """Measure the remote's clock against the collector; fail loudly without it."""
    cmd = f"python -m lclstream.clockskew {server} --name $(hostname)"
    r = subprocess.run([remote_bin(), "shell", remote, "--auto", "--env", "default", cmd],
                       capture_output=True, text=True, timeout=180)
    line = [x for x in r.stdout.splitlines() if x.startswith("{")][-1:]
    if not line or '"offset"' not in line[0]:
        (run_dir / f"clock_{remote}.{when}.err").write_text(r.stdout + r.stderr)
        sys.exit(f"no clock offset from {remote} ({when}); see clock_{remote}.{when}.err")
    (run_dir / f"clock_{remote}.{when}.json").write_text(line[0] + "\n")


def verdict(run_dir, t_start, t_end):
    """(ok, text) from the analysed run: drops, rates, start latency, runtime."""
    with contextlib.redirect_stdout(io.StringIO()):
        rows = analyze.analyze(str(run_dir))
    st = {r["stage"]: r for r in rows if "messages" in r}
    if not st:
        return False, "no data events in raw/ (nothing reached the timing collector)"
    order = [s for s in analyze.STAGES if s in st]
    drops = int(st[order[0]]["messages"]) - int(st[order[-1]]["messages"])
    bytes_equal = len({st[s]["bytes"] for s in order}) == 1
    rate = lambda s: f"{float(st[s]['mean_MBps']) / 1e3:.2f} GB/s" if s in st and st[s]["mean_MBps"] != "" else "n/a"
    offsets = analyze.load_offsets(str(run_dir))
    first = None
    for s in ("fastcache.in", "producer", "consumer"):
        recs = analyze.load_stage(str(run_dir), s, offsets)
        if recs:
            first = (recs[0][3] or recs[0][0]) - t_start
            break
    want = json.loads((run_dir / "args.json").read_text()).get("expect_messages")
    got = int(st["consumer"]["messages"]) if "consumer" in st else 0
    short = "" if want is None or got == want else f"  messages={got} expected={want}"
    text = (f"drops={drops}  cache_in={rate('fastcache.in')}  consumer={rate('consumer')}  "
            f"start={first:.1f}s  run={t_end - t_start:.1f}s")
    text += short
    return bytes_equal and drops == 0 and not short, text if bytes_equal else text + "  (stage byte totals differ)"


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--remote")
    ap.add_argument("--out", default=str(HERE.parent))
    ap.add_argument("--port", type=int, default=int(os.environ.get("COLLECTOR_PORT", 30777)))
    ap.add_argument("--collector-host",
                    default=os.environ.get("COLLECTOR_HOST") or socket.gethostbyname(socket.getfqdn()))
    ap.add_argument("--timeout", type=float, default=1800)
    ap.add_argument("--expect-messages", type=int, help="messages the consumer must receive")
    ap.add_argument("label")
    ap.add_argument("cmd", nargs=argparse.REMAINDER)
    a = ap.parse_args()
    cmd = a.cmd[1:] if a.cmd[:1] == ["--"] else a.cmd
    if not cmd:
        ap.error("CMD required")

    site = a.remote or socket.gethostname().split(".")[0]
    run_id = f"{a.label}-{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}"
    site_dir = Path(a.out) / site
    run_dir = site_dir / run_id
    (run_dir / "raw").mkdir(parents=True)
    # Jobs whose scripts are static (the API's) report to .../current.
    for link, target in ((site_dir / "current", run_id), (Path(a.out) / "current", run_dir)):
        link.unlink(missing_ok=True)
        link.symlink_to(target)
    timing = f"tcp://{a.collector_host}:{a.port}/{run_id}"
    (run_dir / "args.json").write_text(json.dumps(
        {"label": a.label, "remote": a.remote, "cmd": cmd, "timing": timing,
         "expect_messages": a.expect_messages}, indent=1))
    print(f"== {a.label}  remote={a.remote or 'local'}  -> {run_dir}\n   {shlex.join(cmd)}")

    collector = subprocess.Popen([sys.executable, str(HERE / "collector.py"), "--port", str(a.port),
                                  "--out", str(site_dir)],
                                 stdout=(run_dir / "collector.log").open("w"), stderr=subprocess.STDOUT)
    try:
        wait_port(a.port)
        host = socket.gethostname()
        (run_dir / f"clock_{host}.before.json").write_text(json.dumps(
            {"host": host, "offset": 0.0, "bound": 0.0, "note": "reference clock"}) + "\n")
        if a.remote:
            remote_clock(a.remote, f"{a.collector_host}:{a.port}", "before", run_dir)
        (run_dir / "meta.json").write_text(json.dumps({
            "run": run_id, "site": site, "test": a.label, "started": time.time(), "host": host,
            "cpus": os.cpu_count(),
            "git": {n: git(n) for n in ("lclstream", "lclstreamer", "lclstream_api", "fastcache", "developerdocs")},
            "tcp_wmem": sysctl("net.ipv4.tcp_wmem"), "tcp_rmem": sysctl("net.ipv4.tcp_rmem"),
            "tcp_cc": sysctl("net.ipv4.tcp_congestion_control")}, indent=1))

        env = dict(os.environ, LCLSTREAM_TIMING=timing, LCLSTREAMER_TIMING=timing,
                   LCLSTREAM_TIMING_WINDOW=os.environ.get("LCLSTREAM_TIMING_WINDOW", "0.01"))
        if a.remote:
            inner = f"LCLSTREAM_TIMING={timing} LCLSTREAMER_TIMING={timing} " + shlex.join(cmd)
            argv = [remote_bin(), "shell", a.remote, "--auto", "--env", "default", inner]
        else:
            argv = cmd
        t_start = time.time()
        with (run_dir / "output.log").open("w") as log:
            try:
                rc = subprocess.run(argv, env=env, stdout=log, stderr=subprocess.STDOUT,
                                    timeout=a.timeout).returncode
            except subprocess.TimeoutExpired:
                rc = 124
        t_end = time.time()
        time.sleep(6)                         # the gatherer's --idle 5: let late records land
        if a.remote:
            remote_clock(a.remote, f"{a.collector_host}:{a.port}", "after", run_dir)
    finally:
        collector.terminate()
        collector.wait()

    ok, text = verdict(run_dir, t_start, t_end)
    ok = ok and rc == 0
    print(f"{'ok  ' if ok else 'FAIL'} {a.label}  {text}" + ("" if rc == 0 else f"  (command exit {rc}; see output.log)"))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
