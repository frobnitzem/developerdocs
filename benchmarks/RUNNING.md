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

## T4/T7 sweeps with `lclstream get` consumers

The API-launched producer is 64 lclstreamer ranks, so it is not producer-limited
the way `lclstream push` is (T0). The consumer is `lclstream get`, which sends a
lclstreamer config to the API, writes the stream as a tar to stdout, and opens
`--ndial N` parallel PULL connections. The serializer and source are chosen by
the config file the consumer sends; the API replaces `data_handlers`.

Configs live in this repo, which is synced to the consumer system (dtn:
`/lustre/orion/csc741/proj-shared/rogersdd/lcls/developerdocs`). `templates/` holds
the synthetic ones; `DIALS-Streaming/lclstreamer-mfx101592326.yaml` is the real
source (psana2, run 51, SimplonBinarySerializer).



| File | Source | Serializer | Test |
|---|---|---|---|
| `t4_rand_msgpack.yaml` | random array, regenerated per event | MessagePack | T4 |
| `t4_rand_hdf5.yaml` | random array, regenerated per event | HDF5, uncompressed | T4 |
| `t7_const_msgpack.yaml` | one pre-generated array reused (`always_random: false`) | MessagePack | T7 |
| `DIALS-Streaming/lclstreamer-mfx101592326.yaml` | psana2 `exp=mfx101592326,run=51,max_events=100` | Simplon | T4 (real) |

There is no zeros source. `always_random: false` generates the array once and
reuses it, which removes generator cost; the bytes are still random, so they do not compress.

Each message is a 16779341-element float32 array (67117364 bytes, about 64 MB).
`number_of_events_to_generate` counts per rank: 64 ranks x 2 events = 128
messages, 8.6 GB per case. Lower it if the run must be shorter. Each rank holds
a few copies of its array (about 200 MB), so a node needs about 15 GB for the 64 ranks.

```bash
D=/lustre/orion/csc741/proj-shared/rogersdd/lcls/developerdocs   # this repo, on dtn
C=$D/benchmarks/templates
export CONSUMER_URL=https://sdfdtn002.slac.stanford.edu:4433    # the cert is not valid for the IP
get() { echo "lclstream get --mtls --ndial $1 --server %URL% --timing %TIMING% $2 >/dev/null"; }

# real source first
REMOTE_CONSUMER="$(get 16 $D/DIALS-Streaming/lclstreamer-mfx101592326.yaml)" LABEL=real scripts/run.sh slac --remote dtn T4

# serializer comparison and consumer-count sweep
for ser in msgpack hdf5; do
  for n in 1 4 16; do
    REMOTE_CONSUMER="$(get $n $C/t4_rand_$ser.yaml)" LABEL=$ser-n$n scripts/run.sh slac --remote dtn T4
  done
done

# transport-only ceiling (T7)
for n in 1 4 16 64; do
  REMOTE_CONSUMER="$(get $n $C/t7_const_msgpack.yaml)" LABEL=n$n scripts/run.sh slac --remote dtn T7
done
```

Output goes to `dtn/T4/<id>` and `dtn/T7/<id>`. Before a case, check that no
cache from an earlier case still holds the ports (`ss -tln`). Each run's `meta.json`
records `tcp_wmem`, `tcp_rmem` and the congestion control of the sender, because
site tuning changed these between runs.

`lclstream` and the certified identity come from the default venv on dtn
(`certified` resolves its config from `$VIRTUAL_ENV/etc/certified`); no
`CERTIFIED_CONFIG` is needed. `max_events=100` in the real config is a
smoke-test size; raise it for a rate measurement. The detector and PV names in
that file were inherited from another experiment and still need checking with
`DIALS-Streaming/probe_detectors.py`.

The DIALS consumer (`run_consumer.sh`) takes a `tcp://HOST:PORT` and cannot be
used as the T4 consumer as it is: the T4 driver passes it the API address.

## Known gaps

- The consumer's own timing in T4 exists only if the consumer script passes
  `%TIMING%` to `lclstream pull --timing` (needs lclstream `bf2bf78`; the
  `2.1.1` on s3df does not have it). Without it `fastcache.out` stands in
  for the consumer.
- No timeline gatherer (API state, Slurm queue time).
- IPv6 is not exercised (v4 only; see README).
