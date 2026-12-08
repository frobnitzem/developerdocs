# CXIDB-229 emulator test

A test of the `dials-streaming` container with no LCLS access: a cytochrome dataset
(SwissFEL Bernina, Jungfrau 16M, NXmx HDF5) from <https://cxidb.org/id-229.html> is
replayed by `dials_streaming.emulator` and processed by `dials_streaming.orchestrator`
(`dials.stills_process`). It exercises the `nxmx` stream format and the DIALS side, but
not lclstreamer.

## Components

| Component | What it is |
|---|---|
| `input_files.tar` (20 MB) | reference geometry `cyt_geom.expt`, `cyt_mask.mask`, reference models |
| `run_000804.JF07T32V01_master.h5` (20 MB) | NXmx master; an external link to the data file |
| `run_000804.JF07T32V01.h5` (**64 GB**) | 943 frames × 16448 × 1030, float32, contiguous (no chunks or compression) |
| emulator | reads the NXmx files, encodes each frame as a CBOR message, caches them, and streams them over ZMQ PUSH |
| orchestrator | starts the ControlHub, broker, workers and archivers; each worker runs `dials.stills_process` |
| `dsp_cyt.phil` | stills_process parameters (here: P6522, 78.68/265.37 Å) |
| `streaming_params_cyt.phil` | dials_streaming parameters (this directory has working copies with `/data/...` paths) |

## Quick run (small download, 40 frames)

Downloading the full 64 GB file is unnecessary for a smoke test. The data file is one
contiguous dataset, so the first N frames are one byte range. `rangefile.py` provides an
HTTP range reader that `h5py` accepts as a file, and `carve.py` writes a local N-frame
data file and a master whose external link points to it (the `ros3` driver needs an AWS
region and does not work here).

```bash
mkdir -p data && cd data
curl -LO https://cxidb.org/data/229/input_files.tar && tar xf input_files.tar
curl -LO https://cxidb.org/data/229/data/run_000804.JF07T32V01_master.h5
mkdir ../tools && cp /path/to/rangefile.py /path/to/carve.py ../tools/
podman run --rm -v $PWD/../tools:/tools:ro,Z -v $PWD:/data:Z dials-streaming \
       'libtbx.python -I /tools/carve.py 40'      # 2.7 GB, ~1 minute
cp /path/to/streaming_params_cyt.phil /path/to/dsp_cyt.phil . ; mkdir -p cache out
```

The carve script reads `https://cxidb.org/...` with a plain `rangefile/0.1` user agent
(the default Python urllib agent was refused with HTTP 403).

Run the pieces (mount `data/` as `/data`; use a directory that does **not** contain a
`dials_streaming/` folder):

```bash
# 1. encode and cache the frames only
podman run --rm -v $PWD:/data:Z dials-streaming \
   'cd /data && dials_streaming.emulator streaming_params_cyt.phil --write'
# 2. stream and process together
podman run --rm --network host --memory 12g -v $PWD:/data:Z dials-streaming 'cd /data
 (timeout 400 dials_streaming.emulator streaming_params_cyt.phil > out/emulator.log 2>&1 &)
 sleep 3
 timeout 240 dials_streaming.orchestrator streaming_params_cyt.phil > out/orchestrator.log 2>&1'
```

The orchestrator is a long-running service. It does not exit when the frames are done,
which is why it's wrapped in `timeout`.

With the full file, drop `maximum_images` and the carve step, and put the real data
files next to the master.

## PHIL fixes against the current dials_streaming

The upstream `examples/cxidb-229` files are out of date with `phil.py`:

- `emulator.series_id` → `emulator.run_id` (the emulator silently streams nothing
  with the old name);
- `emulator.cache_directory` is required;
- `registry.phil.stills_process_params` → `registry.phil.process_params`;
- the `archive { level sort_order timeout }` block is gone;
- the mask is `cyt_mask.mask` in the tar's top level, not under `cyt_geom/`;
- placeholders `/PATH/TO/...` and `IP_ADDRESS_OF_THE_STREAMER` need to be set. For a
  single container, use `127.0.0.1`.

## Results (2026-12-08, `dials-streaming` built from DIALS 3.31.0 + dxtbx `4aad03b`)

- Emulator: 40 frames encoded to a 2.1 GB CBOR cache (~4 frames/s while encoding);
  streamed at ~14 frames/s.
- Orchestrator: 1 broker, 7 workers, 5 archivers (single node). It wrote
  `r0804_master.h5` and five `r0804_00_00N.h5` data files (2.1 GB).
- `dials.stills_process` ran on every frame. The per-frame event logs
  (`out/r0804/000_rg000/debug/debug_00_00N.txt`, one line per event: `start`,
  `spotfind_start`, `index_start`, `refine_start`, `integrate_start`, then a final
  `integrate_ok`, `indexing_failed_<n>` or `not_enough_spots_<n>`) account for all
  40 frames:

  | final outcome | frames |
  |---|---|
  | `integrate_ok` | 18 |
  | `indexing_failed` | 20 |
  | `not_enough_spots` | 2 |

  The five archivers each wrote `out/r0804/000_rg000/out/r0804_00_00N_{strong,indexed,integrated}.{expt,refl}`
  (one set per archiver, holding all of that archiver's frames). Per-frame `n_indexed`
  values (3-308 across the worker logs in `stdout/info_rank*.out`, which repeat the value
  during refinement) have not been summarized, and the results have not been compared
  with the reference processing in the CXIDB deposit. Only the first 40 of 943
  frames were used, so the 45% integration rate says nothing about the full run.
- A rerun on the image with the source-built `mpi4py` gave the same counts (18 / 20 / 2) and
  no tracebacks, so the outcome is reproducible.
