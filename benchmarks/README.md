# LCLStream pipeline benchmarks

Goal: show, for each test, which stage of the pipeline is the bottleneck and
how that changes over time. The primary evidence is the **cumulative bytes
and messages entering and leaving each buffer**, against one common clock.
Per-message jitter is not measured.

```
startup -> producer -> network -> forwarder (fastcache) -> network -> consumer
```

Each boundary has a cumulative "bytes out of the left stage" curve and a
cumulative "bytes into the right stage" curve. The gap between them is the
data held in a buffer or in flight. The stage whose output curve is flat
while its input curve is rising is the one blocking the pipeline. The stage
whose input is starved is the one downstream of the bottleneck.

All streams in the paper are replayed data, so the producer's send times are
the only producer-side timing that matters. fastcache's own record covers
them. Producer instrumentation is a convenience and a cross-check.

Status: in progress. Exist and tested on the laptop: `scripts/collector.py`, `python -m lclstream.clockskew`, `scripts/sink.py`, `scripts/gather_fastcache.py`, and `--timing` in lclstream (`lclstream pull|push|get`) and lclstreamer (branch `feat/timing`). `scripts/analyze.py` (figure 1 and the summary table, T0 only so far) and the T0 driver. Not yet: the dials_streaming hook, `gather_timeline.py`, the T1-T6 drivers, figures 3-5.

## Layout

```
benchmarks/
  README.md            this file
  templates/           the s3df-path originals (test_cache.sh, ...); exists
  scripts/
    run.sh             front end: run.sh <local|slac> [--remote lux|perlmutter] T3
    run_local.sh       laptop driver: podman kube + local processes
    run_s3df.sh        s3df driver: psik/sbatch on s3df, collector on sdfdtn002
    (clock offsets: `python -m lclstream.clockskew`, in the lclstream package)
    collector.py       runs on sdfdtn002 (or the laptop): receives timing lines
    gather_fastcache.py   fastcache ipc metrics -> raw jsonl
    gather_producer.py    lclstreamer timing lines -> raw jsonl
    gather_consumer.py    lclstream pull / dials_streaming outputs -> raw jsonl
    gather_timeline.py    lclstream_api transfers + psik status.csv -> raw jsonl
    analyze.py         joins raw files, applies clock offsets, writes figures + CSV
  remotes.yaml         vendored remote-cmd systems (lux, perlmutter)
  local/T?/            results of laptop runs, one directory per test
  s3df/T?/             results of s3df runs
```

## One-line data model

Every raw record is a JSON line:

```
{"ts": 1796844703.948, "host": "lux", "src": "consumer", "ev": "rx",
 "bytes": 1048576, "n": 1}
```

- `ts`: seconds since the Unix epoch on the **local** clock of `host`.
  `analyze.py` converts to the reference clock; collectors never adjust it.
- `src`: stage name: `producer`, `fastcache.in`, `fastcache.out`, `consumer`,
  `api`, `psik`.
- `ev`: `tx`, `rx`, `state`, `start`, `stop`. `bytes` and `n` are present for
  data events and are the increments since the last record (or totals,
  flagged by `"total": true`).
- A run directory holds `meta.json` (below), `clock_<host>.json` and
  `raw/<src>.<host>.jsonl`.

## Clock offsets (no root)

Everything is placed on sdfdtn002's clock, the reference, because every
party can reach it.

Clock measurement has two sides:

- `serve`: runs inside `collector.py`; replies to each request with its
  own `time.time()`.
- `python -m lclstream.clockskew HOST:PORT --name N --n 200`: for each sample takes `t0`, sends a request,
  receives the server time `s`, takes `t1`. `offset = s - (t0 + t1)/2` and
  the error bound is `(t1 - t0)/2`. Keep the sample with the **smallest
  RTT**. Write `{"host", "offset", "bound", "rtt_min", "n"}` to
  `clock_<host>.json`.

Rules:

- Run it **before and after** every test. The two offsets bracket the drift;
  `analyze.py` interpolates linearly and reports the larger bound.
- Over ssh tunnels the delay is asymmetric, so the bound is only valid when
  the tunnel is a plain TCP forward. Measure through the same tunnel the
  data will use, and record that in `meta.json`.
- Anything below the reported bound is not interpreted. Figures draw the
  bound as an error bar on stage boundaries.

## Collector (sdfdtn002)

`collector.py` listens on one port (it must be open from s3df, lux and
the laptop tunnel). It does two jobs:

1. Accepts connections that send JSON lines and appends them to
   `raw/<src>.<host>.jsonl` under the active run id. The first line of a
   connection is `{"run": ..., "src": ..., "host": ...}`.
2. Serves clock pings.

File-based collection stays the fallback: if the collector is unreachable
a component writes the same lines to a local file, and the runner copies
that file into the run directory afterwards. So no component depends on
the collector being up.

## Instrumentation by component

### lclstreamer (modify locally, small)

Add a timing hook in the data handler's send path
(`data_handlers/streaming/...`, the object that owns the zmq PUSH socket).
Gate it with a config key, `timing: {path: ..., collector: host:port}`,
default off. Emit one aggregated `tx` record per 100 ms: bytes and message
count sent in that window, plus `start` and `stop` records. Also record
the per-stage times the serialization-tax claim needs: serialize seconds
and send seconds per window.

For T2, vary only the `data_serializer` and compare the two runs.

### fastcache

Set `"metrics": true` and `"metrics_interval": N` in its config. Today it
publishes on `ipc:///tmp/fastcache-metrics-<role>-<cache_id>` where role is
`receiver` or `sender`. Each message carries `{type, timestamp (ms),
rc_count, msg_count, metrics_count}`, and the counters are **deltas since
the previous message** (they reset). `gather_fastcache.py` SUBs both
sockets on the cache host and forwards to the collector. The cumulative
curve is the running sum.

Verified locally (T0 smoke test, `localhost/lclstream-fastcache` image,
`metrics_interval: 1`): pushing 5 x 1 MiB and 2 x 8 KiB messages through the
cache gave 7 records with 5259264 bytes on both the receiver and the sender
side, exactly the bytes pushed. So `rc_count` is bytes (the return value of
`zmq_msg_recv`/`zmq_msg_send`) and `msg_count` is messages.

Things to know:

- A final partial interval is never published: nothing flushes at shutdown.
  The default `metrics_interval` is 10000 messages, so a short run would
  report nothing. Use 1 (or a small number) in tests, and compare the
  gathered total with the producer's total.
- Timestamps are milliseconds on the cache host's clock. `gather_fastcache.py`
  keeps them as `ts` and adds `rts`, the time the record reached the
  gatherer.
- Start the gatherer before the cache (ipc connects lazily). With the
  container, the metrics sockets live in the container's `/tmp`, so mount a
  host directory there (`-v $DIR:/tmp`) and pass `--ipc-dir $DIR`.
- Fill `lclstream_api`'s empty `CacheMetrics` (`time`, `producers`,
  `recvd`, `sent`, `buffered`) from the same stream later. For these
  benchmarks the collector path is independent of the API.

### Consumers

- `lclstream pull`: wrap it with a counter. `gather_consumer.py --pull`
  reads its log lines ("At 1350, 169.8 seconds: 1017 MB/sec") plus the final
  byte total. A finer record needs a hook in `lclstream` that writes the
  same `rx` records as lclstreamer's `tx`.
- dials_streaming: patch the Broker's source-PULL loop
  (`components/Broker.py`) to emit `rx` records, with the same
  100 ms windows and bytes, **behind a PHIL option** (default off, e.g.
  `timing.path` and `timing.collector`). Keep it on a feature branch
  until DavidM agrees to merge. `gather_consumer.py --dials` scrapes
  `debug_*.txt` for per-frame outcome times (`integrate_ok`,
  `indexing_failed`, `not_enough_spots`) and the `n_indexed` figures.

### API and job timeline

`gather_timeline.py` merges `lclstream_api`'s transfer transitions with
psik's `status.csv` files into `state` records: `new`, `queued`,
`active`, `completed`, `canceled`, and the API's request-received and
DELETE events. From these come queue wait, time to first byte and active
duration.

## What each test measures

| Test | Components in play | Curves and numbers | Claim |
|------|--------------------|--------------------|-------|
| T0 `test_cache` | fastcache with a synthetic pusher/puller | fastcache in/out curves for several message sizes; LAN vs WAN | transport baseline; confirms `rc_count` units |
| T1 `test_producer` | lclstreamer (random source, no HDF5) -> `lclstream pull` | producer tx, consumer rx | producer cost without formatting |
| T2 `test_producer` | same, serializer on | the same, plus serialize and send seconds, CPU and RSS | serialization tax |
| T3 `test_lcls_api` | API + psik + cache + lclstreamer + `lclstream get` | all curves plus the state timeline | orchestration overhead; bottleneck per stage |
| T4 s3df only | real mfx101592326 producer | same as T3 | real-data rates |
| T5 replay | saved messages through `lclstream push` | cache and consumer curves with no producer | producer-free ceiling (includes lclstream's own I/O) |
| T6 | T3 with dials_streaming as the consumer | consumer rx curve and frame outcomes | end to end; "frames in, indexed, `n_indexed` range" |
| T7 s3df only | API + 64-rank lclstreamer with a pre-generated array (`always_random: false`) -> cache -> N parallel `lclstream get --ndial N` | same as T4, versus N | transport ceiling with no generator or serializer cost |

Run each test at least five times. Every run records its own offsets, so
repeats are independent. Vary one thing at a time: message size,
serializer, consumer site.

The step-by-step flow of the `slac` runs (T0 WAN, T1/T2, T4) as implemented is in
[RUNNING.md](RUNNING.md).

## Plan for one experiment (example: `laptop`, T3)

`scripts/run.sh local T3` does the following. `--remote lux` or
`--remote perlmutter` moves the consumer to that system via the
remote-cmd runner and `remotes.yaml`.

1. **Setup**
   - Pick a run id, `local-T3-<UTC timestamp>-<n>`, and make
     `local/T3/<run id>/`.
   - Write `meta.json`: git SHAs of lclstreamer, lclstream, lclstream_api,
     fastcache and dials_streaming, the container digests, the config
     files used (copied in), the hosts, the tunnel description, and the
     `lscpu` and `uname` lines of each host.
2. **Start the collector** on the reference host (laptop for `local`,
   sdfdtn002 for `slac`). Confirm each party can reach it.
3. **Clock offsets, before.** Run `python -m lclstream.clockskew HOST:PORT` from every host
   that will emit records (laptop, lux, ...) against the collector.
4. **Bring up the services** (`local`): `developerdocs/k8s/bootstrap.sh`
   (podman kube pod: oauth2, API), then start the cache through the API.
   For T3 the API starts the cache and producer; for T0 to T2 the script
   starts them directly.
5. **Start the gatherers** on the cache host (`gather_fastcache.py`) and
   on the consumer host (consumer-side hook or wrapper).
6. **Request and run the transfer**: `lclstream get --mtls <config>`
   (or the remote consumer through the runner). Record the command line
   in `meta.json`.
7. **Wait for completion**: the `lclstream get` exit plus the API's
   transfer state. If the run doesn't complete within the timeout, mark it
   `failed` in `meta.json` and still collect the logs.
8. **Clock offsets, after**, then stop the gatherers and the collector.
9. **Gather** the program outputs that aren't streamed (`gather_*.py`
   write into `raw/`).
10. **Analyze**: `analyze.py local/T3/<run id>` writes
    `figures/*.png` and `tables/*.csv`.

### Figures from `analyze.py`

1. Cumulative bytes vs time, one curve per stage boundary, on the common
   clock, with offset bounds. The headline figure.
2. Buffer occupancy: producer-out minus consumer-in, and each boundary's
   in minus out, vs time.
3. Gantt strip: state transitions (queued, active, first byte, last byte,
   completed) per component, from `gather_timeline.py`.
4. Per-test summary table: bytes, duration, mean and peak rate per
   stage, time to first byte, and which stage was the bottleneck in each
   100 ms window (the stage with the smallest output rate while upstream
   was non-empty).
5. T6 only: frames received, `integrate_ok`, `indexing_failed`,
   `not_enough_spots`, and `n_indexed` min/max/mean.

Cross-site comparison (sdfdtn002, lux, perlmutter) is a table of the same
quantities with one row per site.

## remote-cmd

We'll use the https://github.com/frobnitzem/remote-cmd/ transport to
execute commands through persistent SSH tunnels to remote HPC systems.
The package contains a server run on a remote system and a client
run on the local one. The `remote shell ...` client passes commands through
UNIX socket to UNIX socket forwarding rule setup over a normal SSH login.

To use it here, we vendor `exosuit/services/remote-cmd/run.py` (and its `run.sh`) into
`scripts/` and keep the systems file as `remotes.yaml`, with entries for
`dtn`, `lux` and `perlmutter`. Each system defines an `--env default` that sets
the working directory and loads what the consumer needs, so
`remote lux sbatch ...` behaves the same in every test. `run.sh --remote X`
selects the system. This is only a runner; no benchmark data goes through
it.

## Order of work

1. `collector.py` and `lclstream.clockskew`, tested on the laptop alone.
2. lclstreamer timing hook; run T1/T2 locally against `lclstream pull`.
3. fastcache gatherer; run T0 locally (confirm `rc_count` units).
4. `analyze.py` figure 1 on T0/T1 data.
5. `gather_timeline.py` and T3 against the local podman stack.
6. Broker timing patch (feature branch, PHIL-gated), T6 locally with the
   cxidb-229 emulator data.
7. Port the drivers to `run_s3df.sh`: host becomes sdfdtn002
   (134.79.23.42); T4 and T5 run there.
8. The remote consumers (lux, perlmutter).

## Running (work in progress)

```
scripts/run.sh local T0            # SIZES="8192 1048576 67117364"; counts 5000, 500, 10 (override COUNT_<size>=N)
scripts/run.sh local T3            # checks the hand-started stack, then stops: not implemented
```

`--remote NAME` runs the consumer on a remote-cmd system (see `start_consumer`
in `lib.sh`): `REMOTE_CONSUMER` is the command (`%URL%`, `%TIMING%` placeholders;
default `lclstream pull`, or e.g. `.../lcls/run_dials.sh %URL%`), `CONSUMER_URL`
and `CONSUMER_TIMING` give the cache and collector addresses as seen from there.
The remote host's clock offset is measured by `remote_clock_offsets` (lib.sh):
`python -m lclstream.clockskew` runs on the remote (its venv needs a recent lclstream) and measures against
`REMOTE_CLOCK_SERVER` (default `$COLLECTOR_HOST:$COLLECTOR_PORT`, as seen from the
remote; set `COLLECTOR_HOST` to sdfdtn002 for real runs). Tested on dtn against a
loopback clock server only. `--remote dtn|lux` defaults the consumer to
`/lustre/orion/csc741/proj-shared/rogersdd/lcls/lcls/run_consumer.sh %URL%`.

`lclstream push|pull --timing` write one record per `LCLSTREAM_TIMING_WINDOW`
seconds (default 0.1; the T0 driver uses 0.001, since a case lasts under a
second). Remote consumers do not receive the variable.

`run.sh` sources `lib.sh` plus `run_local.sh` (laptop) or `run_s3df.sh` (phase
2, not written). `--remote NAME` is accepted by the grammar but not wired in.
Each case gets `local/T0/<run id>/` holding `meta.json` (git describe of each
repo, image ids, host), `clock_<host>.{before,after}.json`, the cache config
and logs, and `raw/<src>.<host>.jsonl`. The driver ends each case by checking
that every stage saw the same byte total, and fails if not.

The API and producer are started by hand and the driver only checks them
(`check_stack`): straight mTLS, probing `:4433` (psik_api) and `:8000` (API)
with the certified identity in `$CERTIFIED_CONFIG`. There is no oauth2 proxy
or Dex in this setup.

### Producer image

`container/Containerfile.pr51` builds `localhost/lclstream-pr51`: the
`example/Containerfile.simple` recipe, with lclstreamer installed from the
`lclstreamer` named build context (the pr51 worktree rebased onto
`feat/timing`) and the fastcache binary copied from
`localhost/lclstream-fastcache`. The build command is in the file header.
Checked: it contains `SimplonBinarySerializer`, `--timing`, `lclstream-fastcache`,
`psik` and `certified`. The branch is also on the fork now, so a git ref
could replace the local context once the history stops changing.

### Findings from the T0 smoke test

The per-stage byte-total check caught two losses. Both are fixed; they are
kept here because they are how to read an old result.

1. **`lclstream push` dropped its tail on exit** (lclstream `52d94cf`).
   `pusher` counted a message as sent when `socket.send` queued it, and the
   process exited with the rest still queued, so a replay longer than the
   receiver's high-water mark was silently truncated (20 sent, 10 delivered
   with `hwm: 10`). Fix: `pusher` sets a bounded `LINGER` (60 s) and `push`
   terminates the context before exiting.
2. **fastcache dropped messages queued when the last producer
   disconnected.** The receiver set `shutdown` and called `zmq_close`
   without draining its PULL socket, so up to `hwm` messages were lost
   (20 x 1 MiB: 15 arrived). Fix: the receiver keeps reading with
   `ZMQ_DONTWAIT` until `EAGAIN`, queues and counts each message, and only
   then sets `shutdown` (fastcache PR #18, `feature/drain`). Runs made before
   the fix, or with a cache that lacks it, lose their tail and are not usable.
3. **Don't probe the cache's input port.** A bare TCP connect counts as a
   producer that came and went and shuts the cache down (`expected_producers`).
   The driver waits for the cache's log line instead.
4. **The cache config uses enum names.** Upstream fastcache parses `type` as
   a string (`"LockFreePush"`); an unrecognized value, such as the old `4`,
   silently selects `Simple`. `meta.json` records the image named by
   `FASTCACHE_IMAGE`.
5. **Shutdown rule.** With `timeout: -1` (the default) only producer
   connections end a run: all `expected_producers` must have connected and
   the last must have disconnected. A positive `timeout` is a fallback that
   arms once the expected producers have connected or a message has arrived
   (inproc emits no connection events). T0 uses `timeout: -1`.

### First T0 result (laptop, loopback)

`scripts/analyze.py local/T0/<run id>` writes `figures/cumulative.png` and
`tables/summary.csv`. Runs: cache `d105d40` (image `:dev`), lclstream `52d94cf`.

| size | msgs | bytes (every stage) | producer MB/s | cache in MB/s | consumer MB/s |
|---|---|---|---|---|---|
| 8 KB | 50 | 409,600 | ~500 | sub-ms | ~209 |
| 1 MiB | 50 | 52,428,800 | 1313 | 1248 | 1224 |
| 67,117,364 B | 10 | 671,173,640 | 1458 | 1465 | 1500 |

Reading it:

- The cache is not the bottleneck on loopback. `fastcache.out` follows
  `fastcache.in` within 1 ms, with at most one message held (the 8 KB case
  held up to 8). The rate is set at the producer and the loopback, about
  1.2-1.5 GB/s.
- Limits of the measurement: producer and consumer give one aggregate over
  `[t0, ts]`, drawn as a dashed straight ramp, so only the cache curves show
  burst structure. fastcache records carry the cache's own 1 ms clock, so
  the 8 KB case (under 3 ms) and the occupancy panel are resolved only to
  1 ms, and its MB/s is not meaningful. Clock bound on loopback is about
  20 microseconds.
- This is a laptop loopback baseline, not a network number. LAN and WAN
  cases (plan: T0 on s3df) are still to come.

## Decisions

- **Collector port:** 30777 (`collector.py --port 30777`, the default).
- **Phases.** Phase 1 runs on the laptop: collector, cache, metric gatherer
  and a local consumer. Streaming off the laptop is not measured. After it
  is committed and pushed, phase 2 runs from a pull of developerdocs on
  sdfdtn002: collector and cache there, consumers at sdfdtn002,
  perlmutter, dtn (OLCF) and, once a compute-node test can be scheduled,
  lux.
- **Message sizes** for T0 and T1: 8 KB, 1 MB and 67117364 bytes (the
  size of one real Jungfrau message). Add sizes later only if it matters.
- **End-to-end runs** use one fixed run of mfx101592326, currently 51;
  change it only if the count rates call for it.
- **Replay set (T5):** 100 events, 102 messages, gathered with
  `lclstream pull | tar xf -` into `benchmarks/data/` and copied to each
  site:
  - laptop: `/home/99r/para/projects/LCLStream/src/developerdocs/benchmarks/data`
  - s3df: `/sdf/home/r/rogersdd/lclstream/src/developerdocs/benchmarks/data`
  - OLCF: `/lustre/orion/csc741/proj-shared/rogersdd/lcls/developerdocs/benchmarks/data`
- **Consumer exit** is recorded: every consumer wrapper writes a `stop`
  record with its exit status and timestamp. A canceled cache shows up as
  an API event and is not an error.
- **Startup stage:** the first run on a cold psana cache took 24.5 s from
  the first to the last PSANA-INFO line, and a repeat took 14.9 s. Record
  both as "cold" and "warm" and do not average them.

### Replay order

`00052.h5` is 39 bytes while the other 100 data files are about 65 MB. It
looks like an end-of-stream marker from whichever rank finished first, so
it arrives mid-sequence. T5 replays the files **in file order**, with the
marker where it is: the receiver is robust to this out-of-order arrival.

## Loose ends still open

- Whether the collector port is reachable from perlmutter and dtn
  (OLCF) as well as from s3df; check with `python -m lclstream.clockskew` from each.
- The T6 consumer's source: the fixed mfx101592326 run replayed
  through lclstreamer (`stream_api = lcls`). The cxidb-229 emulator
  (`stream_api = nxmx`) stays a local-only check.
- The timeout and failure handling when psik or the API doesn't report
  completion.
