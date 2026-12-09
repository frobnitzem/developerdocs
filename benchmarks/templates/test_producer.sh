#!/bin/bash
#
# Test the lclstreamer producer via a psik job.
# This runs lclstream pull to consume its data,
# so it should terminate naturally.

BASE=/sdf/home/r/rogersdd/lclstream/tests
psik=/sdf/home/r/rogersdd/lclstream/psik_api/latest/bin/psik
lclstream=/sdf/home/r/rogersdd/lclstream/lclstream/latest/bin/lclstream

export PSIK_CONFIG=$BASE/psik_config.json

$psik run --here -vv test_producer.yaml

# no cache - pull directly from here.
$lclstream pull -vv -l tcp://134.79.23.42:40000 | tar tf -
