#!/bin/bash
# Runs INSIDE the dials-streaming container (cwd /data, the bound work dir).
#   start_consumer.sh ZMQ_URI        e.g. tcp://10.139.0.13:30100
# Writes consumer.phil for the given address and runs the orchestrator.
# The pusher binds ZMQ_URI; the consumer connects to it (external_source_mode=connect).
# Env: DSP_PHIL (stills_process params, default /data/dsp.phil), OUT (default /data/out/run51),
#      NPOOLS (default 1), NARCH (default 2), TIMEOUT (seconds, default 0 = run until killed).
set -eu
uri=${1:?usage: start_consumer.sh tcp://HOST:PORT}
case $uri in tcp://*:*) ;; *) echo "only tcp://HOST:PORT supported: $uri" >&2; exit 2;; esac
hp=${uri#tcp://}; ip=${hp%:*}; port=${hp##*:}
out=${OUT:-/data/out/run51}; mkdir -p "$out"
cat > /data/consumer.phil <<PHIL
stream_api = lcls
registry {
    registry = *phil
    phil { process_params = ${DSP_PHIL:-/data/dsp.phil} }
}
output { output_dir = $out }
compression { algorithm = zstd }
networking {
    n_pools_per_node = ${NPOOLS:-1}
    n_archivers_per_node = ${NARCH:-2}
    external_source_mode = connect
    ip { compute_source = $ip }
    ports { compute_source = $port }
}
PHIL
echo "consumer: connect to $ip:$port, output $out" >&2
if [ "${TIMEOUT:-0}" -gt 0 ]; then
  exec timeout "$TIMEOUT" dials_streaming.orchestrator /data/consumer.phil
fi
exec dials_streaming.orchestrator /data/consumer.phil
