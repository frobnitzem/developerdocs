#!/bin/bash
# Start the test stack and leave it running (down.sh stops it).
#
#   stack/up.sh PROFILE        PROFILE = smoke | bench | auth
#
#   smoke  it-producer (psik_api :4433, lclstreamer, fastcache), it-api (:8000, mTLS)
#   bench  smoke + remote_server on a unix socket, benchmarks/scripts mounted in
#          the producer, API yaml with fastcache metrics and the timing gatherer
#   auth   smoke + Dex (:5556) and oauth2-proxy (:4180); the API takes bearer JWTs
#
# Uses the images from the last build.sh run ($IT_OUT/images.env), and the venv
# and identity from setup.sh (run on demand).  Starts by removing containers of
# the same names; refuses to continue if another program holds a needed port.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/common.sh"
profile=${1:?usage: up.sh smoke|bench|auth}
[ -d "$HERE/../profiles/$profile" ] || { echo "unknown profile: $profile" >&2; exit 2; }

[ -n "${IT_IMAGE_PRODUCER:-}" ] || { [ -f "$IT_OUT/images.env" ] && . "$IT_OUT/images.env"; }
[ -n "${IT_IMAGE_PRODUCER:-}" ] || { echo "no producer image: run build.sh first" >&2; exit 1; }
API_IMAGE=${IT_IMAGE_API:-localhost/lclstream-api:latest}
CERT=$IT_VENV/etc/certified
# The API image is built by hand for now; record which one the run used.
podman image inspect "$API_IMAGE" --format '{{.Id}} created {{.Created}}' > "$IT_OUT/api-image.txt" \
    || { echo "no API image $API_IMAGE: build it from src/lclstream_api (see AGENTS.md)" >&2; exit 1; }
[ -d "$CERT" ] || "$HERE/../setup.sh"

"$HERE/down.sh" quiet
ports=(4433 8000); [ "$profile" = auth ] && ports+=(5556 4180)
for p in "${ports[@]}"; do
    if (echo > /dev/tcp/127.0.0.1/"$p") 2>/dev/null; then
        echo "port $p is already in use; containers publishing on the host network:" >&2
        podman ps --format '  {{.Names}}  {{.Image}}' >&2
        exit 1
    fi
done

mounts=()
[ "$profile" = bench ] && mounts+=(-v "$HERE/../../benchmarks/scripts:/bench/scripts:ro")
podman run --network host --name it-producer -d -v "$CERT:/etc/certified" \
    "${mounts[@]}" "$IT_IMAGE_PRODUCER" >/dev/null
require=1; [ "$profile" = auth ] && require=0
podman run --network host --name it-api -d -v "$CERT:/etc/certified" \
    -e REQUIRE_CLIENT_CERT=$require \
    -v "$HERE/../profiles/serve.py:/app/serve.py:ro" \
    -v "$HERE/../profiles/$profile/lclstream_api.yaml:/etc/lclstream_api.yaml:ro" \
    "$API_IMAGE" /app/.venv/bin/python /app/serve.py >/dev/null

if [ "$profile" = auth ]; then
    (cd "$HERE/../../oauth2" && NAME=it-dex ./dex.sh >/dev/null && wait_for_port dex 5556)
    (cd "$HERE/../../oauth2" && NAME=it-proxy ./proxy.sh >/dev/null)
fi

if [ "$profile" = bench ]; then
    # REMOTE_BIN is the `remote` client, as in benchmarks/scripts; remote_server sits beside it.
    REMOTE=${REMOTE_BIN:-$(command -v remote 2>/dev/null || true)}
    [ -x "$REMOTE" ] && [ -x "$(dirname "$REMOTE")/remote_server" ] \
        || { echo "remote-cmd not found: set REMOTE_BIN to the path of its 'remote' client" >&2; exit 1; }
    RB=$(dirname "$REMOTE")
    SOCK=/run/user/$(id -u)/benchlocal.sock
    rm -f "$SOCK"
    nohup "$RB/remote_server" --url "unix://$SOCK" >"$IT_OUT/remote_server.log" 2>&1 &
    echo $! > "$IT_CACHE/remote_server.pid"
    for _ in $(seq 20); do [ -S "$SOCK" ] && break; sleep 0.5; done
    # --auto: the server is a private (0600) unix socket on this host.
    "$RB/remote" shell benchlocal --auto --setenv default ". $IT_VENV/bin/activate" >/dev/null
fi

tls=(--cacert "$CERT/CA.crt" --cert "$CERT/id.crt" --key "$CERT/id.key")
wait_for_http psik_api https://localhost:4433/ "${tls[@]}"
wait_for_http lclstream-api https://localhost:8000/ "${tls[@]}"
[ "$profile" != auth ] || { wait_for_port oauth2-proxy 4180; sleep 3; }  # proxy fetches Dex's JWKS
echo "stack up: profile=$profile producer=$IT_IMAGE_PRODUCER"
