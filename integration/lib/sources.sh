# Resolve sources named in a sources env file.  Source this file; do not run it.
#
#   load_sources FILE          read FILE (see sources.env)
#   fetch_source NAME          NAME = FASTCACHE, LCLSTREAMER, ...; fills S_* below
#   source_tag NAME...         short hash of the commits (+ dirty state) of NAME...
#   sources_json NAME...       provenance record for NAME... on stdout
#
# Results, indexed by NAME:
#   S_SPEC  the spec as given        S_COMMIT  resolved commit
#   S_CTX   clean copy to pass to `podman build --build-context`
#   S_DIRTY "" or a hash of the uncommitted changes
# The context is a copy so that .git, build/ and other ignored files never reach
# podman: its COPY cache key is the content of that copy.

IT_CACHE=${IT_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/lclstream-integration}
declare -A S_SPEC S_COMMIT S_CTX S_DIRTY S_URL S_REF S_LOCAL
SOURCE_NAMES=(FASTCACHE LCLSTREAMER LCLSTREAM PSIK_API LCLSTREAM_API)

_is_url() { case $1 in *://*|git@*) return 0;; *) return 1;; esac; }

# Make a local path absolute, relative to $2; leave URLs alone.
_abs() {
    if _is_url "$1" || [ "${1#/}" != "$1" ]; then echo "$1"; return; fi
    (cd "$2" && cd "$1" 2>/dev/null && pwd) || echo "$1"
}

load_sources() {
    local file=$1 dir n var
    [ -f "$file" ] || { echo "no sources file: $file" >&2; return 1; }
    dir=$(cd "$(dirname "$file")" && pwd)
    # Overrides from the caller's environment are relative to the caller's cwd.
    for n in "${SOURCE_NAMES[@]}"; do
        var=${n}_SRC
        [ -n "${!var:-}" ] && printf -v "$var" %s "$(_abs "${!var}" "$PWD")"
    done
    . "$file"
    for n in "${SOURCE_NAMES[@]}"; do
        var=${n}_SRC
        printf -v "$var" %s "$(_abs "${!var:-}" "$dir")"
    done
}

# Split URL@ref.  The URL itself may contain '@' only in a leading git@.
_split_spec() {
    local spec=$1 pre=""
    case $spec in git@*) pre="git@"; spec=${spec#git@};; esac
    if _is_url "$pre$spec" && [[ $spec == *@* ]]; then
        S_URL[$2]=$pre${spec%@*}; S_REF[$2]=${spec##*@}
    else
        S_URL[$2]=$pre$spec; S_REF[$2]=""
    fi
}

fetch_source() {
    local n=$1 var=${1}_SRC src
    local spec=${!var:-}
    [ -n "$spec" ] || { echo "$var is not set" >&2; return 1; }
    S_SPEC[$n]=$spec
    if _is_url "$spec"; then
        S_LOCAL[$n]=""
        _split_spec "$spec" "$n"
        src=$IT_CACHE/git/${n,,}
        if ! [ -d "$src/.git" ]; then
            mkdir -p "$src"; git -C "$src" init -q
            git -C "$src" remote add origin "${S_URL[$n]}"
        fi
        git -C "$src" remote set-url origin "${S_URL[$n]}"
        # Always fetch: a moved branch must change the commit (and so the cache key).
        GIT_TERMINAL_PROMPT=0 git -C "$src" fetch -q --depth 1 origin "${S_REF[$n]:-HEAD}" \
            || { echo "cannot fetch $spec" >&2; return 1; }
        git -C "$src" checkout -q --detach -f FETCH_HEAD
        git -C "$src" clean -fdxq
    else
        [ -d "$spec" ] || { echo "$var: $spec is neither a URL nor a directory" >&2; return 1; }
        S_LOCAL[$n]=1; src=$spec
    fi

    S_COMMIT[$n]=none; S_DIRTY[$n]=""
    local top; top=$(git -C "$src" rev-parse --show-toplevel 2>/dev/null || true)
    if [ -n "$top" ] && [ "$(cd "$top" && pwd -P)" = "$(cd "$src" && pwd -P)" ]; then
        S_COMMIT[$n]=$(git -C "$src" rev-parse HEAD)
        if [ -n "$(git -C "$src" status --porcelain)" ]; then
            S_DIRTY[$n]=$( { git -C "$src" diff HEAD
                  git -C "$src" ls-files -z -o --exclude-standard | (cd "$src" && xargs -0 -r sha256sum)
                } | sha256sum | cut -c1-12)
        fi
    fi

    # Clean copy: tracked + untracked-but-not-ignored files, mtimes zeroed so
    # that the build cache sees only content.
    local ctx=$IT_CACHE/ctx/${n,,}
    rm -rf "$ctx"; mkdir -p "$ctx"
    if [ "${S_COMMIT[$n]}" != none ]; then
        git -C "$src" ls-files -z -c -o --exclude-standard \
            | tar -C "$src" --null -T - --mtime=@0 --ignore-failed-read -cf - 2>/dev/null \
            | tar -C "$ctx" -xf -
    else
        tar -C "$src" --mtime=@0 -cf - . | tar -C "$ctx" -xf -
    fi
    S_CTX[$n]=$ctx
}

source_tag() {
    local n
    for n in "$@"; do echo "$n ${S_COMMIT[$n]} ${S_DIRTY[$n]}"; done | sha256sum | cut -c1-12
}

# One JSON object per source.  Local directories are recorded by basename only,
# so the record names no host paths.
sources_json() {
    local n
    for n in "$@"; do
        python3 - "$n" "${S_URL[$n]:-}" "${S_REF[$n]:-}" "${S_COMMIT[$n]}" \
                  "${S_DIRTY[$n]}" "${S_LOCAL[$n]}" "${S_SPEC[$n]}" <<'PY'
import json, os, sys
n, url, ref, commit, dirty, local, spec = sys.argv[1:]
d = {"name": n.lower(), "commit": commit, "dirty": dirty or False}
if local:
    d["local_dir"] = os.path.basename(spec.rstrip("/"))
else:
    d["url"], d["ref"] = url, ref or "HEAD"
print(json.dumps(d))
PY
    done | python3 -c 'import json,sys; print(json.dumps([json.loads(l) for l in sys.stdin], indent=2))'
}

# Filter `pip freeze` output into a requirements file others can install from.
# Packages built from a source context show up as "name @ file:///src/..."; swap
# in the URL and commit they came from.  A local checkout has no public URL, so
# it becomes a comment naming the commit (and dirty hash).
lock_requirements() {
    local map="" n
    for n in "${SOURCE_NAMES[@]}"; do
        [ -n "${S_SPEC[$n]:-}" ] || continue
        map+="$n|${S_URL[$n]:-}|${S_COMMIT[$n]}|${S_DIRTY[$n]}|${S_LOCAL[$n]}|$(basename "${S_SPEC[$n]%%@*}")"$'\n'
    done
    python3 -c '
import re, sys
src = {}
for l in sys.argv[1].splitlines():
    n, url, commit, dirty, local, base = l.split("|")
    src[n] = (url, commit, dirty, local, base)
# package name (normalized) -> (source, subdirectory)
pkg = {"lclstreamer": ("LCLSTREAMER", ""),
       "lclstreamer-models": ("LCLSTREAMER", "libs/lclstreamer-models"),
       "psik-api": ("PSIK_API", ""), "lclstream": ("LCLSTREAM", ""),
       "lclstream-api": ("LCLSTREAM_API", "")}
for line in sys.stdin:
    m = re.match(r"([A-Za-z0-9_.-]+) @ file://(.*)", line)
    if not m:
        print(line, end=""); continue
    name = m.group(1)
    s, sub = pkg.get(re.sub(r"[-_.]+", "-", name).lower(), (None, ""))
    if s is None or s not in src:
        print("# unrecognized local package:", line, end=""); continue
    url, commit, dirty, local, base = src[s]
    tag = commit + (" dirty " + dirty if dirty else "")
    if local or dirty:
        print("# %s: built from local checkout %s at %s" % (name, base, tag))
    else:
        print("%s @ git+%s@%s%s" % (name, url, commit, "#subdirectory=" + sub if sub else ""))
' "$map"
}
