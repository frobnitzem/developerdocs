#!/bin/bash
# Host side: start the DIALS consumer in the apptainer image, pointed at a zmq URI.
#   run_consumer.sh tcp://HOST:PORT
# Env: LCLS (dir holding dials-streaming.sif), WORK (bound as /data; default $LCLS/work),
#      plus DSP_PHIL / OUT / NPOOLS / NARCH / TIMEOUT, passed through to start_consumer.sh.
set -eu
uri=${1:?usage: run_consumer.sh tcp://HOST:PORT}
here=$(cd "$(dirname "$0")" && pwd)
LCLS=${LCLS:-/lustre/orion/csc741/proj-shared/rogersdd/lcls}
WORK=${WORK:-$LCLS/work}
mkdir -p "$WORK"
cp "$here/start_consumer.sh" "$WORK/"
[ -e "$WORK/dsp.phil" ] || { [ -e "$here/dsp.phil" ] && cp "$here/dsp.phil" "$WORK/"; } || true
# The image entrypoint does `cd data` then `sh -c "$@"`, so pass ONE string and start in /.
exec apptainer run --cleanenv --pwd / --bind "$WORK:/data" "$LCLS/dials-streaming.sif" \
  "env DSP_PHIL=${DSP_PHIL:-/data/dsp.phil} OUT=${OUT:-/data/out/run51} NPOOLS=${NPOOLS:-1} NARCH=${NARCH:-2} TIMEOUT=${TIMEOUT:-0} bash /data/start_consumer.sh $uri"
