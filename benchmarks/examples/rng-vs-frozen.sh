#!/bin/bash
# Does the random generator limit the producer?  Same stream with and without
# it (test_rng, test_frozen), against 1..N parallel receivers; prints a table.
#
#   rng-vs-frozen.sh [PROCS...]        default: 1 2 4 8
#
# Needs the integration stack (see rng-vs-frozen.md):  integration/setup.sh,
# integration/build.sh, then `integration/stack/up.sh bench` (this script starts
# the stack if it is not up).  REMOTE_BIN: path of the remote-cmd `remote` client.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
BENCH=$HERE/..
IT=$BENCH/../integration
B=$BENCH/scripts T=$BENCH/templates
: "${IT_CACHE:=$HOME/.cache/lclstream-integration}"
export VIRTUAL_ENV=$IT_CACHE/venv PATH=$IT_CACHE/venv/bin:$PATH
export REMOTE_BIN=${REMOTE_BIN:-$(command -v remote)}
[ -f "$IT_CACHE/last/images.env" ] || { echo "no images: run integration/setup.sh and build.sh first" >&2; exit 1; }
podman ps --format '{{.Names}}' | grep -qx it-api || "$IT/stack/up.sh" bench

OUT=$IT/results/rng-vs-frozen-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$OUT"
# run LABEL REQUEST PROCS: one collected run; the receivers run through remote-cmd.
run() {
    python3 "$B/collected.py" --remote benchlocal --collector-host 127.0.0.1 --out "$OUT" "$1" \
        python3 "$B/with_lcls.py" --server https://localhost:8000 "$T/$2.yaml" \
        python3 "$B/pull.py" -p "$3" -n 1 | tail -1
}
for p in ${@:-1 2 4 8}; do
    run test_rng-p$p    rng_small    $p
    run test_frozen-p$p frozen_small $p
done
python3 "$B/compare.py" "$OUT"
