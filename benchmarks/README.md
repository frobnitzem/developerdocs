# LCLStream pipeline benchmarks

How to build a benchmark of the LCLStream pipeline from small tools, run it
locally or with receivers at a remote site, and read the result. Worked
examples are in [`examples/`](examples/); start with
[`examples/rng-vs-frozen.md`](examples/rng-vs-frozen.md) (the method, end to
end) and [`examples/batch-scaling-plan.md`](examples/batch-scaling-plan.md)
(a sweep with many producer and receiver processes).

```
startup -> producer ranks -> network -> forwarder (fastcache) -> network -> receivers
```

The evidence is the **cumulative bytes and messages** that enter and leave each
stage on one common clock, plus one verdict line per run. A stage whose output
curve is flat while its input rises is blocking; a stage that is starved is
downstream of the bottleneck. Per-message jitter is not measured.

## Anatomy of a test

A test is a command line made of layers. Each tool wraps the rest of the
command, appends what it knows (an address) as the last argument, and returns
the command's exit status:

```
collected.py LABEL                    run dir, collector, clocks, verdict
  with_lcls.py REQUEST                get a stream from the API, delete it after
    pull.py -p N                      the receivers
```

Complexity lives in the leaves (starting many processes, editing a request).
A driver is a loop over one parameter that calls `collected.py` and then
`compare.py`; `examples/batch-scaling.sh` is about ten lines.

To make a new test: pick a **request** (`templates/`), a **receiver** leaf, and
the **parameter** to vary; label each run `NAME[-bB]-pP`; give
`--expect-messages` so a short run cannot pass; end with `compare.py`.

## Tools (all in `scripts/`)

### `collected.py`: one measured run

```
collected.py [--remote R] [--out DIR] [--expect-messages N] LABEL CMD [ARG...]
```

Starts a timing collector (port 30777) on this host, measures clock offsets to
`R` before and after, runs `CMD` (on this host, or on `R` through remote-cmd),
analyses the records and prints one line:

```
ok   hdf5-b16-p16  drops=0  cache_in=1.58 GB/s  consumer=1.61 GB/s  start=5.4s  run=29.0s
FAIL hdf5-b16-p16  drops=0  ...  messages=2016 expected=2048
```

`CMD` and every process it starts see `LCLSTREAM_TIMING` and
`LCLSTREAMER_TIMING` (`tcp://HOST:PORT/RUN`) and report to the collector. This
host is the reference clock. `--collector-host` is the address `R` uses to
reach this host. Use absolute paths in `CMD`: on a remote it starts in the
`default` env's directory.

`--expect-messages N` is recorded in `args.json` when the run starts. The
verdict fails the run if the consumer's message count differs. Use messages,
not bytes: HDF5 and compression change message size. Run directory:
`DIR/<site>/<LABEL>-<time>Z/` with `raw/`, `clock_*.json`, `meta.json`,
`args.json`, `output.log`, `tables/summary.csv`, `figures/cumulative.png`
(matplotlib needed for figures). `DIR/current` links to the newest.

### `with_lcls.py`: a stream from the API

```
with_lcls.py [--server URL] [--set KEY=VALUE ...] REQUEST CMD [ARG...]
with_lcls.py --set processing_pipeline.batch_size=64 templates/t7_hdf5_frozen.yaml pull.py -p 16
```

POSTs `REQUEST` (an lclstreamer request, yaml) with certified mTLS, runs `CMD
... URL`, then DELETEs the transfer. `--set` edits a dotted key of the request
first (the key must exist). `--server` or `$LCLSTREAM_API`: the API address
(`https://localhost:8000` on the local stack, `https://sdfdtn002.slac.stanford.edu:4433`
at SLAC).

### `with_cache.py`: a cache without the API

```
with_cache.py [--in-port N] [--out-port N] [--public-ip IP] PRODUCER CONSUMER
```

Starts a fastcache; `PRODUCER` gets its input URL appended, `CONSUMER` its
output URL (consumer starts first). Use it to test the transport without
lclstreamer or the API, e.g. a replay producer into `pull.py`.

### `pull.py`, `pget.sh`, `count_pull.py`: receivers

```
pull.py [-p NPROC] [-n NDIAL] URL      # NPROC `lclstream pull` processes
pget.sh SERVER NPROC NDIAL CONFIG [TIMING]   # same, but POSTs the request itself
count_pull.py ...                      # `lclstream get` with a minimal receiver
```

`pull.py` is the default leaf: `NPROC x NDIAL` connections share the stream,
the payload is discarded, and the status is non-zero if any receiver failed.
`count_pull.py` is a diagnostic: if it receives what `lclstream get` loses, the
loss is in lclstream's puller. A new receiver is a new leaf that takes the URL
last and honours `$LCLSTREAM_TIMING`.

### `compare.py`: results side by side

```
compare.py DIR [DIR ...]
```

Reads the run directories and prints consumer GB/s. Labels `NAME-pN` give
`NAME` rows and `p=N` columns; `NAME-bB-pN` give `NAME-pN` rows and `b=B`
columns. `!` after a cell: data lost, stage totals differ, or the message count
was not the expected one. The newest run of a label wins.

### `analyze.py`: records to tables and figures

```
analyze.py RUN_DIR [RUN_DIR ...]
```

Joins `raw/<stage>.<host>.jsonl` on the common clock (per-host offsets from
`clock_*.json`, with bounds) and writes `figures/cumulative.png` (cumulative
bytes per stage boundary; the headline figure) and `tables/summary.csv` (bytes,
messages, duration, mean rate per stage). `collected.py` calls it for you.

### `fetch.py`: bring results home

```
fetch.py [--via HOST] [--path DIR] [--all] REMOTE LABEL
```

rsyncs the newest `LABEL-<time>Z` run (or all, `--all`) that `collected.py`
wrote on another host, e.g. sdfdtn002, into `benchmarks/REMOTE/` here.
Then `compare.py benchmarks/REMOTE` or `analyze.py` on it.

### Underneath

- `collector.py`: the timing sink and clock-ping server (port 30777, standard
  library only). `collected.py` starts it.
- `python -m lclstream.clockskew HOST:PORT --name N`: 200 ping-pongs, keeps the
  smallest round trip; `offset = server - (t0+t1)/2`, bound `rtt/2`. Taken
  before and after each run, interpolated by `analyze.py`. Anything under the
  bound is not interpreted. Over an ssh tunnel the bound only holds for a plain
  TCP forward.
- `gather_fastcache.py`: forwards fastcache's ipc metrics (`fastcache.in`,
  `fastcache.out`) to the collector; started by the API's cache job.
- `sink.py`: the `--timing` sink used by the gatherers (file, `-`, or
  `tcp://HOST:PORT/RUN`; a failing sink is dropped, never raised).
- `remote_run.py SYSTEM [--compute]`: starts `remote_server` on a login or
  compute node of a system in `remotes.yaml` and forwards its socket; then
  `remote shell SYSTEM --env default CMD` runs there. Only a command runner:
  no benchmark data goes through it.
- `--timing` in `lclstream pull|push|get` and lclstreamer writes windowed
  records (`LCLSTREAM_TIMING_WINDOW` seconds; `collected.py` sets 0.01).

## Data model

Every raw record is a JSON line, `ts` in seconds on the **local** clock of
`host` (analysis converts it):

```
{"ts": 1796844703.948, "host": "lux", "src": "consumer", "ev": "rx", "bytes": 1048576, "n": 1}
```

`src`: `producer`, `fastcache.in`, `fastcache.out`, `consumer`. `ev`: `tx`,
`rx`, `start`, `stop`. `bytes` and `n` are increments since the last record. If
the collector is unreachable a component writes `timing.<src>.<host>.jsonl` in
its working directory; copy it into `raw/`.

## Requests (`templates/`)

A request is the yaml a consumer sends to the API. It fixes the source, the
serializer and the batch size; the API replaces `data_handlers`.

| file | use |
|---|---|
| `t7_hdf5_frozen.yaml` | frozen 1 MiB events, HDF5 serializer; batch-size sweeps |
| `t7_const_msgpack.yaml` | frozen 64 MB messages, msgpack; transport ceiling |
| `t4_rand_hdf5.yaml`, `t4_rand_msgpack.yaml` | newly generated random data |
| `rng_small.yaml`, `frozen_small.yaml` | small local pair used by `rng-vs-frozen` |
| `test_cache.*`, `test_producer.*`, `test_lcls_api.sh` | the original s3df-path scripts |

### Count events per rank

`number_of_events_to_generate` is **per producer rank**. Messages are
`ranks x events_per_rank / batch_size`, and a test must make that many for the
receivers to stay busy (batch 256 of 3072 events is 12 messages: fewer than
the receivers). Keep the total constant across a sweep and make it divisible by
the batch sizes. Ranks are the job's `processes_per_node` in the API profile,
but that number starts nothing: the job script must run `mpirun -n RANKS`, and
the cache's `expected_producers` must equal RANKS. Local profile:
`integration/profiles/bench/lclstream_api.yaml` (16 ranks).

## Things to know

- **Check the message count.** A run can end early (a killed producer, a cache
  idle timeout) with equal totals at every stage and a plausible rate. Equal
  stage totals prove only that nothing was lost after the cache. Always pass
  `--expect-messages`.
- **Memory.** Each rank holds about a batch plus serialization copies. 16 ranks
  at batch 256 MiB exhausted a 31 GB host and the producer was SIGKILLed.
- **CPU.** Producers, receivers, cache and collector on one host are CPU-limited,
  and a stalled machine can fail a point. Local numbers check the method; the
  network curve needs remote receivers (at least 16 senders and receivers).
- **Cache shutdown.** fastcache ends a stream with its idle timer
  (`"timeout": 5000` in the API profiles): it exits once no message has
  arrived for 5 s after data first flowed. With `-1` it never exits. A final
  partial metrics interval is never published, so use `metrics_interval: 1` on
  short runs.
- **Don't probe the cache's input port.** A bare connect counts as a producer
  that came and went.
- **The cache config uses enum names** (`"type": "LockFreePush"`); an unknown
  value silently selects `Simple`.
- **Cold vs warm.** The first psana run on a cold cache starts about 10 s
  slower; record cold and warm separately.
- **Repeat.** At least five runs for a result you will quote; noise at the
  third digit is real.

## Environment

The scripts assume, and check, that the lclstream venv is active and that
`REMOTE_BIN` (the remote-cmd `remote` client) is set or `remote` is on PATH.
The venv carries the certified identity (`.venv/etc/certified`) that `message`
uses, so there is nothing else to configure. Keep your own setup in a sourced
file; on sdfdtn002 (stack already running, only the collector, the API request
and the receivers are ours) it is:

```bash
. <checkout>/lclstream/.venv/bin/activate
export REMOTE_BIN=$HOME/src/remote-cmd/.venv/bin/remote
export CERTIFIED_CONFIG=<dir of the identity, if not the venv's>
```

The same holds on lux, dtn and perlmutter: their `default` env activates a venv
that has `etc/certified`, and starts in the developerdocs checkout. Nothing in
`benchmarks/` refers to `integration/`'s cache (`~/.cache/lclstream-integration`,
the local test venv, clones and images); only the `integration/` scripts use it.

## Sites

`remotes.yaml` (vendored remote-cmd systems: `dtn`, `lux`, `perlmutter`) names
each system's directory and venv under `--env default`. Start the tunnel with
`scripts/remote_run.py SYSTEM --compute`, check that `pwd` is the
developerdocs checkout and that lclstreamer works, then run the same driver
with `REMOTE=lux COLLECTOR_HOST=<address of this host as seen from lux>`. On
sdfdtn002 itself the API is `https://sdfdtn002.slac.stanford.edu:4433`.
[RUNNING.md](RUNNING.md) describes the older native (no container) drivers
`run.sh` / `run_s3df.sh`; [HANDOFF.md](HANDOFF.md) holds status notes.

## Former test names

The earlier plan numbered tests T0 to T7. Use the descriptive names:

| old | name | what it measures |
|---|---|---|
| T0 | `cache-baseline` | fastcache with a synthetic pusher and puller, by message size |
| T1 | `producer-msgpack` | lclstreamer random source, msgpack, no cache |
| T2 | `producer-hdf5` | the same with HDF5; T2 minus T1 is the serialization cost |
| T3 | `api-orchestration` | API + psik + cache + lclstreamer + `lclstream get` |
| T4 | `real-data` | real mfx101592326 producer on s3df |
| T5 | `replay` | saved messages through `lclstream push`: ceiling without a producer |
| T6 | `dials-end-to-end` | the same with dials_streaming as consumer |
| T7 | `frozen-ceiling` | many ranks, frozen array, N receivers: transport ceiling |

Directories and scripts that still carry the old names (`sdfdtn002/T0/`,
`run_*.sh`) keep them until they are next touched.
