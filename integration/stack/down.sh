#!/bin/bash
# Stop and remove the stack's containers and its remote_server.  Touches only
# the containers named in lib/common.sh and the pid up.sh recorded.
#   stack/down.sh [quiet]
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/common.sh"
for c in "${IT_CONTAINERS[@]}"; do
    podman container exists "$c" 2>/dev/null && { podman rm -f "$c" >/dev/null; [ "${1:-}" = quiet ] || echo "removed $c"; }
done
pidf=$IT_CACHE/remote_server.pid
if [ -f "$pidf" ]; then
    pid=$(cat "$pidf"); grep -q remote_server "/proc/$pid/cmdline" 2>/dev/null && kill "$pid"
    rm -f "$pidf" "/run/user/$(id -u)/benchlocal.sock"
fi
exit 0
