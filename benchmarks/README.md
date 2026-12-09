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

Status: plan. `scripts/collector.py` and `scripts/clockskew.py` exist and work on loopback; nothing else below does yet.

## Layout

```
benchmarks/
  README.md            this file
  templates/           the s3df-path originals (test_cache.sh, ...); exists
  scripts/
    run.sh             front end: run.sh <local|slac> [--remote lux|perlmutter] T3
    run_local.sh       laptop driver: podman kube + local processes
    run_s3df.sh        s3df driver: psik/sbatch on s3df, collector on sdfdtn002
    clockskew.py       ping-pong offset measurement (client and responder)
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

`clockskew.py` has two modes:

- `serve`: runs inside `collector.py`; replies to each request with its
  own `time.time()`.
- `measure HOST:PORT --n 200`: for each sample takes `t0`, sends a request,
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

Needed before this is useful:

- The default interval is 10000 messages. For a 100-event test use 1 to 10.
- Timestamps are milliseconds. That is enough for the buffer curves, not
  for anything finer.
- `rc_count` is the sum of `zmq_recv`/`zmq_send` return values as far as I
  can tell from `threadworker.cpp`. Verify it is bytes, not messages,
  with a known-size synthetic stream in T0.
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

Run each test at least five times. Every run records its own offsets, so
repeats are independent. Vary one thing at a time: message size,
serializer, consumer site.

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
3. **Clock offsets, before.** Run `clockskew.py measure` from every host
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

Vendor `exosuit/services/remote-cmd/run.py` (and its `run.sh`) into
`scripts/` and keep the systems file as `remotes.yaml`, with entries for
`lux` and `perlmutter`. Each system defines an `--env default` that sets
the working directory and loads what the consumer needs, so
`remote lux sbatch ...` behaves the same in every test. `run.sh --remote X`
selects the system. This is only a runner; no benchmark data goes through
it.

## Order of work

1. `collector.py` and `clockskew.py`, tested on the laptop alone.
2. lclstreamer timing hook; run T1/T2 locally against `lclstream pull`.
3. fastcache gatherer; run T0 locally (confirm `rc_count` units).
4. `analyze.py` figure 1 on T0/T1 data.
5. `gather_timeline.py` and T3 against the local podman stack.
6. Broker timing patch (feature branch, PHIL-gated), T6 locally with the
   cxidb-229 emulator data.
7. Port the drivers to `run_s3df.sh`: host becomes sdfdtn002
   (134.79.23.42); T4 and T5 run there.
8. The remote consumers (lux, perlmutter).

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
  (OLCF) as well as from s3df; check with `clockskew.py` from each.
- The T6 consumer's source: the fixed mfx101592326 run replayed
  through lclstreamer (`stream_api = lcls`). The cxidb-229 emulator
  (`stream_api = nxmx`) stays a local-only check.
- The timeout and failure handling when psik or the API doesn't report
  completion.
