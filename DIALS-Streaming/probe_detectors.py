"""List detectors/PVs of an LCLS run. Run on s3df inside the lclstreamer psana2 env:
   pixi run --manifest-path <lclstreamer> -e psana2 python probe_detectors.py mfx101592326 [run]
With no run number, prints the xtc2 runs found for the experiment."""
import sys, glob
from psana import DataSource

exp = sys.argv[1]
if len(sys.argv) < 3:
    d = f"/sdf/data/lcls/ds/{exp[:3]}/{exp}/xtc"
    print(d); [print(f) for f in sorted(glob.glob(d + "/*-s000-c000.xtc2"))[:50]]
    sys.exit()
ds = DataSource(exp=exp, run=int(sys.argv[2]), max_events=1)
run = next(ds.runs())
print("detinfo:")
for k, v in sorted(run.detinfo.items()): print("  ", k, v)
print("epicsinfo:")
for k, v in sorted(run.epicsinfo.items()): print("  ", k, v)
