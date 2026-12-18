# Bandwidth vs batch size (T7, HDF5)

Run: `benchmarks/examples/batch-scaling.sh` (`P=32 ...` for 32 receivers,
`REMOTE=lux COLLECTOR_HOST=<sdfdtn002 address> ...` for remote receivers).

## Test

Frozen 1 MiB events (`always_random: False`, float32 `array_shape: 262144`),
`HDF5BinarySerializer`, `batch_size` in 1, 8, 16, 32, 64, 128, 256 (message is
about batch_size MiB), P parallel `lclstream pull` processes (16, then 32 to
confirm the plateau). Request: `templates/t7_hdf5_frozen.yaml`. Labels are
`hdf5-bB-pP`; `compare.py` prints batch size across, `NAME-pP` down.

## Events are counted per producer rank

`number_of_events_to_generate` is per lclstreamer rank, not per stream.

    total events = ranks x number_of_events_to_generate
    messages     = total events / batch_size

Pick the per-rank count so that every rank sends many whole batches, and keep
the total constant across a sweep. The template uses 2048 per rank: 16 ranks
(local `bench` profile) give 32768 events = 32 GiB, divisible by every batch
size, so no partial final batch. At batch 256 that is still 128 messages, 8 per
receiver. On S3DF (64 ranks) use 512 per rank for the same total. Too few
messages leaves receivers idle and the plateau unmeasured. Real runs are O(10k)
events of 65 MB, so 30k x 1 MiB is not large.

## Ranks (what `processes_per_node` does)

`processes_per_node` in the API profile is the rank count psik reports for the
lclstreamer job. It starts nothing: the job script must launch the ranks. The
`bench` profile now runs `mpirun --allow-run-as-root --oversubscribe -n 16
lclstreamer ...` (before: a bare `lclstreamer`, one rank, whatever the number),
and the cache's `expected_producers` must equal the rank count (16). Change all
three together. The job `duration` is 900 s.

The producer image's lclstreamer has no `linger` option (S3DF's has: its
profile patches `linger: -1` so a finishing rank does not drop queued
messages). Locally no drops were seen (`drops=0`), and the verdict line checks
it for every run.

## Reading local numbers

One host runs 16 ranks, 16 receivers, the cache and the collector, so the
local sweep is CPU-limited (20 cores) and a busy machine causes stalls: one
batch-16 run failed on a stall (the metrics gatherer fell behind and its
records stopped) and passed on repeat. Local numbers test the method; the
network-limited curve is the remote run.
