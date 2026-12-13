# Running the DIALS consumer on LCLS run51 (dtn)

| Script | Where it runs | What it does |
|---|---|---|
| `run_consumer.sh tcp://HOST:PORT` | host (dtn) | `apptainer run` of `dials-streaming.sif`, work dir bound as `/data` |
| `start_consumer.sh tcp://HOST:PORT` | in the container | writes `consumer.phil`, runs `dials_streaming.orchestrator` (connects to the URI) |
| `test51.sh [PORT]` | host (dtn) | `lclstream push` of `run51/*.h5` in the background (binds the URI), then `run_consumer.sh` |
| `dsp.phil` | copied to `$WORK` | stills_process parameters (see status) |

Copy this directory to `$LCLS/lcls/` (default `LCLS=/lustre/orion/csc741/proj-shared/rogersdd/lcls`).
Env overrides: `LCLS`, `WORK` (default `$LCLS/work`), `ADDR` (test51), `DSP_PHIL`, `OUT`,
`NPOOLS`, `NARCH`, `TIMEOUT` (seconds; the orchestrator never exits on its own).

`--pwd /` is needed because the image entrypoint runs `cd data` (relative); starting at `/`
lands in the bound `/data`. The entrypoint is `sh -c "$@"`, so `run_consumer.sh` passes a single string.
The pusher must bind the URI first and `run51` must be sent starting with `00000.h5` (the glob is sorted).

## Status (2026-12-10)

Transport works: the consumer received the replayed frames (5.5 GB written).
`dials.stills_process` fails every frame at `preprocess_exception` (`StillsProcess.py:744`
swallows the traceback) with both a minimal `dsp.phil` and `dsp_cyt.phil` minus its geometry/mask
file references. Cause not found. Next step: replay a few frames with a wrapper that prints the
`pre_process` traceback. A real `dsp.phil` (cell, space group, mask, detector names) needs the
experiment's collaborators.
