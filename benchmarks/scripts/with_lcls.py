#!/usr/bin/env python3
"""Request a stream from the LCLStream API, run CMD with its address, clean up.

    with_lcls.py [--server URL] [--set KEY=VALUE ...] CONFIG CMD [ARG...]

POSTs CONFIG (an lclstreamer request, yaml) to SERVER/v1/transfers with
`message` (certified mTLS), then runs `CMD ARG... RECV_URL` (the stream's URL
is appended as the last argument), then DELETEs the transfer.  Exit status is
CMD's.  Each --set edits CONFIG before it is sent: KEY is a dotted path
(processing_pipeline.batch_size=8), VALUE is read as yaml.  SERVER defaults to $LCLSTREAM_API or the sdfdtn002 service.
"""
import argparse
import json
import os
import signal
import subprocess
import sys
import tempfile

import yaml

DEFAULT = "https://sdfdtn002.slac.stanford.edu:4433"


def message(method, url, *extra):
    r = subprocess.run(["message", "-X", method, url, *extra], capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"with_lcls: {method} {url} failed: {r.stdout}{r.stderr}")
    return r.stdout


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--server", default=os.environ.get("LCLSTREAM_API", DEFAULT))
    ap.add_argument("--set", action="append", default=[], metavar="KEY=VALUE")
    ap.add_argument("config")
    ap.add_argument("cmd", nargs=argparse.REMAINDER)
    a = ap.parse_args()
    cmd = a.cmd[1:] if a.cmd[:1] == ["--"] else a.cmd
    if not cmd:
        ap.error("CMD required")

    config = a.config
    if a.set:
        req = yaml.safe_load(open(config))
        for kv in a.set:
            key, _, val = kv.partition("=")
            *path, last = key.split(".")
            node = req
            for k in path:
                node = node[k]
            if last not in node:
                sys.exit(f"with_lcls: --set {key}: no such key in {a.config}")
            node[last] = yaml.safe_load(val)
        tmp = tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False)
        yaml.safe_dump(req, tmp)
        tmp.close()
        config = tmp.name
    reply = message("POST", f"{a.server}/v1/transfers", "--yaml", config)
    try:
        ans = json.loads(reply[reply.index("{"):])
        url, tid = ans["url"], ans["id"]
    except (ValueError, KeyError):
        sys.exit(f"with_lcls: no url/id in reply: {reply}")
    print(f"with_lcls: transfer {tid} at {url}", file=sys.stderr)

    child = subprocess.Popen([*cmd, url])
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda s, f: child.send_signal(s))
    try:
        rc = child.wait()
    finally:
        subprocess.run(["message", "-X", "DELETE", f"{a.server}/v1/transfers/{tid}"],
                       capture_output=True)       # a no-op once the transfer finished
    sys.exit(rc)


if __name__ == "__main__":
    main()
