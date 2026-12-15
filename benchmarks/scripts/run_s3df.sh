# sdfdtn002 driver.  Sourced by run.sh (`run.sh slac --remote dtn|perlmutter|lux TEST`);
# defines run_test TEST.  Work in progress.
#
# Everything here runs natively (no containers) on sdfdtn002: the collector, the
# cache, the producers.  The consumer runs on the --remote system through
# remote-cmd.  Output goes to <remote>/<TEST>/<run id> (T1/T2: sdfdtn002/...).
#
#   T0  WAN baseline: cache + `lclstream push` here, `lclstream pull` on REMOTE
#   T1  lclstreamer random source, MsgPack serializer -> local `lclstream pull`
#   T2  same with the HDF5 serializer (serialization tax = T2 vs T1)
#   T4  the API starts the cache and producer (real psana2 data, or the
#       `lclstream push` producer in lclstream_api.yaml); the REMOTE consumer
#       asks the API for the transfer.  This script only checks the stack.
#
# Environment: SRC (the stack checkout), PUBLIC_IP, SIZES, COUNT_<size>, COUNT,
# T0_CONSUMER, REMOTE_CONSUMER (T4), T4_TIMEOUT, CASE_TIMEOUT.

SRC=${SRC:-/sdf/home/r/rogersdd/lclstream/src}
PUBLIC_IP=${PUBLIC_IP:-134.79.23.42}
COLLECTOR_HOST=${COLLECTOR_HOST:-$PUBLIC_IP}
FASTCACHE_BIN=${FASTCACHE_BIN:-$SRC/fastcache/lclstream-fastcache}
LCLSTREAM=${LCLSTREAM:-$SRC/lclstream/.venv/bin/lclstream}
# gather_fastcache.py needs pyzmq: use lclstream's venv python, not system python3.
PYTHON=${PYTHON:-$(dirname "$LCLSTREAM")/python}
LCLSTREAMER=${LCLSTREAMER:-$SRC/lclstreamer/.pixi/envs/psana2/bin/lclstreamer}
CASE_TIMEOUT=${CASE_TIMEOUT:-300}
CACHE_ID=${CACHE_ID:-12345}
CACHE_IN=${CACHE_IN:-31001}      # outside the API's 31101-31800 range
CACHE_OUT=${CACHE_OUT:-31002}
[ -f "$CERTIFIED_CONFIG/id.crt" ] || CERTIFIED_CONFIG=/sdf/home/r/rogersdd/lclstream/certificates/dtn
export LCLSTREAM_TIMING_WINDOW=${LCLSTREAM_TIMING_WINDOW:-0.01}

# The site directory is the consumer's system.
s3df_site() { echo "${REMOTE:-sdfdtn002}"; }

# Clock offsets: this host is the reference (the collector runs here), so its own
# offset is ~0; the remote's is measured through remote-cmd.
s3df_clocks() {  # before|after
    (REMOTE=; clock_offsets "$1" sdfdtn002)
    [ -z "${REMOTE:-}" ] || clock_offsets "$1" "$REMOTE"
}

# Point OUT/current at this run so jobs started by the API (whose scripts
# are static) report to tcp://HOST:PORT/current.
# $BENCH/current is the same directory by absolute path, for job scripts that
# write files into the run (producer-node clock offsets).
link_current() {
    ln -sfn "$RUN_ID" "$BENCH/$RUN_SITE/$RUN_TEST/current"
    ln -sfn "$RUN_DIR" "$BENCH/current"
}

# Native-run meta: no podman images.
s3df_meta() { write_meta "$@" "fastcache_bin=$FASTCACHE_BIN" \
    "fastcache_git=$(git -C "$SRC/fastcache" describe --always --dirty 2>/dev/null)" \
    "tcp_wmem=$(sysctl -n net.ipv4.tcp_wmem 2>/dev/null | tr '\t' ' ')" \
    "tcp_rmem=$(sysctl -n net.ipv4.tcp_rmem 2>/dev/null | tr '\t' ' ')" \
    "tcp_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"; }

# Bytes at every stage must agree (reports, doesn't die: T1/T2 compare
# serialized sizes, which are not known in advance).
check_equal() {  # RAW_DIR
    python3 - "$1" <<'PY' || die "stage totals disagree"
import glob, json, sys
tot = {}
for f in sorted(glob.glob(sys.argv[1] + "/*.jsonl")):
    recs = [json.loads(x) for x in open(f)]
    tot[f.split("/")[-1]] = (sum(r.get("bytes", 0) for r in recs if r["ev"] in ("rx", "tx")),
                              sum(r.get("n", 0) for r in recs if r["ev"] in ("rx", "tx")))
for k, (b, n) in tot.items():
    print(f"  {k:<44} {b:>14} bytes {n:>7} msgs")
sys.exit(0 if len({v[0] for v in tot.values()}) == 1 else 1)
PY
}

# ---- T0 over the WAN -------------------------------------------------------
t0_wan_case() {  # SIZE COUNT
    local size=$1 count=$2 cache G P T
    # A leftover process on our ports would be mistaken for the producer.
    for port in $CACHE_IN $CACHE_OUT; do
        ! (echo > "/dev/tcp/127.0.0.1/$port") 2>/dev/null || die "port $port is in use (stale cache or consumer?)"
    done
    new_run "$(s3df_site)" T0 "s$size${LABEL:+-$LABEL}"
    start_collector
    T="tcp://127.0.0.1:$COLLECTOR_PORT/$RUN_ID"
    head -c "$size" /dev/urandom > "$RUN_DIR/msg"
    cat > "$RUN_DIR/cache.json" <<JSON
{ "inurl": "tcp://127.0.0.1:$CACHE_IN", "outurl": "tcp://$PUBLIC_IP:$CACHE_OUT",
  "type": "LockFreePush", "helper_threads": 0, "io_threads": 2, "hwm": 10,
  "verbose": false, "metrics": true, "metrics_interval": ${METRICS_INTERVAL:-1},
  "cache_id": $CACHE_ID, "expected_producers": 1 }
JSON
    s3df_meta "size=$size" "count=$count" "cache_config=cache.json" "consumer=${REMOTE:-local}" "label=${LABEL:-}" "metrics_interval=${METRICS_INTERVAL:-1}"
    s3df_clocks before
    "$PYTHON" "$SCRIPTS/gather_fastcache.py" --cache-id $CACHE_ID --timing "$T" --idle 5 & G=$!
    sleep 1; kill -0 "$G" 2>/dev/null || die "gather_fastcache.py exited at start (is pyzmq in $PYTHON?)"
    "$FASTCACHE_BIN" "$RUN_DIR/cache.json" >"$RUN_DIR/cache.log" 2>&1 & cache=$!
    track "$G" "$cache"
    wait_log "$RUN_DIR/cache.log" "Starting Lockfree forward. Receiver" 30
    # The consumer dials the cache's public address and reports to the collector.
    local old_rc=${REMOTE_CONSUMER:-}
    REMOTE_CONSUMER=${T0_CONSUMER:-"lclstream pull -q -d %URL% --timing %TIMING% >/dev/null"}
    CONSUMER_URL="tcp://$PUBLIC_IP:$CACHE_OUT" CONSUMER_TIMING="tcp://$COLLECTOR_HOST:$COLLECTOR_PORT/$RUN_ID"
    start_consumer "tcp://$PUBLIC_IP:$CACHE_OUT" "$T" "$RUN_DIR/pull.log"
    REMOTE_CONSUMER=$old_rc
    track "$P"
    # The remote command starts after a human approves it: wait for the
    # consumer's `start` record rather than a fixed time.
    wait_log_glob "$RUN_DIR/raw/consumer.*.jsonl" '"ev": "start"' "${CONSUMER_WAIT:-300}"
    sleep "${CONSUMER_SETTLE:-2}"    # let its dial complete
    grep -q "Producer connected" "$RUN_DIR/cache.log" && die "a producer connected before ours: stale process on $CACHE_IN (see cache.log)"
    local files=() i; for ((i=0; i<count; i++)); do files+=("$RUN_DIR/msg"); done
    timeout "$CASE_TIMEOUT" "$LCLSTREAM" push -n 1 --addr "tcp://127.0.0.1:$CACHE_IN" --timing "$T" \
        "${files[@]}" 2>"$RUN_DIR/push.log" || note "push failed (see push.log)"
    wait "$P" || note "consumer exited non-zero (see pull.log)"
    wait "$cache" 2>/dev/null; wait "$G"
    s3df_clocks after
    stop_collector
    rm -f "$RUN_DIR/msg"
    check_equal "$RUN_DIR/raw" || true
    note "T0 size=$size count=$count -> $RUN_DIR"
}

# ---- T1 / T2: lclstreamer serialization cost ---------------------------------
# SIZE is the array size in bytes (float32): events*SIZE bytes before
# serializing.
t12_case() {  # T1|T2 SIZE COUNT
    local test=$1 size=$2 count=$3 ser P T
    new_run "$(s3df_site)" "$test" "s$size"
    start_collector
    T="tcp://127.0.0.1:$COLLECTOR_PORT/$RUN_ID"
    if [ "$test" = T1 ]; then ser="type: MsgpackBinarySerializer"
    else ser=$'type: HDF5BinarySerializer\n    compression_level: 0\n    fields:\n        random: /data/random'; fi
    cat > "$RUN_DIR/lclstreamer.yaml" <<YAML
source_identifier: "none"
skip_incomplete_events: false
data_sources:
    random:
        type: GenericRandomNumpyArray
        array_shape: $((size / 4))
        array_dtype: float32
event_source:
    type: InternalEventSource
    number_of_events_to_generate: $count
processing_pipeline:
    type: BatchProcessingPipeline
    batch_size: 1
data_serializer:
    $ser
data_handlers:
  - type: BinaryDataStreamingDataHandler
    urls: ["tcp://127.0.0.1:$CACHE_IN"]
    distribute: False
    buffer: 0
    role: client
    library: zmq
    socket_type: push
YAML
    s3df_meta "size=$size" "count=$count" "serializer=$test"
    s3df_clocks before
    start_consumer_listen "tcp://127.0.0.1:$CACHE_IN" "$T" "$RUN_DIR/pull.log"; P=$LISTEN_PID
    sleep 1
    timeout "$CASE_TIMEOUT" "$LCLSTREAMER" --config "$RUN_DIR/lclstreamer.yaml" --timing "$T" \
        >"$RUN_DIR/lclstreamer.log" 2>&1 || note "lclstreamer failed (see lclstreamer.log)"
    wait "$P" || note "pull exited non-zero (see pull.log)"
    s3df_clocks after
    stop_collector
    check_equal "$RUN_DIR/raw" || true
    note "$test size=$size count=$count -> $RUN_DIR"
}

# Listening consumer for T1/T2 (the producer connects).
start_consumer_listen() {  # URL TIMING LOG ; sets LISTEN_PID
    timeout "$CASE_TIMEOUT" "$LCLSTREAM" pull -q -l "$1" --timing "$2" >/dev/null 2>"$3" &
    LISTEN_PID=$!
}

# ---- T4: through the API ---------------------------------------------------------
t4_case() {
    [ -n "${REMOTE:-}" ] || die "T4 needs --remote (the consumer system)"
    check_stack
    new_run "$REMOTE" "${TEST_ID:-T4}" "${LABEL:-}"
    start_collector
    link_current
    s3df_meta "consumer=$REMOTE" "api_yaml=$(sha1sum "$BENCH/lclstream_api.yaml" | cut -c1-12)"
    s3df_clocks before
    # The consumer script asks the API for the transfer (mTLS), starts reading,
    # and ends when the stream does.  %URL% is the API's address as seen from there.
    local P
    CASE_TIMEOUT=${T4_TIMEOUT:-1800}
    CONSUMER_URL=${CONSUMER_URL:-https://sdfdtn002.slac.stanford.edu:4433}   # the cert is not valid for the IP
    CONSUMER_TIMING="tcp://$COLLECTOR_HOST:$COLLECTOR_PORT/current"
    start_consumer "$CONSUMER_URL" "$CONSUMER_TIMING" "$RUN_DIR/consumer.log"
    wait "$P" || note "consumer exited non-zero (see consumer.log)"
    sleep 6                                   # the gatherer's --idle 5
    s3df_clocks after
    stop_collector
    check_equal "$RUN_DIR/raw" || true
    note "T4 -> $RUN_DIR  (psik job dirs: copy by hand from the API's prefix)"
}

run_test() {
    local test=$1; shift
    need python3
    [ -x "$FASTCACHE_BIN" ] || die "no fastcache binary at $FASTCACHE_BIN (set FASTCACHE_BIN)"
    [ -x "$LCLSTREAM" ] || die "lclstream not found at $LCLSTREAM (set LCLSTREAM)"
    local s c v
    case "$test" in
        T0)  [ -n "${REMOTE:-}" ] || note "T0 without --remote: consumer on this host (host-only baseline, via PUBLIC_IP)"
             for s in ${SIZES:-8192 1048576 67117364}; do
                 case "$s" in 8192) c=5000;; 1048576) c=500;; *) c=10;; esac
                 v="COUNT_$s"; t0_wan_case "$s" "${!v:-${COUNT:-$c}}"
             done;;
        T1|T2) [ -x "$LCLSTREAMER" ] || die "lclstreamer not found at $LCLSTREAMER (set LCLSTREAMER)"
             for s in ${SIZES:-8192 1048576 67117364}; do
                 case "$s" in 8192) c=5000;; 1048576) c=500;; *) c=10;; esac
                 v="COUNT_$s"; t12_case "$test" "$s" "${!v:-${COUNT:-$c}}"
             done;;
        T4|T7) TEST_ID=$test t4_case;;
        T3|T5|T6) die "$test: use T4 (the API path; swap the producer in lclstream_api.yaml for T5/T6)";;
        *) die "unknown test $test";;
    esac
}
