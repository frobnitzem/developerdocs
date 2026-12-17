D=/lustre/orion/csc741/proj-shared/rogersdd/lcls/developerdocs
C=$D/benchmarks/templates
export CONSUMER_URL=https://sdfdtn002.slac.stanford.edu:4433
#get() { echo "lclstream get --mtls --ndial $1 --server %URL% --timing %TIMING% $2 >/dev/null"; }
get() { echo "lclstream get --mtls --ndial $1 --server %URL% --timing %TIMING% $2 2>$D/benchmarks/consumer-$LABEL.log | tar -tf - | wc -l >$D/benchmarks/members-$LABEL.txt"; }

# smoke test
#REMOTE_CONSUMER="$(get 1 $C/t4_rand_msgpack.yaml)" LABEL=smoke scripts/run.sh slac --remote dtn T4

#REMOTE_CONSUMER="$(get 16 $D/DIALS-Streaming/lclstreamer-mfx101592326.yaml)" LABEL=real scripts/run.sh slac --remote dtn T4

REMOTE_CONSUMER="$(get 16 $C/t4_rand_msgpack.yaml)" LABEL=smoke-n16 scripts/run.sh slac --remote dtn T4

