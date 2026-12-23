#!/bin/bash
# Does the random generator limit the producer?  Same stream with and without
# it (test_rng, test_frozen), against 1..N parallel receivers; prints a table.
#
#   rng-vs-frozen.sh [PROCS...]        default: 1 2 4 8
#
# Needs the lclstream venv loaded, REMOTE_BIN (or `remote` on PATH) and the integration stack
# (see rng-vs-frozen.md; this script starts it if it is not up).  Run it from
# developerdocs/: results go to ./results/.
# RANKS: lclstreamer ranks of the bench profile (messages are checked against it).
#
# Sourced (integration/timing.sh), it only defines run(): set OUT first.
BENCH=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
B=$BENCH/scripts T=$BENCH/templates
: "${RANKS:=16}"

# run LABEL REQUEST PROCS: one collected run; the receivers run through remote-cmd.
# One message per event (batch_size 1), RANKS x events-per-rank of them.
run() {
    local want=$((RANKS * $(awk '/number_of_events_to_generate/{print $2}' "$T/$2.yaml")))
    python3 "$B/collected.py" --remote benchlocal --collector-host 127.0.0.1 --out "$OUT" \
        --expect-messages "$want" "$1" \
        python3 benchmarks/scripts/with_lcls.py --server https://localhost:8000 "benchmarks/templates/$2.yaml" \
        python3 benchmarks/scripts/pull.py -p "$3" -n 1 | tail -n 1
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    command -v lclstream >/dev/null && { [ -x "${REMOTE_BIN:-}" ] || command -v remote >/dev/null; } || { echo "load the lclstream venv and set REMOTE_BIN (or put remote-cmd's \`remote\` on PATH)" >&2; exit 1; }
    podman ps --format '{{.Names}}' | grep -qx it-api || "$BENCH/../integration/stack/up.sh" bench
    OUT=results/rng-vs-frozen-$(date -u +%Y%m%dT%H%M%SZ)
    for p in ${@:-1 2 4 8}; do
        run test_rng-p$p    rng_small    $p || true
        run test_frozen-p$p frozen_small $p || true
    done
    python3 "$B/compare.py" "$OUT"
fi
