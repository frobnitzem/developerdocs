#!/bin/bash
# Parallel consumer: like `lclstream get`, but NPROC separate receiver processes
# (no shared interpreter, so no GIL limit), each with NDIAL PULL connections.
#
#   pget.sh SERVER NPROC NDIAL CONFIG [TIMING]
#
# SERVER  API base URL, e.g. https://sdfdtn002.slac.stanford.edu:4433
# CONFIG  the lclstreamer request (yaml), POSTed as is
# TIMING  collector URL (same meaning as `lclstream pull --timing`)
#
# Needs `message` (certified) and `lclstream` on PATH; no jq: the two fields we
# need are cut out of the JSON reply with sed.  The payload goes to /dev/null;
# receiver stderr is kept in $PGET_LOGDIR (default: .) as pget-<i>.log.
set -u
SERVER=${1:?SERVER} NPROC=${2:?NPROC} NDIAL=${3:?NDIAL} CONFIG=${4:?CONFIG} TIMING=${5:-}
LOGDIR=${PGET_LOGDIR:-.}; mkdir -p "$LOGDIR"

field() { sed -n "s/.*[{, ]\"$1\": *\"\([^\"]*\)\".*/\1/p" | head -1; }

reply=$(message -X POST "$SERVER/v1/transfers" --yaml "$CONFIG") || { echo "pget: request failed: $reply" >&2; exit 1; }
url=$(printf '%s\n' "$reply" | field url)
id=$(printf '%s\n' "$reply" | field id)
[ -n "$url" ] || { echo "pget: no url in reply: $reply" >&2; exit 1; }
echo "pget: transfer $id at $url, $NPROC receivers x $NDIAL dials" >&2

pids=()
cleanup() {
    kill "${pids[@]}" 2>/dev/null
    [ -n "$id" ] && message -X DELETE "$SERVER/v1/transfers/$id" >/dev/null 2>&1
}
trap 'cleanup; exit 130' INT TERM

for i in $(seq "$NPROC"); do
    lclstream pull -v -d "$url" -n "$NDIAL" ${TIMING:+--timing "$TIMING"} \
        >/dev/null 2>"$LOGDIR/pget-$i.log" &
    pids+=($!)
done
rc=0
for p in "${pids[@]}"; do wait "$p" || rc=1; done
[ -n "$id" ] && message -X DELETE "$SERVER/v1/transfers/$id" >/dev/null 2>&1   # a no-op once finished
exit $rc
