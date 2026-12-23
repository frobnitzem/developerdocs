# Integration tests

Build the LCLStream stack (fastcache, lclstreamer, psik_api, lclstream_api) from
selectable sources, start it in containers, and run tests against it. The plan
and rationale are in [`../docs/integration-testing.md`](../docs/integration-testing.md).

```bash
./smoke.sh                          # one transfer, end to end (sources.env)
./auth.sh                           # oauth2-proxy + Dex + JWT checks
./timing.sh                         # one measured frozen stream, 16 ranks, 4 receivers
FASTCACHE_SRC=https://github.com/frobnitzem/fastcache@dev ./smoke.sh
SOURCES=dev-sources.env ./smoke.sh  # a whole set of unmerged sources
```

Each test script does the whole sequence below itself (build, stack up, checks,
stack down, scrub), so you normally run only the test script. The other scripts
can be run alone to debug a step.

## Script sequence

`IT_CACHE` is `~/.cache/lclstream-integration`. `IT_OUT` is the run's results
directory, `results/<test>-<UTC timestamp>/`; outside a test run it is
`$IT_CACHE/last`.

| # | Script | Depends on | Writes |
|---|---|---|---|
| 1 | `setup.sh [-s FILE]` | `python3`; PyPI; `LCLSTREAM_SRC` from the sources file | `$IT_CACHE/venv/` (client tools `certified`, `psik`, `lclstream`) and the test identity in `venv/etc/certified/`; `$IT_CACHE/git/lclstream`, `ctx/lclstream`; `$IT_OUT/locks/venv.requirements.txt` |
| 2 | `build.sh [-s FILE] [IMAGE...]` | a sources file (`sources.env`); `git`, `podman`, network; `lib/sources.sh`; `containers/Containerfile.*` | `$IT_CACHE/git/<src>` (clones), `ctx/<src>` (clean copies used as build contexts); images `localhost/lclstream-fastcache`, `-producer` and `-api`, tagged `:<source hash>` and `:latest`; `$IT_OUT/images.env`, `sources.json`, `locks/fastcache.packages`, `locks/producer.requirements.txt`, `locks/api.requirements.txt` |
| 3 | `stack/up.sh PROFILE` | step 1 (venv and identity; run on demand); step 2 (`$IT_OUT/images.env`); free ports 4433 and 8000. `bench`: remote-cmd (`REMOTE_BIN` = path of its `remote` client). `auth`: Dex and oauth2-proxy images, `../oauth2/.env`, `dex.sh`, `proxy.sh`, free ports 5556 and 4180 | containers `it-producer`, `it-api` (`it-dex`, `it-proxy` for `auth`); `bench`: `remote_server` on `/run/user/<uid>/benchlocal.sock`, `$IT_OUT/remote_server.log`, `$IT_CACHE/remote_server.pid` |
| 4 | `smoke.sh` | steps 1-3 (runs them with profile `smoke`); `profiles/lclstreamer-internal.yaml` | `results/smoke-<ts>/`: `checks.tsv`, `build.log`, `it-*.log`, `pull.err`, and the files from steps 1-3 |
| 4 | `auth.sh` | steps 1-3 (profile `auth`); `../oauth2/get_token.py`, `profiles/lclstreamer-internal.yaml` | `results/auth-<ts>/`: same files |
| 4 | `timing.sh` | steps 1-3 (profile `bench`, default `dev-sources.env`: lclstreamer needs `--timing` and `linger`); `REMOTE_BIN` or `remote` on PATH; `../benchmarks/scripts/`; the frozen run of `../benchmarks/examples/rng-vs-frozen.sh` | `results/timing-<ts>/`: `checks.tsv`, the files from steps 1-3, and `benchlocal/<label>-<time>Z/` (`raw/`, `tables/summary.csv`, `figures/cumulative.png`, `output.log`). Passes only if every message arrived |
| 5 | `stack/down.sh` | nothing (only touches containers named `it-*` and the `remote_server` pid recorded by `up.sh`) | removes the containers, the socket and the pid file |

A test script ends by saving the container logs, running `stack/down.sh`, and
scrubbing the host name, user name and home directory from the results. The
checks are recorded in `checks.tsv` (name, `pass`/`fail`/`skip`, seconds).

## Sources

`sources.env` gives the sources a test runs against (default: upstream `main`).
Each value is `URL@ref` or a local directory; set a variable in the environment
to override one. `dev-sources.env` is an example for unmerged work (fastcache
`dev` with `expected_producers` and drain, lclstreamer `dev` with `--timing` and `linger`).

Source code reaches an image only through a named build context, so podman's
layer cache is correct without `--no-cache`. `build.sh --help` has the options.

## Ending the stream

fastcache ends a stream by idle timer: the API profiles set `"timeout": 5000` in
the fastcache config, and the cache exits (after draining its queue) once no
message has arrived for 5 s *after data first flowed*. With the default
`timeout: -1` it never exits, and `lclstream pull` would wait forever after the
last event. The tests bound the pull (`PULL_TIMEOUT`, default 60 s) and fail with
"stream ... did not end" instead of hanging. No test relies on connect or
disconnect events.

## Known failure with `sources.env`

`smoke.sh` ends with a check that the API saw both jobs finish and rejected no
psik callback. It fails against upstream lclstream_api `main`: callbacks from the
remote psik job carry that job's id, which the API's lookup does not know (`404
Job not found`), so transfers never finish in the API. The fix is on the
`fix/callback-remote-jobid` branch of lclstream_api (a linear search of the
transition logs); `dev-sources.env` builds the local checkout. Until it merges:
`LCLSTREAM_API_SRC=<checkout> ./smoke.sh`.

## Layout

```
sources.env, dev-sources.env   source sets
setup.sh build.sh              steps 1-2
stack/up.sh stack/down.sh      steps 3, 5
smoke.sh auth.sh timing.sh     step 4
lib/                           common.sh (checks, results, pull), sources.sh (resolve, provenance)
containers/                    Containerfile.fastcache, Containerfile.producer, psik configs
profiles/<profile>/            lclstream_api.yaml per profile; profiles/serve.py
profiles/lclstreamer-internal.yaml   the transfer request the tests send
results/                       git-ignored
```
