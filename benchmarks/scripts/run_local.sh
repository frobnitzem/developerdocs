# Laptop driver.  Sourced by run.sh; defines run_test TEST ARGS...
# Phase 1: cache, collector, gatherers and the consumer all run here.
# Work in progress: T0 works; T3 needs the hand-started stack; T1/T2/T5/T6 not yet.

CASE_TIMEOUT=${CASE_TIMEOUT:-120}
# T0 runs last well under a second: record per millisecond, not per 100 ms.
export LCLSTREAM_TIMING_WINDOW=${LCLSTREAM_TIMING_WINDOW:-0.001}
CACHE_ID=12345
CACHE_IN=40000
CACHE_OUT=40001

# t0_case SIZE COUNT : push COUNT messages of SIZE bytes through a fresh
# cache to a local pull.  Everything is timed on this host's clock.
t0_case() {
    local size=$1 count=$2 ipc cache
    new_run local T0 "s$size"
    start_collector
    # ipc:// paths are limited to ~107 chars, so keep this short, not in $RUN_DIR
    ipc=$(mktemp -d /tmp/fcipc.XXXXXX)
    head -c "$size" /dev/urandom > "$RUN_DIR/msg"
    cat > "$RUN_DIR/cache.json" <<JSON
{ "inurl": "tcp://127.0.0.1:$CACHE_IN", "outurl": "tcp://127.0.0.1:$CACHE_OUT",
  "type": "LockFreePush", "helper_threads": 0, "io_threads": 2, "hwm": 10,
  "verbose": false, "metrics": true, "metrics_interval": 1,
  "cache_id": $CACHE_ID, "expected_producers": 1 }
JSON
    write_meta "size=$size" "count=$count" "cache_config=cache.json"

    clock_offsets before laptop
    local T="tcp://127.0.0.1:$COLLECTOR_PORT/$RUN_ID"
    python3 "$SCRIPTS/gather_fastcache.py" --cache-id $CACHE_ID --ipc-dir "$ipc" \
        --timing "$T" --idle 5 & local G=$!
    podman run --rm --network host -v "$ipc:/tmp" \
        -v "$RUN_DIR/cache.json:/config.json:ro" "$FASTCACHE_IMAGE" \
        lclstream-fastcache /config.json >"$RUN_DIR/cache.log" 2>&1 & cache=$!
    # Don't probe the port: fastcache counts a bare TCP connect as a producer
    # that came and went, and shuts down (expected_producers).
    wait_log "$RUN_DIR/cache.log" "Starting Lockfree forward. Receiver" 30
    local P; start_consumer "tcp://127.0.0.1:$CACHE_OUT" "$T" "$RUN_DIR/pull.log"
    sleep 1
    local files=(); local i; for ((i=0; i<count; i++)); do files+=("$RUN_DIR/msg"); done
    timeout "$CASE_TIMEOUT" "$LCLSTREAM" push -n 1 --addr "tcp://127.0.0.1:$CACHE_IN" --timing "$T" \
        "${files[@]}" 2>"$RUN_DIR/push.log" || note "push failed (see push.log)"
    wait "$P" || note "pull exited non-zero (see pull.log)"
    timeout 30 podman wait --ignore "$(podman ps -q --filter ancestor=$FASTCACHE_IMAGE)" 2>/dev/null || true
    wait "$cache" 2>/dev/null; wait "$G"
    clock_offsets after laptop
    stop_collector
    rm -rf "$RUN_DIR/msg" "$ipc"
    check_totals "$size" "$count"
    note "T0 size=$size count=$count -> $RUN_DIR"
}

# check_totals SIZE COUNT : bytes seen at each stage must equal SIZE*COUNT
check_totals() {
    python3 - "$RUN_DIR/raw" "$1" "$2" <<'PY' || die "stage totals disagree"
import glob, json, sys
raw, size, count = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
want = size * count
ok = True
for f in sorted(glob.glob(f"{raw}/*.jsonl")):
    recs = [json.loads(x) for x in open(f)]
    got = sum(r["bytes"] for r in recs if r["ev"] in ("rx", "tx"))
    flag = "" if got == want else "  <-- MISMATCH"
    ok &= got == want
    print(f"  {f.split('/')[-1]:<40} {got:>14} bytes{flag}")
sys.exit(0 if ok else 1)
PY
}

run_test() {
    local test=$1; shift
    need podman; need python3
    [ -x "$LCLSTREAM" ] || die "lclstream not found at $LCLSTREAM (set LCLSTREAM)"
    case "$test" in
        T0)  # SIZES: message sizes; COUNT_<size> or COUNT overrides the per-size default
            local s c
            for s in ${SIZES:-8192 1048576 67117364}; do
                case "$s" in 8192) c=5000;; 1048576) c=500;; *) c=10;; esac
                local v="COUNT_$s"; c=${!v:-${COUNT:-$c}}
                t0_case "$s" "$c"
            done;;
        T3)
            check_stack
            die "T3 not implemented yet: needs the API's cache metrics path (see README)";;
        T1|T2|T5|T6) die "$test not implemented yet";;
        *) die "unknown test $test";;
    esac
}
