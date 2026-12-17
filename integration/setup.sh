#!/bin/bash
# Create the test venv and certified identity.  Idempotent.
#
#   ./setup.sh [-s sources.env]
#
# The venv ($IT_VENV, default under the cache dir) holds the client tools used
# by the tests: certified, psik and lclstream (from LCLSTREAM_SRC).  The identity
# is created by `certified init` in $IT_VENV/etc/certified, mounted into every
# container.  `pip freeze` of the venv goes to $IT_OUT/locks/venv.requirements.txt.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/common.sh"; . "$HERE/lib/sources.sh"

SOURCES=$HERE/sources.env
[ "${1:-}" = -s ] && SOURCES=$2
load_sources "$SOURCES"

export VIRTUAL_ENV=$IT_VENV
[ -x "$IT_VENV/bin/python" ] || python3 -m venv "$IT_VENV"
export PATH="$IT_VENV/bin:$PATH"

fetch_source LCLSTREAM
# An unchanged source is a no-op; certified and psik are installed unpinned.
stamp="${S_COMMIT[LCLSTREAM]} ${S_DIRTY[LCLSTREAM]}"
if [ "$(cat "$IT_VENV/.lclstream-stamp" 2>/dev/null)" != "$stamp" ]; then
    pip install -q certified psik "${S_CTX[LCLSTREAM]}"
    echo "$stamp" > "$IT_VENV/.lclstream-stamp"
fi
if ! [ -d "$IT_VENV/etc/certified" ]; then
    certified init --host localhost --host 127.0.0.1 --host ::1 'Test Developer'
fi

mkdir -p "$IT_OUT/locks"
pip freeze --all | sed "s|^lclstream @ file://.*|# lclstream: ${S_COMMIT[LCLSTREAM]}${S_DIRTY[LCLSTREAM]:+ dirty ${S_DIRTY[LCLSTREAM]}} (${S_SPEC[LCLSTREAM]##*/})|" \
    > "$IT_OUT/locks/venv.requirements.txt"
echo "venv: $IT_VENV"
