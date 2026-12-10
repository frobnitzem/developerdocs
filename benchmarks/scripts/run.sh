#!/bin/bash
# Experiment front end.
#
#   run.sh <local|slac> [--remote NAME] TEST
#
# TEST is T0..T6 (see benchmarks/README.md).  --remote names a system in
# remotes.yaml for the consumer (remote-cmd); not wired in yet.  The API and
# producer containers are started by hand; this script only checks them.
#
# Environment: SIZES="8192 1048576 67117364"  COUNT=50  LCLSTREAM=...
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
[ -z "$REMOTE" ] || die "--remote is not implemented yet"
trap 'stop_collector' EXIT
run_test "$TEST"
