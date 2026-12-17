# Agent Notes — LCLStream development

Operational notes for automated agents and developers running the containerized test stack.

## Repos and images

| Source | Variable in `integration/sources.env` | Image |
| :--- | :--- | :--- |
| [github:lclstream/fastcache](https://github.com/lclstream/fastcache) | `FASTCACHE_SRC` | `lclstream-fastcache` (built by `integration/build.sh`) |
| [github:lclstream/lclstreamer](https://github.com/lclstream/lclstreamer) + `frobnitzem/psik_api` | `LCLSTREAMER_SRC`, `PSIK_API_SRC` | `lclstream-producer` (built by `integration/build.sh`) |
| [github:lclstream/lclstream](https://github.com/lclstream/lclstream) | `LCLSTREAM_SRC` | none: installed into the test venv by `integration/setup.sh` |
| [github:lclstream/lclstream_api](https://github.com/lclstream/lclstream_api) (`container/Containerfile`) | not selectable yet | `lclstream-api`, **built by hand** (below) |
| `docker.io/dexidp/dex` | pulled, not built | `v2.41.1` (pin this; `latest` has breaking config changes) |
| `quay.io/oauth2-proxy/oauth2-proxy` | pulled, not built | `latest` (v7.x; check `--help` if flags change) |

`example/Containerfile.simple` is the older single-file producer build used by
`example/README.md`. The tests use `integration/containers/` instead.

## Running the tests

Everything is in `integration/`; see `integration/README.md` for the script
sequence and what each step reads and writes.

```bash
cd src/developerdocs/integration
./smoke.sh      # one transfer, end to end
./auth.sh       # oauth2-proxy + Dex + JWT checks
```

Each test script builds the images, starts the stack, runs its checks, stops the
stack and writes `results/<test>-<UTC timestamp>/`. The sources come from
`sources.env` (upstream `main`); pick others with `SOURCES=dev-sources.env` or
`FASTCACHE_SRC=<url@ref or directory> ./smoke.sh`.

Until the fastcache drain PR is merged, upstream `main` delivers the data but never
ends the stream, so `smoke.sh` and `auth.sh` fail with "stream ... did not end"
unless run with `dev-sources.env` or `FASTCACHE_SRC=https://github.com/frobnitzem/fastcache@dev`.

## Building containers

### The producer and fastcache images

```bash
cd src/developerdocs/integration
./build.sh                    # sources.env
./build.sh -s dev-sources.env
```

Do not pass `--no-cache`. Source code enters an image only through a named build
context (a clean copy of the source made by `build.sh`), so podman's cache key is
the content of the source: a moved branch or an edited file rebuilds exactly the
layers that depend on it. (A `RUN git clone` or `pip install git+...` line is
cached by its text and would silently keep old code; do not add one.)
`build.sh --refresh` re-resolves Python dependencies from PyPI, which are
otherwise resolved only when the source layer is rebuilt. Python dependencies are
not locked; what was installed is recorded in `results/*/locks/`.

### lclstream-api (by hand, for now)

```bash
cd src/lclstream_api
podman build --no-cache -f container/Containerfile -t lclstream-api:latest .
```

This one still needs `--no-cache` after source changes: its builder stage
(`uv sync --locked --no-editable`) is cached by layer hash, and if only Python
source files changed (not `pyproject.toml` or `uv.lock`) podman may reuse the
builder layer without the new code. If a git-sourced dependency (`certified`,
`psik`, ...) was updated upstream, regenerate the lock first with `uv lock`.
`stack/up.sh` records the id of the image it used in `api-image.txt`.

## Stale containers

`stack/up.sh` removes containers named `it-*` before starting and refuses to
start if another program holds a port it needs (4433, 8000; for the auth profile
also 5556 and 4180), printing the running containers. A previous run killed before
its cleanup (Ctrl-C, OOM, reboot) is removed by running `stack/down.sh`; it
touches only the `it-*` containers and the `remote_server` it recorded.
Never remove other containers to free a port.

### API configuration and `serve.py`

`stack/up.sh` does **not** use the API image's default `CMD`. It mounts
`integration/profiles/serve.py` and `integration/profiles/<profile>/lclstream_api.yaml`
into the container and runs `serve.py`, so changes to either apply on the next
`up.sh` without a rebuild. Changes to any other Python source in `lclstream_api`
need an image rebuild.

### Cookie secret length

`proxy.sh` generates the oauth2-proxy cookie secret with `openssl rand -hex 16`,
which produces 32 hex characters = 32 raw bytes. oauth2-proxy requires exactly 16, 24, or 32
raw bytes. `openssl rand -base64 32` gives 44 ASCII characters and will be rejected
with a "must be 16, 24, or 32 bytes" error.

### Dex uses in-memory storage

`dex/config.yaml` uses `storage: {type: memory}`. Dex runs as uid 1001 so would require a uid-mapped host bind-mounted directory.
In-memory storage is fine for the test stack; state is lost on
container restart (no issue since Dex is stateless from the test's perspective).

### Dex image version

Pin `docker.io/dexidp/dex:v2.41.1`. The `latest` tag has changed the format of its login form
action URL and the PKCE state parameter format. `get_token.py` is written against v2.41.1
behavior (HTML-encoded `&amp;` in form actions, `?back=&state=STATE` query format).

### oauth2-proxy and X-Auth-Request-User

With `--skip-jwt-bearer-tokens=true`, oauth2-proxy validates Bearer JWTs inline but does **not**
inject `X-Auth-Request-User` / `X-Auth-Request-Email` headers — those only appear in the
session-cookie code path. The `Authorization: Bearer <jwt>` header is forwarded as-is
(via `--pass-authorization-header=true`). `auth_proxy.py` decodes the email claim from the
JWT payload directly; no re-verification is needed since the proxy already checked the signature.

### certified addr: fallback

`certified.fast.get_clientname(request)` returns `"addr:X.X.X.X"` when no mTLS client cert
is presented. This is truthy and will be accepted as a user identity unless explicitly filtered.
`auth_proxy.py` rejects identities starting with `"addr:"` so that unauthenticated direct
requests to `:8000` correctly return 401.

### load_config() is cached

`lclstream_api.config.load_config` is decorated with `@functools.cache`. Config is read once
per process lifetime. If you change `lclstream_api.yaml` without restarting the container,
the running API will not pick up the change.

### Dependency pinning

`lclstream_api` uses `uv.lock` with `--locked` sync. The producer and fastcache
images in `integration/` do not: they resolve dependencies at build time and
record the result (`locks/producer.requirements.txt`, with our own packages as
`name @ git+URL@commit`, and `locks/fastcache.packages`). To reproduce or deploy a
tested build, install from that file.
