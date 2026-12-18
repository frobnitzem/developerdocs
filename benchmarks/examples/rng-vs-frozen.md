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
./setup.sh          # test venv and identity: ~/.cache/lclstream-integration/venv
./build.sh          # fastcache, producer and API images
```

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

2026-12-17, laptop, one producer rank, 16 events of 8 MB per run (128 MB), one
receiver dial per process, everything on one host:

| consumer GB/s | p=1 | p=2 | p=4 | p=8 |
|---|---|---|---|---|
| test_frozen | 0.44 | 0.41 | 0.46 | 0.43 |
| test_rng | 0.11 | 0.08 | 0.07 | 0.12 |

All eight runs finished with `drops=0`. A `!` after a cell would mean data
was lost.

## Reading it

- `test_frozen` is about four times faster than `test_rng` at every
  parallelism: the generator, not the transport, limits one producer rank.
- More receivers change neither row. A single producer cannot feed more than one.
- Run-to-run noise is real. The `test_rng` cell at p=1 measured 0.11 to 0.14
  GB/s over repeats, so read the ratio, not the third digit.
- One rank on one host says nothing about the 64-rank case on S3DF. The point
  here is that the sweep-and-compare method works.

## Making your own

Copy `rng-vs-frozen.sh`: choose a request file in `benchmarks/templates/`,
label runs `NAME-pN`, and call `compare.py` on the output directory. A different
receiver is a different leaf in place of `pull.py`.
