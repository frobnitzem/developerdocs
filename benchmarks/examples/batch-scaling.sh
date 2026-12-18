#!/bin/bash
# Bandwidth vs batch size: frozen 1 MiB events, HDF5 serializer, P parallel receivers.
#
#   batch-scaling.sh [BATCH...]          default: 1 8 16 32 64 128 256
#   P=32 batch-scaling.sh                receivers (default 16)
#   REMOTE=lux COLLECTOR_HOST=... batch-scaling.sh     receivers at a remote site
#
# The stack must be up (integration/stack/up.sh bench), or the API reachable at
# $API.  Event count per rank is in templates/t7_hdf5_frozen.yaml.
set -euo pipefail
B=$(cd "$(dirname "$0")/../scripts" && pwd)
T=$B/../templates/t7_hdf5_frozen.yaml
: "${P:=16}" "${REMOTE:=benchlocal}" "${COLLECTOR_HOST:=127.0.0.1}" "${API:=https://localhost:8000}"
IT_CACHE=${IT_CACHE:-$HOME/.cache/lclstream-integration}
export PATH=$IT_CACHE/venv/bin:$PATH REMOTE_BIN=${REMOTE_BIN:-$(command -v remote || true)}
[ -x "$REMOTE_BIN" ] || { echo "set REMOTE_BIN to the remote-cmd \`remote\` client" >&2; exit 1; }
OUT=${OUT:-$B/../../integration/results/batch-scaling-$(date -u +%Y%m%dT%H%M%SZ)}

for b in ${@:-1 8 16 32 64 128 256}; do
    python3 "$B/collected.py" --remote "$REMOTE" --collector-host "$COLLECTOR_HOST" --out "$OUT" hdf5-b$b-p$P \
        python3 "$B/with_lcls.py" --server "$API" --set processing_pipeline.batch_size=$b "$T" \
        python3 "$B/pull.py" -p "$P" -n 1 | tail -1 || true
done
python3 "$B/compare.py" "$OUT"
echo "figures: $OUT/$REMOTE/*/figures/cumulative.png"
