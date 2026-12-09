#!/bin/bash
#
# Test the lclstream-api by requesting a stream of random
# data and consuming it.
#
# This uses the lclstream client's end-to-end consumer functionality.

BASE=/sdf/home/r/rogersdd/lclstream
lclstream=$BASE/lclstream/2.1.1/bin/lclstream

export CERTIFIED_CONFIG=$BASE/certificates/dtn

$lclstream get --mtls rand_stream.yaml | tar tf -
