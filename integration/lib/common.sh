# Shared helpers for the front-end scripts and stack scripts.  Source this file.
IT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
IT_CACHE=${IT_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/lclstream-integration}
IT_OUT=${IT_OUT:-$IT_CACHE/last}
IT_VENV=${IT_VENV:-$IT_CACHE/venv}
mkdir -p "$IT_OUT"

# fail/pass/skip print, and append to $IT_OUT/checks.tsv: name, status, elapsed s.
_T0=$SECONDS
_record() { printf '%s\t%s\t%s\n' "$2" "$1" "$((SECONDS - _T0))" >> "$IT_OUT/checks.tsv"; _T0=$SECONDS; }
fail() { echo "FAIL: $*" >&2; _record fail "$*"; exit 1; }
pass() { echo "PASS: $*"; _record pass "$*"; }
skip() { echo "SKIP: $*"; _record skip "$*"; }

# Wait for a TCP port to accept connections.
wait_for_port() {
    local label=$1 port=$2 limit=${3:-${TIMEOUT:-90}} i=0
    echo "  waiting for $label on :$port..."
    while ! (echo > /dev/tcp/127.0.0.1/"$port") 2>/dev/null; do
        sleep 1; i=$((i+1))
        [ $i -lt "$limit" ] || { echo "$label did not open :$port within ${limit}s" >&2; return 1; }
    done
}

# Wait until an HTTPS/HTTP endpoint answers with any status (an open port only
# shows that something is listening).  Extra args go to curl.
wait_for_http() {
    local label=$1 url=$2 limit=${TIMEOUT:-90} i=0; shift 2
    while [ "$(curl -s -o /dev/null -w '%{http_code}' "$@" "$url")" = 000 ]; do
        sleep 1; i=$((i+1))
        [ $i -lt "$limit" ] || { echo "$label did not answer at $url within ${limit}s" >&2; return 1; }
    done
}

# Names of the containers the stack starts.
IT_CONTAINERS=(it-producer it-api it-dex it-proxy)

# Start a test run: results go to results/<suite>-<UTC timestamp>/.
it_begin() {
    IT_OUT=$IT_ROOT/results/$1-$(date -u +%Y%m%dT%H%M%SZ)
    mkdir -p "$IT_OUT"; export IT_OUT
    echo "results: ${IT_OUT#$IT_ROOT/}"
}
# Build images from $SOURCES, then bring the stack up (profile $1) and set
# up the client environment.  Tear down on exit.
it_stack() {
    SOURCES=${SOURCES:-$IT_ROOT/sources.env}
    "$IT_ROOT/build.sh" -s "$SOURCES" >"$IT_OUT/build.log" 2>&1 \
        || { tail -20 "$IT_OUT/build.log" >&2; fail "build.sh failed (see build.log)"; }
    "$IT_ROOT/setup.sh" -s "$SOURCES" >>"$IT_OUT/build.log" 2>&1 || fail "setup.sh failed"
    trap it_finish EXIT
    "$IT_ROOT/stack/up.sh" "$1" || fail "stack/up.sh $1 failed"
    export VIRTUAL_ENV=$IT_VENV PATH="$IT_VENV/bin:$PATH" CERTIFIED_CONFIG=$IT_VENV/etc/certified
}

# it_pull URL [WANT]: pull a transfer to $IT_OUT/pull.tar and check it.
# Fails, with the reason, if the stream does not end within $PULL_TIMEOUT (60 s;
# fastcache without drain-on-disconnect delivers the data but never ends the
# stream), or if WANT is given and the entry count differs.  Sets PULLED.
it_pull() {
    local url=$1 want=${2:-} rc=0
    timeout "${PULL_TIMEOUT:-60}" lclstream pull -d "$url" >"$IT_OUT/pull.tar" 2>"$IT_OUT/pull.err" || rc=$?
    PULLED=$(tar tf "$IT_OUT/pull.tar" 2>/dev/null | wc -l || true)
    rm -f "$IT_OUT/pull.tar"
    [ "$rc" -ne 124 ] || fail "stream from $url did not end within ${PULL_TIMEOUT:-60}s ($PULLED entries arrived)"
    [ "$rc" -eq 0 ] || fail "lclstream pull exited $rc (see pull.err)"
    [ "$PULLED" -gt 0 ] || fail "no data pulled from $url"
    [ -z "$want" ] || [ "$PULLED" -eq "$want" ] || fail "pulled $PULLED entries, expected $want"
}

# End of a run: save container logs, stop the stack, scrub the results.
it_finish() {
    local c
    for c in "${IT_CONTAINERS[@]}"; do
        podman container exists "$c" 2>/dev/null && podman logs "$c" >"$IT_OUT/$c.log" 2>&1
    done
    "$IT_ROOT/stack/down.sh" >/dev/null
    it_scrub
}

# Results may be committed: remove the host name, user name and home directory.
it_scrub() {
    local h; h=$(hostname)
    find "$IT_OUT" -type f \( -name '*.log' -o -name '*.err' -o -name '*.txt' -o -name '*.json' -o -name '*.tsv' \) \
        -exec sed -i -e "s|$HOME|~|g" -e "s|$h|HOST|g" -e "s|\\b$USER\\b|USER|g" {} +
}
