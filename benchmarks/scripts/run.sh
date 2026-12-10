#!/bin/bash
# Experiment front end.
#
#   run.sh <local|slac> [--remote NAME] TEST
#
# TEST is T0..T6 (see benchmarks/README.md).  --remote names a system in
# remotes.yaml for the consumer (remote-cmd); see start_consumer in lib.sh for
# REMOTE_CONSUMER (default on dtn and lux: .../lcls/lcls/run_consumer.sh %URL%), CONSUMER_URL and CONSUMER_TIMING.  The API and
# producer containers are started by hand; this script only checks them.
#
# Environment: SIZES="8192 1048576 67117364"  COUNT_<size>=N (defaults 5000, 500, 10)  LCLSTREAM=...
set -euo pipefail
. "$(dirname "$0")/lib.sh"

[ $# -ge 2 ] || { sed -n 2,11p "$0"; exit 2; }
SITE=$1; shift
REMOTE=""
if [ "${1:-}" = "--remote" ]; then REMOTE=$2; shift 2; fi
TEST=${1:?TEST required}

case "$SITE" in
    local) . "$SCRIPTS/run_local.sh";;
    slac)  . "$SCRIPTS/run_s3df.sh";;
    *) die "site must be local or slac";;
esac
export REMOTE
# Consumer start command on each remote (same file layout on dtn and lux; the
# script sets up the environment).  Override with REMOTE_CONSUMER.
case "$REMOTE" in
    dtn|lux) : "${REMOTE_CONSUMER:=/lustre/orion/csc741/proj-shared/rogersdd/lcls/lcls/run_consumer.sh %URL%}"
             export REMOTE_CONSUMER;;
esac
[ -z "$REMOTE" ] || echo "note: remote consumer on $REMOTE; its clock offset is not measured yet" >&2
trap 'stop_collector' EXIT
run_test "$TEST"
