# Shared helpers for run_*.sh.  Source, don't execute.
# Work in progress: grows with the tests.

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BENCH="$(dirname "$SCRIPTS")"

COLLECTOR_PORT="${COLLECTOR_PORT:-30777}"
LCLSTREAM="${LCLSTREAM:-$BENCH/../../lclstream/.venv/bin/lclstream}"
FASTCACHE_IMAGE="${FASTCACHE_IMAGE:-localhost/lclstream-fastcache:latest}"
# mTLS identity used to reach the API and producer (see example/README.md)
CERTIFIED_CONFIG="${CERTIFIED_CONFIG:-$BENCH/../example/venv/etc/certified}"

die()  { echo "FAIL: $*" >&2; exit 1; }
note() { echo "== $*" >&2; }

need() { command -v "$1" >/dev/null || die "'$1' not found"; }

wait_port() {  # label host port [timeout_s]
    local i=0
    while ! (echo > "/dev/tcp/$2/$3") 2>/dev/null; do
        sleep 1; i=$((i+1))
        [ $i -lt "${4:-60}" ] || die "$1 did not open $2:$3 within ${4:-60}s"
    done
}

wait_log() {  # file pattern [timeout_s]: wait for a line in a log file
    local i=0
    until grep -q -- "$2" "$1" 2>/dev/null; do
        sleep 1; i=$((i+1))
        [ $i -lt "${3:-60}" ] || die "no '$2' in $1 after ${3:-60}s"
    done
}

# new_run SITE TEST [LABEL]  -> sets RUN_ID, RUN_DIR; creates raw/
new_run() {
    local label="${3:+-$3}"
    RUN_ID="$2$label-$(date -u +%Y%m%dT%H%M%SZ)"
    RUN_DIR="$BENCH/$1/$2/$RUN_ID"
    mkdir -p "$RUN_DIR/raw"
    RUN_SITE="$1"; RUN_TEST="$2"
}

# write_meta  [key=value ...] : versions, hosts, and extra fields -> meta.json
write_meta() {
    python3 - "$RUN_DIR/meta.json" "$RUN_ID" "$RUN_SITE" "$RUN_TEST" "$BENCH" "$@" <<'PY'
import json, os, platform, subprocess, sys, time
out, run, site, test, bench, *kv = sys.argv[1:]
def sh(*c, cwd=None):
    try:
        return subprocess.run(c, cwd=cwd, capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        return None
src = os.path.abspath(os.path.join(bench, "..", ".."))
repos = {n: sh("git", "-C", os.path.join(src, n), "describe", "--always", "--dirty")
         for n in ("lclstream", "lclstreamer", "lclstreamer-pr51", "lclstream_api",
                   "fastcache", "developerdocs")}
meta = {"run": run, "site": site, "test": test, "started": time.time(),
        "host": platform.node(), "uname": platform.platform(),
        "cpus": os.cpu_count(), "git": repos,
        "images": {i: sh("podman", "image", "inspect", i, "--format", "{{.Id}}")
                   for i in (os.environ.get("FASTCACHE_IMAGE", "localhost/lclstream-fastcache:latest"),
                             "localhost/lclstream-pr51:latest")}}
meta.update(kv_.split("=", 1) for kv_ in kv)
json.dump(meta, open(out, "w"), indent=1)
PY
}

start_collector() {  # collects into $RUN_DIR/.. so run id selects subdir
    mkdir -p "$BENCH/$RUN_SITE/$RUN_TEST"
    python3 "$SCRIPTS/collector.py" --port "$COLLECTOR_PORT" \
        --out "$BENCH/$RUN_SITE/$RUN_TEST" >"$RUN_DIR/collector.log" 2>&1 &
    COLLECTOR_PID=$!
    wait_port collector 127.0.0.1 "$COLLECTOR_PORT" 10
}
stop_collector() { [ -n "${COLLECTOR_PID:-}" ] && kill "$COLLECTOR_PID" 2>/dev/null; COLLECTOR_PID=; }

# clock_offsets WHEN NAME  : WHEN is "before" or "after"
clock_offsets() {
    python3 "$SCRIPTS/clockskew.py" "127.0.0.1:$COLLECTOR_PORT" --name "$2" \
        --out "$RUN_DIR/clock_$2.$1.json" >/dev/null
}

# check_stack : the API and producer are started by hand; only verify them.
# Straight mTLS: probe with the certified client identity.
check_stack() {
    need curl
    local c="$CERTIFIED_CONFIG"
    [ -f "$c/id.crt" ] || die "no certified identity in $c (set CERTIFIED_CONFIG)"
    for spec in "psik_api(producer):4433" "lclstream-api:8000"; do
        local name="${spec%%:*}" port="${spec##*:}" code
        code=$(curl -s --cacert "$c/CA.crt" --cert "$c/id.crt" --key "$c/id.key" \
               -o /dev/null -w '%{http_code}' --max-time 5 \
               "https://localhost:$port/v1/transfers" || true)
        case "$code" in
            000) die "$name not answering on :$port - start it by hand (example/producer.sh, api.sh)";;
            401|403) die "$name on :$port rejected the client certificate ($code)";;
        esac
        note "$name on :$port ok (HTTP $code)"
    done
}
