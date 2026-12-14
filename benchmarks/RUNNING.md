# What the run script does

`scripts/run.sh slac --remote dtn|perlmutter|lux TEST` runs on sdfdtn002.
`scripts/run.sh local TEST` runs everything on the laptop (see README for the
local T0 flow). Everything on sdfdtn002 is native: no containers. The API,
psik_api and their certified identity are started by hand; the script only
checks them.

Output: `<remote>/<TEST>/<run id>/` (T1/T2: `sdfdtn002/...`), holding
`meta.json`, `clock_*.json`, `raw/<src>.<host>.jsonl`, logs, and after
`scripts/analyze.py <run dir>` the `figures/` and `tables/`.

## Common steps

1. **Pick the run.** `new_run` makes `<site>/<TEST>/<run id>/raw`; `write_meta`
   records git describe of every repo, hosts and the cache config.
2. **Start the collector** (`scripts/collector.py`, port 30777, all
   interfaces) on sdfdtn002. It appends each connection's JSON lines to
   `OUT/<run>/raw/<src>.<host>.jsonl`. Anything that cannot reach it writes
   `timing.<src>.<host>.jsonl` in its working directory instead.
3. **Clock offsets, before.** Each emitting host runs
   `python -m lclstream.clockskew HOST:30777 --name $(hostname)`: 200 ping-pongs
   to the collector, keeping the smallest round trip. The offset's bound is
   `rtt_min/2`. sdfdtn002 is the reference (its own offset is ~0); the remote's
   is measured through remote-cmd. `analyze.py` matches each clock file to
   `raw/*.<host>.jsonl` by hostname.
4. **Run the case** (below).
5. **Clock offsets, after**; stop the collector; print the bytes and messages
   each stage saw (`check_equal`).
6. **Analyze** (by hand): `python3 scripts/analyze.py <run dir>`.

## T0: transport baseline over the WAN

Cache and producer on sdfdtn002, consumer on the remote. Repeated for 8 KB,
1 MiB and 67,117,364 B messages.

1. A fastcache (`LockFreePush`, `metrics_interval 1`, `expected_producers 1`)
   starts natively. It takes producers on 127.0.0.1:31001 and serves
   consumers on `$PUBLIC_IP`:31002. The script waits for its log line and
   never probes the port (a bare connect counts as a producer and shuts it down).
2. `gather_fastcache.py` subscribes to the cache's ipc metrics and sends
   `fastcache.in` (rx) and `fastcache.out` (tx) records, with the cache's own
   clock (ms), to the collector.
3. The remote consumer runs `lclstream pull -d tcp://PUBLIC_IP:31002 --timing
   tcp://PUBLIC_IP:30777/<run id>` (`T0_CONSUMER` overrides).
4. After a settle time (`CONSUMER_SETTLE`, 10 s) `lclstream push` on
   sdfdtn002 sends COUNT copies of one random message to the cache. Its
   `producer` records go to the collector.
5. The producer exits; the cache sees the last producer disconnect, drains,
   and closes; the consumer sees the stream end and logs `exit`.

## T1 / T2: serialization cost

Producer and consumer on sdfdtn002, no cache. lclstreamer's random source
(`InternalEventSource`, `GenericRandomNumpyArray`, float32, batch 1) feeds the
MsgPack serializer (T1) or the uncompressed HDF5 serializer (T2) and pushes to a
local `lclstream pull -l`. lclstreamer's `tx` records add `src_s`, `ser_s`,
`send_s`, `cpu_s` and `rss_kb`; the serialization tax is T2 minus T1.

## T4: through the API (real psana2, or the push producer)

1. `check_stack`: curls psik_api (:4433) and lclstream-api (:8000) with the
   certified identity; fails if either is down or rejects it.
2. `OUT/current` and `benchmarks/current` are pointed at this run. Jobs
   started by the API have static scripts, so they report to
   `tcp://134.79.23.42:30777/current`.
3. Clock offsets, before (sdfdtn002 and the remote).
4. The remote runs `REMOTE_CONSUMER` (the OLCF `run_consumer.sh`, or by default
   a `lclstream pull`). The consumer asks the API for a transfer (mTLS).
5. The API picks a port pair, writes the cache config and `lclstreamer.json`,
   and starts two psik jobs:
   - **forwarder** (local backend, sdfdtn002): fastcache with `expected_producers
     64` and its metrics gatherer;
   - **lclstreamer** (Slurm, one node, 64 ranks): measures its node's clock
     (written to `benchmarks/current/clock_producer.{before,after}.json`),
     then `mpirun lclstreamer --timing ...`. Each rank connects to the cache.
     psana2 may take minutes to start streaming from cold storage.
6. Data flows lclstreamer -> cache -> the consumer. After all 64 ranks
   disconnect the cache drains and exits; the gatherer exits 5 s later.
7. The script waits for the consumer (`T4_TIMEOUT`, 30 min), measures clocks
   again, stops the collector. The psik job directories (stdout, stderr of the
   forwarder and producer) are not copied; do it by hand if needed.

## Known gaps

- The consumer's own timing in T4 exists only if the consumer script passes
  `%TIMING%` to `lclstream pull --timing` (needs lclstream `bf2bf78`; the
  `2.1.1` on s3df does not have it). Without it `fastcache.out` stands in
  for the consumer.
- No timeline gatherer (API state, Slurm queue time).
- IPv6 is not exercised (v4 only; see README).
