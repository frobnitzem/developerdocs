# LCLStream Developer Documentation

This repository contains snippets of documentation useful
for the developers of the LCLStream software ecosystem.

## Integration tests

`integration/` builds the stack from selectable sources and runs the smoke, auth
and (soon) timing tests; see [integration/README.md](integration/README.md).
Agent and developer notes for running it are in [AGENTS.md](AGENTS.md).

## Shipping Images to HPC

For a locally built container, export it to oci format,

    podman save --format oci-archive -o dials-streaming.tar localhost/dials-streaming
    rsync -P dials-streaming.tar remote:/path/

Then, on the HPC side, build an apptainer sif from it:

    apptainer build dials-streaming.sif oci-archive://dials-streaming.tar

You can now run the container with

    apptainer run dials-streaming.sif bash
