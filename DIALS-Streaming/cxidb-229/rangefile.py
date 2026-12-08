"""Read-only file-like object over HTTP range requests (for h5py)."""
import io, urllib.request

UA = {"User-Agent": "rangefile/0.1"}

class RangeFile(io.RawIOBase):
    def __init__(self, url, block=1 << 20):
        self.url, self.block, self.pos, self.cache = url, block, 0, {}
        req = urllib.request.Request(url, method="HEAD", headers=UA)
        with urllib.request.urlopen(req) as r:
            self.size = int(r.headers["Content-Length"])
    def readable(self): return True
    def seekable(self): return True
    def tell(self): return self.pos
    def seek(self, off, whence=0):
        self.pos = {0: off, 1: self.pos + off, 2: self.size + off}[whence]
        return self.pos
    def _blk(self, i):
        if i not in self.cache:
            a = i * self.block; b = min(a + self.block, self.size) - 1
            req = urllib.request.Request(self.url, headers={**UA, "Range": f"bytes={a}-{b}"})
            with urllib.request.urlopen(req) as r: self.cache[i] = r.read()
            if len(self.cache) > 256: self.cache.pop(next(iter(self.cache)))
        return self.cache[i]
    def readinto(self, buf):
        n = min(len(buf), self.size - self.pos)
        out = bytearray()
        while len(out) < n:
            i, o = divmod(self.pos + len(out), self.block)
            out += self._blk(i)[o:o + n - len(out)]
        buf[:n] = out
        self.pos += n
        return n
