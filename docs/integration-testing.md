# Integration testing plan

Goal: one set of scripts in `developerdocs/integration/` that builds the
LCLStream stack from selectable sources, brings it up, and runs three kinds of
test against it: **smoke** (does it work), **auth** (does the oauth2/mTLS chain
work) and **timing** (how fast, using the wrappers in `benchmarks/scripts`).
Every run records exactly which source commits it tested.

## Status (2026-12-17)

| increment | state |
|---|---|
| 1. fastcache image from `sources.env` | **done** |
| 2. producer image on top of it | **done**: `test_rng-1` reproduced on the bench profile (`ok`, `drops=0`, 0.27 GB/s vs 0.38 on the old image; one 128 MB run, not a comparison) |
| 3. `setup.sh`, shared `stack/up.sh`/`down.sh`, `auth.sh` | **done**: `auth.sh` passes all seven checks (with fastcache `dev`); the `oauth2/` api/producer/serve/psik/test_e2e files are gone |
| 4. front-ends and results | `smoke.sh` and `auth.sh` **done**, results directory with scrubbed logs; `timing.sh` not started |
| 5. `--remote` with `--auto` | `collected.py` passes `--auto`; `collected.py --remote benchlocal` ran unattended (`ok`, `drops=0`). Still to do inside `timing.sh` |
| 6. docs | AGENTS.md, `oauth2/README.md`, `integration/README.md` (script table) **done** |

Findings from running it:

- **A stream ends only when fastcache's idle timer fires.** With the default
  `timeout: -1`, all events arrive and `lclstream pull` then waits forever. The
  profiles set `"timeout": 5000`; with that, upstream `main` (0a12a84) passes
  smoke and auth, and `dev`'s disconnect/drain work is not needed. (An earlier
  version of this document, and the first commit message, blamed missing
  drain-on-disconnect; that was wrong.) `it_pull` bounds the pull
  (`PULL_TIMEOUT`, 60 s).
- **psik callbacks from the remote job got `404 Job not found`; fixed on a branch.**
  Not auth: mTLS works and the 404 comes before the HMAC check. With the `psik`
  backend (API -> psik_api in the producer container) each job is two jobs: the
  API's local record (stamp `.576`) and the remote job psik_api creates (stamp
  `.782`). psik sends callbacks with the *remote* stamp (`psik/job.py`); the API's
  `XferDatabase.lookup_job` indexes by the *local* stamp, and the only link, the
  remote id, is the `info` of the local job's `queued` transition. `lookup_job`
  now falls back to a linear search of the transition logs for that (branch
  `fix/callback-remote-jobid` of lclstream_api, with a test). Producer on SLURM and
  forwarder on `local` (s3df) do not hit this: those jobs share one stamp.
  `smoke.sh` checks it: the transfer must finalize in the API (`GET
  /v1/transfers/ID` -> `404 Transfer is not active`) with no callback rejected.
  Fails on upstream API main, passes on the branch. The psana/SLURM-node failure
  (callbacks from a compute node) is a separate problem.
  Residual race: a remote job's very first callbacks (`new`, sometimes `queued`) can
  arrive before the local job reports the remote id; those are still 404 in
  principle (not observed in the last runs: all 200).
- **With callbacks working, new behaviors appear** (not tested yet):
  1. When the producer reaches a final state, `Transfer.transition` cancels the
     forwarder ("the forwarder *should* shut down on its own"). A slow consumer
     could lose the data still queued in the cache. Needs a test with a consumer
     slower than the producer.
  2. fastcache's idle timer (`timeout: 5000`) counts from the last *received*
     message. If the consumer starts late, the cache fills, lclstreamer blocks, the
     receiver sees no messages, and the cache exits after 5 s with the rest of the
     events lost. (I saw this by accident, delaying a pull by 25 s.) The timeout
     must exceed the longest expected consumer start-up delay.
- **`collected.py` names its output directory after the host** (`benchmarks/<hostname>/...`)
  when run locally. `timing.sh` must direct its output into `results/`, or the
  scrub must cover it.
- `oauth2/lclstream_api.yaml` had `"type": 4` for fastcache; current fastcache wants
  `"type": "LockFreePush"`. The profiles use the string.
- `REMOTE_BIN` is the path of the `remote` client, as in `benchmarks/scripts`.

**The API commit** is recorded like the other sources: `build.sh` builds the API
image from `LCLSTREAM_API_SRC` and labels it with the commit (and dirty hash), and
`sources.json` lists it.

Decisions made while implementing:

- **No `--locked`.** Python dependencies are resolved fresh at build time, and
  what was installed is recorded. The record is a lock file by design: `build.sh`
  writes `locks/producer.requirements.txt` (`pip freeze`, with packages built
  from our sources rewritten to `name @ git+URL@commit[#subdirectory=...]`; a
  local checkout becomes a comment naming its commit and dirty hash) and
  `locks/fastcache.packages` (apt `name=version`). A deployment can
  `pip install -r` the first. The record is only as good as its inputs, so a
  dirty or local source is marked, not hidden.
- **Fresh resolution vs. the cache.** Dependencies are resolved when the source
  layer is built, so a new PyPI release is not picked up until the source changes.
  `build.sh --refresh` bumps an `ARG` placed before the install to force it.
- **`sources.env` defaults to `lclstream/lclstreamer@main`.** That has no
  `--timing`, so the timing suite fails against the default sources until
  timing is upstreamed. (Smoke and auth pass on `main`.) That failure is expected and temporary; `dev-sources.env`
  is how timing runs meanwhile.
- **lclstreamer on `main` needs `libs/lclstreamer-models`** installed from the
  repo first (it is not on PyPI); the producer Containerfile does this when the
  directory exists.
- **The fastcache binary is built on debian trixie and run on ubuntu:26.04.**
  The runtime has `libzmq5` installed; glibc and libstdc++ there are newer, so
  this works (checked: no unresolved libraries). This closes that open item.

## Problems this fixes

- Sources are pinned in scattered places: fastcache from `frobnitzem/fastcache`
  `dev` (the `lclstream/fastcache` `main` clone is commented out), lclstreamer
  by a commit that has no `--timing`, psik_api at `v3.0.0`. `Containerfile.pr51`
  uses a build context for lclstreamer and copies fastcache from a local image.
- `benchmarks/local-stack/up.sh` bind-mounts `bin/lclstream-fastcache` over the
  image's stale binary.
- `oauth2/` and `benchmarks/local-stack/` are two near-identical stacks.
- Nothing creates the venv and certified identity except inline code in
  `test_e2e.sh`.
- AGENTS.md says "always `--no-cache`". That is a symptom of the cache problem
  explained below, not a fix.

## Layout

```
integration/
  sources.env        default sources (lclstream/* main)         - example
  dev-sources.env    frobnitzem fastcache dev, local checkouts  - example
  build.sh           resolve sources, build images, print provenance
  setup.sh           venv + certified identity (idempotent)
  stack/up.sh        start containers for a profile (auth | bench)
  stack/down.sh
  smoke.sh           front-end: SOURCES=sources.env      by default
  auth.sh            front-end: oauth2/Dex checks
  timing.sh          front-end: SOURCES=dev-sources.env  by default
  lib/               common.sh (pass/fail/skip, trap cleanup, wait_for_port),
                     sources.sh (resolve + provenance), results.sh
  containers/        Containerfile.fastcache, .producer, .api (moved/adapted)
```

`oauth2/` and `benchmarks/` keep their own content (Dex config, yaml, analysis)
and become thin callers of `integration/`. `smoke.sh`, `auth.sh` and `timing.sh`
only sequence checks and report; building, stack lifecycle and result writing
live in `lib/` and `stack/` so the three share one backend.

## sources.env

Plain shell variables, so the file can be `source`d and overridden from the
environment. Each value is `URL@ref`, or a local directory.

```bash
# sources.env  (default: upstream main of everything)
FASTCACHE_SRC=https://github.com/lclstream/fastcache@main
LCLSTREAMER_SRC=https://github.com/lclstream/lclstreamer@main
LCLSTREAM_SRC=https://github.com/lclstream/lclstream@main
PSIK_API_SRC=https://github.com/frobnitzem/psik_api@v3.0.0
# LCLSTREAM_API_SRC: deferred, see "Later" below
```

```bash
# dev-sources.env  (what the timing tests need: expected_producers, --timing)
FASTCACHE_SRC=https://github.com/frobnitzem/fastcache@dev
LCLSTREAMER_SRC=../../lclstreamer          # local checkout; dirty trees are allowed
LCLSTREAM_SRC=https://github.com/lclstream/lclstream@main
PSIK_API_SRC=https://github.com/frobnitzem/psik_api@v3.0.0
```

Selection: `SOURCES=dev-sources.env ./smoke.sh`, or override one variable:
`FASTCACHE_SRC=../../fastcache ./smoke.sh`. The front-end scripts default to
`sources.env` (smoke, auth) and `dev-sources.env` (timing); both files stay at
`integration/` as worked examples of testing against different builds.

## build.sh and the build cache

### How podman's layer cache works (and why `--no-cache` crept in)

Each Containerfile instruction is cached under a key made of the previous layer
plus the instruction. For `COPY`/`ADD` the key includes a hash of the files
copied. For `RUN` the key is only the **text of the command**.

So `RUN git clone --branch dev ...` is cached forever: when `dev` moves, the
text is unchanged, the old layer is reused, and the image silently contains old
code. The same applies to `pip install git+https://...@main`. This is the
failure AGENTS.md describes. `--no-cache` works but throws away every layer,
including the slow ones.

### The rule we will follow

1. **Source code enters the image only through `COPY` from a named build
   context**, never through `git clone` or `pip install git+...` inside a `RUN`.
   Then the cache key is the content hash of the source: a moved branch or an
   edited file invalidates exactly that layer and everything after it, and
   nothing else.
2. `build.sh` does the fetching outside the build. A `URL@ref` is cloned or
   fetched into `~/.cache/lclstream-integration/<name>` and checked out at the
   ref; a directory is used as is. The result is passed with
   `--build-context fastcache=<dir>` (the mechanism `Containerfile.pr51` already
   uses for lclstreamer).
3. **Order layers from least to most volatile.** OS packages, then toolchain,
   then dependency installs that depend only on lock/manifest files, then
   `COPY` of the source, then compile. Editing fastcache source then rebuilds
   only the compile step.
4. **`--mount=type=cache` is for speed, not correctness.** It persists a
   directory (pip/uv download cache, ccache) across builds. It is not part of
   any layer's key and can be deleted without changing build output. Use it for
   downloads and compiler caches only.
5. Pass the resolved commit as `ARG`/`LABEL` (see below) so provenance is in the
   image. A `ARG` change busts the cache from where it is first used, so declare
   it late, after the expensive steps.
6. `--no-cache` becomes unnecessary. Keep a `--rebuild` flag in `build.sh` that
   passes it, for debugging only. AGENTS.md should be updated accordingly once
   this lands.

### Provenance

For every source `build.sh` records: name, `URL`, ref, resolved commit hash, and
for a directory whether the tree is dirty (`git status --porcelain` non-empty,
plus a hash of the diff). The commit/dirty flag are written as image labels
(`org.lclstream.fastcache.commit=...`) and as `sources.json` in the results
directory. A dirty tree is allowed (that is the point of the directory form) but
is marked `dirty` in every report.

### Simplified fastcache build

fastcache needs only `boost-lockfree` (a header, `spsc_queue`), `cppzmq` and
`nlohmann-json`, and the repo has a plain `Makefile`. So the `vcpkg` bootstrap
(the slowest stage, and the reason for the memory-capped build instructions in
`benchmarks/README.md`) goes away:

```Dockerfile
FROM docker.io/debian:trixie-slim AS fastcache-build
RUN apt-get update && apt-get install -y --no-install-recommends \
      g++ make libzmq3-dev cppzmq-dev libboost-dev nlohmann-json3-dev \
    && rm -rf /var/lib/apt/lists/*
COPY --from=fastcache . /src         # named build context
WORKDIR /src
RUN make PREFIX=/usr CXXFLAGS_EXTRA=...   # see caveats
```

Caveats to settle in increment 1:

- The Makefile's default `PREFIX` is an s3df conda path. We override
  `PREFIX=/usr`; better still make `PREFIX` overridable with `?=` upstream.
- It compiles with `-march=native`. An image built on one machine and shipped to
  HPC (see README, "Shipping Images to HPC") may hit illegal instructions on a
  different CPU. For images we ship, override to `-march=x86-64-v2` (or similar);
  for local-only images native is fine. Needs a variable in the Makefile.
- The versions pinned in `vcpkg.json` (zeromq 4.3.5, cppzmq 4.11.0,
  boost 1.91) will be replaced by whatever trixie ships. Check that the unit
  tests (`make test`) pass in the image build, so a version skew shows up here.
- `libzmq` needs IPv6 support compiled in (the `feature/ipv6` branch enables
  `ZMQ_IPV6`); trixie's package has it.

fastcache becomes its own image, `lclstream-fastcache`, built from the context
above. `lclstream-simple` (producer) then copies the binary from it with
`COPY --from=lclstream-fastcache`, so `local-stack/bin/` and its bind mount are
removed. This also keeps the benchmark container recipe
(`benchmarks/container/Containerfile.pr51`) from needing its own fork: the
lclstreamer source is just another build context.

Image tags carry the source set: `lclstream-simple:<sources-hash>` plus a moving
`:latest`, where `<sources-hash>` is a short hash of the resolved commits and
dirty hashes. Stack scripts use the tag `build.sh` printed, never `:latest`, so a
run cannot accidentally use an image from a different source set.

## stack/up.sh and down.sh

One implementation of what `oauth2/*.sh` and `local-stack/up.sh` do today,
parameterized by profile:

| profile | containers | used by |
|---|---|---|
| `bench` | producer (psik_api + lclstreamer + fastcache), lclstream-api (mTLS), remote_server | smoke, timing |
| `auth` | `bench` + Dex + oauth2-proxy | auth |

- Containers get fixed names (`it-producer`, `it-api`, ...). `up.sh` begins by
  removing containers of those names (replacing the stale-container recipe in
  AGENTS.md) and fails loudly if a port is still held by something else.
- It calls `setup.sh` first: creates the venv, installs certified, psik and
  lclstream from `LCLSTREAM_SRC`, and runs `certified init`. Idempotent.
- `lclstream_api.yaml` and `serve.py` are mounted per profile, as now; the
  note that the API caches its config (restart to apply) stays.
- Port waits use one `wait_for_port` and then a real health check (an HTTPS
  request to psik_api and to the API), because an open port only proves that
  *something* is listening.
- `down.sh` and the front-ends' `trap` call the same function.

## Front-end scripts

All three source `lib/common.sh`, resolve sources, call `build.sh` (a no-op when
nothing changed, thanks to the cache rules above), call `stack/up.sh <profile>`,
run checks, write results, and tear down on exit.

- **smoke.sh**: the cross-repo integration test. psik_api accepts a job, the job
  starts lclstreamer and fastcache, the API creates a transfer, `lclstream pull`
  (or `pull.py`) receives a non-empty stream with the expected event count and
  `drops=0`. Small config only (`t3_small.yaml`, `frozen_small.yaml`). Runs in
  CI-sized time.
- **auth.sh**: the seven checks of `oauth2/test_e2e.sh` moved over unchanged
  (`oauth2/test_e2e.sh` becomes a one-line wrapper). Test 7 stays as a
  documented known-failure until the API reads the proxy identity.
- **timing.sh**: runs the `benchmarks/scripts` wrappers (`collected.py`,
  `with_lcls.py`, `pull.py`, ...) on the `bench` profile, in the structure
  `benchmarks/` already defines, i.e. test names like `test_rng-1` and
  `test_rng-4x4`. The suite adds *functional* assertions around them (exit
  code, `drops=0`, byte totals equal at every stage, timing output present) and
  reports throughput without asserting a threshold. It does not duplicate
  benchmark logic: `benchmarks/` owns what a timing test is, `integration/` owns
  how it is run against a built stack. The benchmarking campaign is run by a
  separate session; the only coordination point is that `timing.sh` calls
  scripts in `benchmarks/scripts` and does not edit them. Changes needed there
  are listed under "Open items".

### `--remote` path

remote-cmd now has `--auto` (`remote shell <remote> [--auto] <command>`), which
skips the approval dialog, and the README says each command *and each `--setenv`
setup command* is otherwise approved. **`collected.py` will always pass
`--auto`**: the commands it sends come from a fixed template, not open-ended
generation, so approving each one adds nothing. `timing.sh` includes a
`collected.py --remote benchlocal` run, with `up.sh` starting `remote_server`
on `/run/user/<uid>/benchlocal.sock` and issuing `--setenv default
". $VENV/bin/activate" --auto`. `--auto` is acceptable here only because the
server is a private unix socket (remote-cmd now creates it mode 0600) on the
test host; the scripts must never pass `--auto` to a TCP/HTTP remote. Open item:
the `--auto` change itself is in `benchmarks/scripts/collected.py`, which the
benchmarking session also edits, so coordinate before changing it. `REMOTE_BIN` should be an env var with a
clear error, not a path relative to `exosuit/`.

## Results

`integration/results/<suite>-<UTC timestamp>/`, for example
`smoke-20261217T181500Z/`, matching the `T0-s8192-20261210T180103Z` style
already used in `benchmarks/local/`. Contents:

```
sources.json     name, url, ref, commit, dirty flag, image tag, per source
checks.tsv       check name, pass|fail|skip, seconds
summary.txt      one screen; same text the script prints
timing/          (timing only) tables from collected.py/analyze.py; figures optional
logs/            container logs, trimmed
```

Rules, because these may be committed:

- **No hostnames, usernames or site paths.** `lib/results.sh` writes only
  roles and aliases (`producer`, `consumer`, `remote: benchlocal`), and
  `sources.json` stores URLs and commits, not local absolute paths (a local
  directory is recorded as its basename plus commit/dirty flag).
- Before writing, a scrub filter replaces `$(hostname)`, `$USER`, `$HOME` and the
  repo root in anything copied from logs. It is a safety net, not a substitute
  for the first rule.
- `results/` is git-ignored by default. Committing a run is an explicit
  `git add -f`, after `lib/results.sh --check` greps the directory for the host
  and user names and refuses if it finds any.

## Increments

Each is independently useful and leaves the repo working.

1. **fastcache image from `sources.env`.** `lib/sources.sh`, `build.sh`,
   `Containerfile.fastcache` (make-based), provenance labels. Verify: default
   `main` builds; `FASTCACHE_SRC=https://github.com/frobnitzem/fastcache@dev`
   builds; a directory builds; moving the ref (a new commit in the directory)
   rebuilds only the compile layer; `make test` runs in the build.
2. **Producer image on top of it.** Rebuild `lclstream-simple` from the
   fastcache image plus a lclstreamer context; remove `local-stack/bin/` and its
   mount. Verify the existing `test_rng-1` result (0.38 GB/s class, `drops=0`)
   is reproduced, and that the lclstreamer in the image has `--timing`.
3. **`setup.sh` and shared `stack/up.sh`/`down.sh`.** Move `oauth2/test_e2e.sh`
   onto it with no change in behaviour (all of its checks still pass).
4. **Front-ends and results.** `lib/common.sh`, `lib/results.sh`, `smoke.sh`,
   then `auth.sh` (the moved checks), then `timing.sh` with the local runs from
   `local-stack/README.md`. `sources.env` and `dev-sources.env` land here.
5. **`--remote` with `--auto`** in `timing.sh`; the checks marked "not checked
   here" in `local-stack/README.md` (`with_cache.py`, `fetch.py`, more than one
   producer rank, producer timing).
6. **Docs.** Update AGENTS.md (no more blanket `--no-cache`, new stale-container
   handling), and have `benchmarks/local-stack/README.md` point at
   `integration/`.

### Later

- **Matrix mode**: run a suite over several env files and print a comparison.
- **`lclstream_api` as a selectable source: done** (increment 5 moved up; see
  `Containerfile.api`). Built like the producer: source from a build context, no
  `--locked`, `pip freeze` written to `locks/api.requirements.txt`. Its `uv.lock` is not used, so the image
  contains whatever the dependencies resolve to *today*; the record says what
  that was. (`uv sync --locked` would fail whenever `pyproject.toml` and
  `uv.lock` disagree, which is exactly the case when a dependency such as
  `lclstream` or `certified` is overridden.)
- A CI wrapper running `smoke.sh` on push.

## Open items for the maintainer

- fastcache `Makefile`: make `PREFIX` and `-march` overridable upstream, rather
  than patching in the Containerfile.
- `collected.py` needs `--auto` added to its `remote shell` calls (see above).
- Drop the `dev-sources.env` overrides, and the expected timing failures against
  `sources.env`, as fastcache `expected_producers` and lclstreamer `--timing` merge.
