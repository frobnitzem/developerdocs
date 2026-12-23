#!/bin/bash
# Timing test: one frozen-stream transfer, measured, over mTLS.
#
#   ./timing.sh                (SOURCES=file to choose sources; default dev-sources.env)
#
# The frozen run of benchmarks/examples/rng-vs-frozen.sh (16 lclstreamer ranks,
# 4 receivers): the stack's producer, cache and receivers all report to the
# timing collector, and the run must deliver every message (RANKS x events).
# Needs a lclstreamer with --timing, hence dev-sources.env.  REMOTE_BIN (the remote-cmd `remote` client) or
# `remote` on PATH: the receivers run through it.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/common.sh"
SOURCES=${SOURCES:-$HERE/dev-sources.env}

it_begin timing
it_stack bench
command -v remote >/dev/null || fail "put remote-cmd's \`remote\` client on PATH"

OUT=$IT_OUT
. "$HERE/../benchmarks/examples/rng-vs-frozen.sh"
line=$(run timing-frozen-p4 frozen_small 4) || true
echo "$line"
case $line in
    ok*) pass "frozen stream: $line" ;;
    *)   fail "frozen stream: ${line:-no verdict}" ;;
esac
echo "results in ${IT_OUT#$IT_ROOT/}"
