import sys; sys.path.insert(0, "/tools")
import h5py, numpy as np
from rangefile import RangeFile
N = int(sys.argv[1])
src = h5py.File(RangeFile("https://cxidb.org/data/229/data/run_000804.JF07T32V01.h5", block=64 << 20), "r")
with h5py.File("/data/run_000804.JF07T32V01.h5", "w") as dst:
    d = dst.create_dataset("data/data", shape=(N,) + src["data/data"].shape[1:], dtype="float32")
    for i in range(N):
        d[i] = src["data/data"][i]
    dst.create_dataset("data/pulse_id", data=src["data/pulse_id"][:N])
with h5py.File("/data/run_000804.JF07T32V01_master.h5", "r+") as m:
    del m["entry/data/data"]
    m["entry/data/data"] = h5py.ExternalLink("run_000804.JF07T32V01.h5", "data/data")
print("done", N)
