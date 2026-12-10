"""JSON-line sinks shared by the gather scripts.

    emit = open_sink(target, src)      # target: FILE, "-", or tcp://HOST:PORT/RUN
    emit("rx", ts=..., bytes=..., n=...)

Mirrors the sink in lclstream and lclstreamer (--timing).  Timestamps default
to this host's time.time().  If the collector can't be reached, lines go to
timing.SRC.HOST.jsonl.  A failing sink is dropped, never raised.
"""
import json
import socket
import sys
import time
from typing import Any, Callable, Optional
from urllib.parse import urlparse


def open_sink(target: Optional[str], src: str) -> Callable[..., None]:
    if not target:
        return lambda ev, **kw: None
    host = socket.gethostname()
    f: Any
    if target == "-":
        f = sys.stderr
    elif target.startswith("tcp://"):
        u = urlparse(target)
        try:
            sock = socket.create_connection((u.hostname, u.port), timeout=5)
            sock.settimeout(None)
            f = sock.makefile("w", buffering=1)
            f.write(json.dumps({"op": "log", "run": u.path.strip("/"),
                                "src": src, "host": host}) + "\n")
        except OSError as e:
            fallback = f"timing.{src}.{host}.jsonl"
            print(f"collector unavailable ({e}); writing {fallback}", file=sys.stderr)
            f = open(fallback, "a")
    else:
        f = open(target, "a")

    def emit(ev: str, **kw: Any) -> None:
        nonlocal f
        if f is None:
            return
        rec = {"ts": time.time(), "host": host, "src": src, "ev": ev, **kw}
        try:
            f.write(json.dumps(rec) + "\n")
            f.flush()
        except OSError:
            f = None

    return emit
