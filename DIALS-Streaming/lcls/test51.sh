#!/bin/bash
# Test: push run51 with `lclstream push` (background), consume with the DIALS container.
# Run on a dtn/compute node where apptainer and the venv are available.
#   test51.sh [PORT]
set -u
here=$(cd "$(dirname "$0")" && pwd)
LCLS=${LCLS:-/lustre/orion/csc741/proj-shared/rogersdd/lcls}
port=${1:-30100}
addr=${ADDR:-tcp://127.0.0.1:$port}      # pusher binds here, consumer connects
source "$LCLS/../venv/bin/activate"
log=${LOG:-$LCLS/work-logs}; mkdir -p "$log"

lclstream push -n 0 --addr "$addr" "$LCLS"/run51/*.h5 >"$log/push.log" 2>&1 &
push=$!
trap 'kill $push 2>/dev/null' EXIT
sleep 3
kill -0 $push 2>/dev/null || { echo "pusher died:"; cat "$log/push.log"; exit 1; }

TIMEOUT=${TIMEOUT:-600} "$here/run_consumer.sh" "$addr" 2>&1 | tee "$log/consumer.log"
echo "pusher log: $log/push.log"
