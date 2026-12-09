#!/bin/bash
#
# Run a cache using psik.
#
# You will need to check the cache status
# and cancel it manually (if it's not used) via psik.
#
# psik ls <jobid> / psik cancel <jobid>

BASE=/sdf/home/r/rogersdd/lclstream/tests
psik=/sdf/home/r/rogersdd/lclstream/psik_api/latest/bin/psik

export PSIK_CONFIG=$BASE/psik_config.json

# Just run the job
# This one is confirmed working.
$psik run test_cache.yaml
