# pscalib-vendor

Subset of `psana/psana/pscalib/geometry` from https://github.com/slac-lcls/lcls2
(commit 547a8729c903fd8393741cd76fdc054b7030ef5b, BSD-3 license, see LICENSE.md),
installed as the top-level package `PSCalib`. Why: dxtbx's `StreamLCLStreamer` does
`from PSCalib.GeometryAccess import GeometryAccess` (and `PSCalib.SegGeometryStore`), and
psana is not otherwise needed in the DIALS container.

Changes from upstream: imports of `psana.pscalib.geometry.X` became `PSCalib.X`.
Included: GeometryAccess, GeometryObject, SegGeometry, SegGeometryStore, and the
Jungfrau, Epix10ka, Epix100, Cspad2x1 and Matrix segment classes (SegGeometryStore imports
segments lazily; other detector types are not vendored and raise ImportError when requested).
`GeometryAccess` imports `psana.detector.NDArrUtils` only in a `__main__` self-test.
