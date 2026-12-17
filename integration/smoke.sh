#!/bin/bash
# Smoke test: one transfer, end to end, over mTLS.
#
#   ./smoke.sh                 (SOURCES=file to choose sources; default sources.env)
#
# psik_api accepts the jobs, they start fastcache and lclstreamer, the API creates
# the transfer, and `lclstream pull` receives every event.
# Needs fastcache with drain-on-disconnect (not yet upstream) to end the stream;
# without it the data arrives but the pull never finishes, and this fails on the timeout.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/common.sh"
REQ=$HERE/profiles/lclstreamer-internal.yaml

it_begin smoke
it_stack smoke
tls=(--cacert "$CERTIFIED_CONFIG/CA.crt" --cert "$CERTIFIED_CONFIG/id.crt" --key "$CERTIFIED_CONFIG/id.key")

body=$(python3 -c "import sys,yaml,json; print(json.dumps(yaml.safe_load(open(sys.argv[1]))))" "$REQ")
want=$(python3 -c "import sys,yaml; print(yaml.safe_load(open(sys.argv[1]))['event_source']['number_of_events_to_generate'])" "$REQ")

resp=$(curl -s "${tls[@]}" -X POST https://localhost:8000/v1/transfers \
        -H 'Content-Type: application/json' -d "$body")
url=$(echo "$resp" | python3 -c "import sys,json; print(json.load(sys.stdin)['url'])" 2>/dev/null || true)
[ -n "$url" ] || fail "transfer creation returned no url: $resp"
pass "transfer created: $url"

it_pull "$url" "$want"
pass "pulled all $PULLED entries"
echo "results in ${IT_OUT#$IT_ROOT/}"
