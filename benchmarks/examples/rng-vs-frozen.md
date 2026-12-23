# Example: does the random generator limit the producer?

One benchmark from start to finish, on a laptop: the same stream with and
without the random generator, against 1 to 8 parallel receivers.

## Question

`test_rng` (a new random array for every event) against `test_frozen` (one
pre-generated array, reused). If the producer is limited by generating data,
`test_frozen` will be faster, and adding receivers will not change either.

## Setup (once)

From `developerdocs/integration/`:

```bash
./setup.sh          # test venv and identity (prints the venv's path)
./build.sh          # fastcache, producer and API images
```

Then, in the shell that runs the benchmark, activate that venv and set
`REMOTE_BIN` (see the README's "Environment").

`stack/up.sh bench` (the script below starts it if needed) runs the producer
and API containers and a `remote_server` that the benchmark's receivers run
through. It mounts `benchmarks/scripts` into the producer, so script edits
apply to the next run. `./stack/down.sh` stops everything.

## Run

```bash
benchmarks/examples/rng-vs-frozen.sh            # parallelism 1 2 4 8, about 3 minutes
```

Each point is one call of `collected.py`, which starts a timing collector, runs
the command, and prints one verdict line:

```
ok   test_frozen-p2  drops=0  cache_in=0.37 GB/s  consumer=0.41 GB/s  start=7.2s  run=10.3s
```

The command it wraps is three layers, outermost first:

| layer | does |
|---|---|
| `collected.py LABEL CMD…` | collector, clock offsets, metadata, `output.log`, verdict |
| `with_lcls.py REQUEST CMD…` | POSTs the request to the API, appends the stream URL, deletes the transfer after |
| `pull.py -p N -n 1 URL` | N receiver processes with 1 dial each, payload discarded |

Run directories go to `integration/results/rng-vs-frozen-<time>/<site>/<label>-<time>Z/`
(`raw/` records, `tables/summary.csv`, `args.json`, `output.log`). Figures need
matplotlib in the venv and are skipped without it.

## Compare

```bash
benchmarks/scripts/compare.py integration/results/rng-vs-frozen-<time>
```

Labels of the form `NAME-pN` become rows and columns:

## Result

2026-12-23, laptop, 16 producer ranks (the `bench` profile) x 16 events of
8 MB per run (256 messages, 2 GiB), one receiver dial per process, everything
on one host. The producer image is built from `integration/dev-sources.env`
(lclstreamer with `--timing` and `linger`):

| consumer GB/s | p=1 | p=2 | p=4 | p=8 |
|---|---|---|---|---|
| test_frozen | 0.75! | 0.73! | 1.19 | 1.29 |
| test_rng | 0.46! | 0.85! | 0.96 | 0.94 |

Each run is checked against its expected message count (`--expect-messages`:
ranks x events per rank). A `!` marks a run that did not deliver them all. At
p=1 and p=2 the cache delivered all 256 messages but the receivers got 132 to
245, so those cells are not valid rates. The cause is not found; with one or
two receivers the cache queue is slower than the producers' 16 ranks.

## Reading it

- With enough receivers (p=4, 8), `test_frozen` is 1.2 to 1.4 times faster than
  `test_rng` at 16 ranks, where one rank alone showed about 4 times. The
  generator limits each rank, but 16 ranks hide most of it.
- Throughput rises from p=2 to p=4 and then flattens (1.2 to 1.3 GB/s): the host
  is full (producers, receivers, cache and collector share its cores).
- Noise is real; read ratios, not third digits.
- The first full-sweep numbers (one rank, 0.44 vs 0.11 GB/s) are in the git
  history. Always give `--expect-messages`: without it the short p=1 and p=2
  runs above would have printed `ok`.

`integration/timing.sh` runs the frozen p=4 point of this example under the
integration test harness (stack up, run, logs, stack down).

## Making your own

Copy `rng-vs-frozen.sh` (its `run()` is what `integration/timing.sh` sources): choose a request file in `benchmarks/templates/`,
label runs `NAME-pN`, and call `compare.py` on the output directory. A different
receiver is a different leaf in place of `pull.py`.
