# DIALS Streaming

[`dials_streaming`](https://github.com/dwmoreau/dials_streaming) receives detector
frames over ZeroMQ and processes them with DIALS/cctbx (`dials.stills_process`:
spotfinding, indexing, integration). This page covers building the container,
testing it with a public dataset, and pointing it at LCLStreamer.

Status (2026-12-08): the container (with a source-built `mpi4py` and a vendored
`PSCalib`) builds and the emulator → orchestrator →
`dials.stills_process` path runs end to end on public data (see
[cxidb-229.md](cxidb-229.md)). The lclstreamer → dials_streaming path has not
been run yet. The open items are at the bottom.

## Pieces that must match

Four things change together. Pin them as a set.

| Piece | Where | Must match |
|---|---|---|
| lclstreamer `SimplonBinarySerializer` | [PR #51](https://github.com/lclstream/lclstreamer/pull/51) (on top of upstream main, which has #60 aliases) | dxtbx `StreamLCLStreamer` (wire format) |
| dxtbx stream formats | `cctbx/dxtbx` branch `streaming` (pinned SHA in `container/Dockerfile.streaming`) | the lclstreamer serializer and dials_streaming |
| dials_streaming | `dwmoreau/dials_streaming` (`main`) | dxtbx; its PHIL schema defines the config files |
| your lclstreamer YAML | `lclstreamer-mfx101592326.yaml` here | the lclstreamer version (aliases, see below) |

The DIALS release (3.31.0) does **not** contain the dxtbx stream format classes
(`Stream.py`, `StreamDectrisSimplonStreamV2.py`, `StreamLCLStreamer.py`,
`nxmx_stream_writer.py`). The `streaming` branch also changes C++ in the shared
`Panel`/`Detector` headers, so the container recompiles cctbx/dials from source.

## Upstreams to watch: dials\_streaming and dxtbx

- **PHIL files: watch dials_streaming.** The parameter schema is
  `dials_streaming/components/phil.py`. The example PHIL files in the dials\_streaming
  repo lag behind it. The cxidb-229 example needed four fixes (listed in
  [cxidb-229.md](cxidb-229.md)), and some mistakes fail silently (a renamed
  `emulator.run_id` made the emulator stream nothing). When you update
  dials\_streaming, re-validate your PHIL files against `phil.py`.
- **Code and wire format: watch dxtbx.** The `streaming` branch is a matched pair with
  dials\_streaming and the lclstreamer serializer. Bump `DXTBX_REF` in
  `container/Dockerfile.streaming` only together with the other two.

## Building the container

Files are in [`container/`](container/).

1. Download the DIALS installer and put it next to the Dockerfile:
   `https://github.com/dials/dials/releases/download/v3.31.0/dials-v3-31-0-linux-x86_64.tar.xz`
2. Check out dials_streaming as `./dials_streaming`.
3. Build:

```bash
podman build -f Dockerfile -t dials .
podman build --network host --memory 10g --memory-swap 10g --build-arg JOBS=3 \
       -f Dockerfile.streaming -t dials-streaming .
```

The `--build-arg DIALS_VER=3-31-0` and `DXTBX_REF=<sha>` args set the versions.

Notes from the first build:

- **The compile is memory hungry.** An unrestricted `-j20` build exhausted a 31 GB
  workstation. Use `JOBS=3` with a podman memory cap. Rootless podman supports
  `--memory`/`--memory-swap` (cgroup v2 `memory` controller). `--cpus` fails where
  the `cpu` controller isn't delegated, so `JOBS` is the only CPU control.
- **The installer's SCons cache is stale and it ships no object files.** Without
  `--config=force` the C++14 configure probe fails with "C++14 is not available".
  Deleting `.sconf_temp` alone is not enough. The step compiles from source.
  The `Dockerfile.streaming` step took 13 minutes at `-j3`.
- **Python is 3.14** in the v3.31.0 conda base. The wrapper scripts detect the version
  and use `libtbx.python` (the dials_streaming `CLAUDE.md` requires it).
- **Do not mount a directory that contains a `dials_streaming/` folder as the working
  directory.** `with_conda.sh` does `cd data`, so a stray copy there shadows the
  installed package as an empty namespace package.
- `plain python` in the image is not the cctbx python. Use `libtbx.python`.

### MPI

The container's MPI must match the ABI of the MPI on the HPC system where it will run,
because the host's MPI libraries are what get used there. Check the facility's docs
and the host `mpirun --version`.

- The lclstreamer pixi env pins conda-forge `mpi4py-4.1.0` built against Open MPI 4.1.6
  on s3df. The container builds `mpi4py` from source against the image's Debian MPICH
  4.0.2 (`container/Dockerfile`). A pip wheel expects `libmpi.so.12` and fails to import.
  Whether the HPC host's MPI libraries can be bound over this one under `apptainer` is
  not tested here; check the facility's docs for the ABI-compatible MPI.
- Recipe: `MPICC="mpicc -shared" pip install --no-cache-dir --no-binary=mpi4py mpi4py`
  (applied in `container/Dockerfile`; `from mpi4py import MPI` works in the image).

## Running

Single node, all processes on one machine (`libtbx.python` is already the dispatcher):

```bash
dials_streaming.emulator config.phil          # replay recorded data (testing)
dials_streaming.orchestrator config.phil      # broker, workers, archivers
```

A walk-through with a public dataset and a small download is in
[cxidb-229.md](cxidb-229.md).

## Feeding it from lclstreamer

There are two paths. Both need the matched lclstreamer (PR #51 on current main).

- **Direct:** run `lclstreamer` at PR #51 on s3df with
  [`lclstreamer-mfx101592326.yaml`](lclstreamer-mfx101592326.yaml). A consumer on
  `tcp://127.0.0.1:12321` (or dials_streaming's broker) receives the stream.
- **API:** `lclstream get <config> --server …` through lclstream_api. The server
  overwrites `data_handlers`. The deployed producer must include PR #51.

### The `->` alias syntax and the lclstreamer rebase

Multi-field `psana_fields` entries must be aliased: `"raw.ebeamPhotonEnergy -> PhotonEnergy"`
stores the value under `PhotonEnergy`. The alias is the key the serializer reads. A
single field with no alias is stored under the data source's own name. This came in with
lclstreamer PR #60 and is in upstream main. The Simplon serializer was only updated for
those keys in PR #51. So a yaml and an lclstreamer must be a matched pair:

- before #60: unaliased field names (the old dials_streaming
  `lclstreamer-psana2-simplon-nersc.yaml`);
- from #60 on: aliases, and the serializer from #51.

The rebase is required in practice: the psana2 conda build was updated on Nov 5 and the
older lclstreamer no longer runs against it. PR #51 merges cleanly into upstream main
(`e799523`, which also has the models split #66 and the psana upgrade #68), checked by a
trial merge.

### Probing an experiment

[`probe_detectors.py`](probe_detectors.py) lists the detectors and PVs of a run. The
candidate yaml inherits names from `mfx100852324` (`jungfrau`, `feespec`,
`SIOC:SYS0:ML00:AO192`, `ebeamh`). They have not been checked against
`mfx101592326`. A first probe attempt on s3df failed with `CERTIFICATE_VERIFY_FAILED
(certificate has expired)` on a `psdmint.sdf.slac.stanford.edu/calib_ws` lookup (unresolved:
either the server certificate or the pixi env's CA bundle).

## Open items

- `PSCalib` is vendored in `container/pscalib-vendor/` (a subset of lcls2
  `psana/pscalib/geometry`, BSD-3), so the image needs no psana. dxtbx's
  `get_jungfrau_detector_asic` builds a 64-panel Jungfrau 4M detector from it. A dxtbx PR
  adds a psana2 fallback for the `GeometryAccess` import, as `SegGeometryStore` already has.
- Run lclstreamer at PR #51 against a real run, direct path first, then the API path.
- Compare the stills_process results with the dials.stills_process reference for
  cxidb-229 (the run so far shows the pipeline works, not that results are correct).
- A cxidb-229 reader for lclstreamer (NXmx → Simplon serializer) would test the
  serializer without psana.
