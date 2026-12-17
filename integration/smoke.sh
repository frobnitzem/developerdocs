#!/bin/bash
# Smoke test: one transfer, end to end, over mTLS.
#
#   ./smoke.sh                 (SOURCES=file to choose sources; default sources.env)
#
# psik_api accepts the jobs, they start fastcache and lclstreamer, the API creates
# the transfer, and `lclstream pull` receives every event.
# The stream ends when fastcache's idle timer fires (see profiles/*/lclstream_api.yaml);
# a pull that never ends fails on PULL_TIMEOUT.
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
id=$(echo "$resp" | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])" 2>/dev/null || true)
url=$(echo "$resp" | python3 -c "import sys,json; print(json.load(sys.stdin)['url'])" 2>/dev/null || true)
[ -n "$url" ] || fail "transfer creation returned no url: $resp"
pass "transfer created: $url"

it_pull "$url" "$want"
pass "pulled all $PULLED entries"

# psik callbacks must reach the API.  Once both jobs are final the API releases the
# transfer, and GET /v1/transfers/ID answers 404 "Transfer is not active"; and no
# callback may have been rejected.  (A remote psik job calls back with its own
# jobid; see docs/integration-testing.md.)
code=200
for _ in $(seq "${CALLBACK_TIMEOUT:-30}"); do
    code=$(curl -s -o /dev/null -w '%{http_code}' "${tls[@]}" "https://localhost:8000/v1/transfers/$id")
    [ "$code" = 404 ] && break
    sleep 1
done
[ "$code" = 404 ] || fail "transfer still active ${CALLBACK_TIMEOUT:-30}s after the pull: the API did not see both jobs finish"
rejected=$(podman logs it-api 2>&1 | grep -c 'POST /v1/callback.* 404' || true)
[ "$rejected" -eq 0 ] || fail "$rejected psik callbacks were rejected with 404 (Job not found)"
pass "psik callbacks: the API saw both jobs finish and rejected none"
echo "results in ${IT_OUT#$IT_ROOT/}"
