#!/bin/bash
# Bandwidth vs batch size: frozen 1 MiB events, HDF5 serializer, P parallel receivers.
#
#   batch-scaling.sh [BATCH...]          default: 1 8 16 32 64 128 256
#   P=32 batch-scaling.sh                receivers (default 16)
#   REMOTE=lux RANKS=64 COLLECTOR_HOST=... API=... batch-scaling.sh
#                                        receivers at a remote site, producers on S3DF
#
# The stack must be up (integration/stack/up.sh bench), or the API reachable at
# $API.  Needs the lclstream venv loaded and REMOTE_BIN (or `remote` on PATH).  RANKS must match
# the producer job; EVENTS (default 32768) is the total per run, so
# messages = EVENTS / batch, and they are checked.  Output: ./results/ unless OUT.
set -euo pipefail
B=$(cd "$(dirname "$0")/../scripts" && pwd)
command -v lclstream >/dev/null && { [ -x "${REMOTE_BIN:-}" ] || command -v remote >/dev/null; } || { echo "load the lclstream venv and set REMOTE_BIN (or put remote-cmd's \`remote\` on PATH)" >&2; exit 1; }
: "${P:=16}" "${REMOTE:=benchlocal}" "${COLLECTOR_HOST:=127.0.0.1}" "${API:=https://localhost:8000}"
# RANKS: the producer job's ranks (16 locally, 64 on S3DF); EVENTS: total per run.
: "${RANKS:=16}" "${EVENTS:=32768}"
PER_RANK=$((EVENTS / RANKS))
OUT=${OUT:-results/batch-scaling-$(date -u +%Y%m%dT%H%M%SZ)}

# The receivers' command runs where REMOTE starts (the developerdocs checkout).
for b in ${@:-1 8 16 32 64 128 256}; do
    python3 "$B/collected.py" --remote "$REMOTE" --collector-host "$COLLECTOR_HOST" --out "$OUT" \
        --expect-messages $((EVENTS / b)) hdf5-b$b-p$P \
        python3 benchmarks/scripts/with_lcls.py --server "$API" --set processing_pipeline.batch_size=$b \
            --set event_source.number_of_events_to_generate=$PER_RANK benchmarks/templates/t7_hdf5_frozen.yaml \
        python3 benchmarks/scripts/pull.py -p "$P" -n 1 | tail -n 1 || true
done
python3 "$B/compare.py" "$OUT"
