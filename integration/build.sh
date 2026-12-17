#!/bin/bash
# Build the integration images from the sources in a sources env file.
#
#   ./build.sh [-s sources.env] [--rebuild] [--refresh] [--native] [IMAGE...]
#
# IMAGE is one of: fastcache producer api.  (Default: all.)  Each image is tagged
# localhost/lclstream-<image>:<hash of the commits it was built from>, and :latest.
# Source code enters images only through named build contexts, so podman's layer
# cache is correct without --no-cache: a changed source invalidates its own COPY
# layer and the layers after it.  Python dependencies are resolved from PyPI when
# the source layer is built, so a new upstream release is not picked up until the
# source changes or --refresh is given.  --rebuild passes --no-cache (debugging).
#
# Provenance goes to $IT_OUT/sources.json and $IT_OUT/locks/ (default: a
# directory under the cache dir), and is printed.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/sources.sh"

SOURCES=$HERE/sources.env; REBUILD=""; REFRESH=0; MARCH=x86-64-v2; IMAGES=()
while [ $# -gt 0 ]; do
    case $1 in
        -s|--sources) SOURCES=$2; shift;;
        --rebuild)    REBUILD=--no-cache;;
        --refresh)    REFRESH=$(date +%s);;
        --native)     MARCH=native;;
        -h|--help)    sed -n '2,/^set/p' "$0" | sed '$d;s/^# \{0,1\}//'; exit 0;;
        -*)           echo "unknown option $1" >&2; exit 2;;
        *)            IMAGES+=("$1");;
    esac
    shift
done
[ ${#IMAGES[@]} -gt 0 ] || IMAGES=(fastcache producer api)
# producer copies its fastcache binary from the fastcache image
[[ " ${IMAGES[*]} " != *" producer "* || " ${IMAGES[*]} " == *" fastcache "* ]] \
    && true || IMAGES=(fastcache "${IMAGES[@]}")
IT_OUT=${IT_OUT:-$IT_CACHE/last}
mkdir -p "$IT_OUT/locks"

load_sources "$SOURCES"

# image -> the sources it contains
declare -A USES=([fastcache]="FASTCACHE" [producer]="FASTCACHE LCLSTREAMER PSIK_API"
                  [api]="LCLSTREAM LCLSTREAMER LCLSTREAM_API")

used=()
for img in "${IMAGES[@]}"; do
    [ -n "${USES[$img]:-}" ] || { echo "unknown image: $img" >&2; exit 2; }
    for n in ${USES[$img]}; do
        [[ " ${used[*]:-} " == *" $n "* ]] || used+=("$n")
    done
done
for n in "${used[@]}"; do
    fetch_source "$n"
done

for img in "${IMAGES[@]}"; do
    # shellcheck disable=SC2086
    tag=$(source_tag ${USES[$img]}); name=localhost/lclstream-$img
    ctxargs=(); labels=()
    for n in ${USES[$img]}; do
        ctxargs+=(--build-context "${n,,}=${S_CTX[$n]}")
        labels+=(--label "org.lclstream.${n,,}.commit=${S_COMMIT[$n]}")
        [ -z "${S_DIRTY[$n]}" ] || labels+=(--label "org.lclstream.${n,,}.dirty=${S_DIRTY[$n]}")
    done
    echo "== building $name:$tag"
    podman build $REBUILD --network host \
        -f "$HERE/containers/Containerfile.$img" \
        --build-arg "MARCH=$MARCH" --build-arg "REFRESH=$REFRESH" \
        --build-arg "FASTCACHE_IMAGE=localhost/lclstream-fastcache:$(source_tag FASTCACHE)" \
        "${ctxargs[@]}" "${labels[@]}" \
        -t "$name:$tag" -t "$name:latest" "$HERE/containers"
    # up.sh reads the image names from here.
    touch "$IT_OUT/images.env"
    { grep -v "^IT_IMAGE_${img^^}=" "$IT_OUT/images.env" || true
      echo "IT_IMAGE_${img^^}=$name:$tag"; } > "$IT_OUT/images.env.new"
    mv "$IT_OUT/images.env.new" "$IT_OUT/images.env"
    # Records of what went into the image; deployments can reference these.
    case $img in
        producer)  podman run --rm --entrypoint pip "$name:$tag" freeze --all \
                       | lock_requirements > "$IT_OUT/locks/producer.requirements.txt"
                   podman run --rm --entrypoint cat "$name:$tag" \
                       /usr/share/lclstream/fastcache.packages > "$IT_OUT/locks/fastcache.packages";;
        api)       podman run --rm --entrypoint pip "$name:$tag" freeze --all \
                       | lock_requirements > "$IT_OUT/locks/api.requirements.txt";;
        fastcache) podman run --rm --entrypoint cat "$name:$tag" \
                       /usr/share/lclstream/fastcache.packages \
                       > "$IT_OUT/locks/fastcache.packages";;
    esac
done

# shellcheck disable=SC2086
sources_json "${used[@]}" > "$IT_OUT/sources.json"
echo "== provenance ($IT_OUT)"
cat "$IT_OUT/sources.json"
