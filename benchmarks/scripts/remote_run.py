#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.9"
# dependencies = ["pyyaml", "httpx"]
# ///
"""Start remote_server on a login or compute node and forward its socket.

    run.py SYSTEM              server on the login node
    run.py SYSTEM --compute    salloc (in tmux) + server on the allocated node;
                               login node bridges to it over ssh.
    run.py SYSTEM --compute --job ID   reuse an existing job

One interactive ssh (login) is the only connection from this machine. The
server and bridge die when that ssh ends; the allocation is left running.
Afterwards: remote SYSTEM[-node] --env NAME CMD
"""
import argparse
import json
import os
import shlex
import subprocess
import sys
import time
from pathlib import Path

import httpx
import yaml


def rdir(user: str) -> str:
    return f"/tmp/remote-cmd-{user}"


PRELUDE = """\
d={d}; mkdir -p -m 700 $d
exec 3<&0
pids=""
cleanup() {{ kill $pids 2>/dev/null; rm -f $d/*.sock; }}
trap cleanup EXIT
"""

LOGIN_BODY = """\
rm -f $d/login.sock
{server} --url unix://$d/login.sock &
pids="$!"
cat >/dev/null
"""

COMPUTE_BODY = """\
JOB={job}
if [ -z "$JOB" ]; then
  JOB=$(squeue -h -u $USER -n {name} -t R,PD -o %i | head -1)
fi
if [ -z "$JOB" ]; then
  tmux kill-session -t {name} 2>/dev/null
  tmux new-session -d -s {name} {salloc}
  for i in $(seq 30); do
    JOB=$(squeue -h -u $USER -n {name} -t R,PD -o %i | head -1)
    [ -n "$JOB" ] && break
    sleep 2
  done
  [ -z "$JOB" ] && {{ echo "salloc did not create a job" >&2; exit 1; }}
fi
echo "job $JOB: waiting for node" >&2
while :; do
  read st node <<<"$(squeue -h -j $JOB -o '%T %N')"
  [ -z "$st" ] && {{ echo "job $JOB is gone" >&2; exit 1; }}
  [ "$st" = RUNNING ] && [ -n "$node" ] && break
  sleep 5
done
echo "job $JOB on $node" >&2
ssh -o BatchMode=yes $node \\
  'mkdir -p -m 700 {d}; rm -f {d}/node.sock; {server} --url unix://{d}/node.sock & S=$!; cat >/dev/null; kill $S' <&3 &
pids="$!"
rm -f $d/login.sock
ssh -o BatchMode=yes -o ExitOnForwardFailure=yes -N \\
  -L $d/login.sock:$d/node.sock $node <&3 &
pids="$pids $!"
cat >/dev/null
"""


def remote_script(cfg: dict, compute: bool, job: str = "") -> str:
    d = rdir(cfg["user"])
    server = shlex.quote(cfg["server"])
    s = PRELUDE.format(d=d)
    if not compute:
        return s + LOGIN_BODY.format(server=server)
    c = cfg["compute"]
    name = c.get("job_name", "remote-cmd")
    salloc = (f"salloc -J {name} -N{c.get('nodes', 1)} -A{c['account']} "
              f"-t{c['time']}")
    # optional: qos (OLCF), constraint and cpus_per_task (NERSC)
    if "reservation" in c:
        salloc += f" --reservation {c['reservation']}"
    if "qos" in c:
        salloc += f" -q{c['qos']}"
    if "constraint" in c:
        salloc += f" -C {c['constraint']}"
    if "cpus_per_task" in c:
        salloc += f" -c {c['cpus_per_task']}"
    if "gpus_per_task" in c:
        salloc += f" -G {c['gpus_per_task']}"
    salloc += " sleep infinity"
    return s + COMPUTE_BODY.format(job=shlex.quote(job), name=name,
                                   salloc=shlex.quote(salloc), d=d, server=server)


def ssh_command(cfg: dict, local_sock: str, script: str) -> list:
    d = rdir(cfg["user"])
    return ["ssh", "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30",
            "-L", f"{local_sock}:{d}/login.sock",
            f"{cfg['user']}@{cfg['host']}", "bash", "-c", shlex.quote(script)]


def env_setup(env: dict) -> str:
    lines = []
    if env.get("cwd"):
        lines.append(f"cd {shlex.quote(env['cwd'])}")
    lines += env.get("setup", [])
    return "\n".join(lines)


def wait_ready(sock: str, proc, timeout: float):
    t0 = time.time()
    while time.time() - t0 < timeout:
        if proc.poll() is not None:
            sys.exit(f"ssh exited ({proc.returncode}) before the server was ready")
        if os.path.exists(sock):
            try:
                with httpx.Client(transport=httpx.HTTPTransport(uds=sock),
                                  base_url="http://localhost", timeout=5) as c:
                    c.get("/envmap/_probe")  # 404 = server is answering
                return
            except httpx.HTTPError:
                pass
        time.sleep(2)
    sys.exit("timed out waiting for the server")


def apply_envs(sock: str, envs: dict) -> bool:
    ok = True
    with httpx.Client(transport=httpx.HTTPTransport(uds=sock),
                      base_url="http://localhost", timeout=None) as c:
        for name, env in envs.items():
            code, out, ev = 0, [], False
            with c.stream("POST", f"/envmap/{name}", json={"setup": env_setup(env)}) as r:
                for line in r.iter_lines():
                    if line.startswith("event: exit"):
                        ev = True
                    elif line.startswith("data: "):
                        if ev:
                            code = json.loads(line[6:]).get("exit_code", 0)
                        else:
                            out.append(line[6:])
            print(f"env {name}: exit {code}" + ("\n" + "\n".join(out) if out else ""))
            ok &= code == 0
    return ok


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("system")
    ap.add_argument("--compute", action="store_true")
    ap.add_argument("--job", default="", help="reuse this job id (implies --compute)")
    ap.add_argument("--config", default=str(Path(__file__).with_name("hosts.yaml")))
    ap.add_argument("--timeout", type=float, default=3600, help="seconds to wait for server")
    a = ap.parse_args()
    compute = a.compute or bool(a.job)

    cfg = yaml.safe_load(open(a.config))["systems"][a.system]
    envs = dict(cfg.get("envs", {}))
    if compute:
        envs.update(cfg["compute"].get("envs", {}))
    name = a.system + ("-node" if compute else "")
    sock = f"/run/user/{os.getuid()}/{name}.sock"
    if os.path.exists(sock):
        os.unlink(sock)

    cmd = ssh_command(cfg, sock, remote_script(cfg, compute, a.job))
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    try:
        wait_ready(sock, proc, a.timeout)
        apply_envs(sock, envs)
        print(f"ready: remote {name} --env {next(iter(envs), 'NAME')} CMD  (Ctrl-C to stop)")
        proc.wait()
    except KeyboardInterrupt:
        pass
    finally:
        if proc.stdin:
            proc.stdin.close()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.terminate()
        if os.path.exists(sock):
            os.unlink(sock)


if __name__ == "__main__":
    main()
