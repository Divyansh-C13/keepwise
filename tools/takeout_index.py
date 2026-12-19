"""Read the central directory of every Takeout zip over HTTP range requests (no full download)
and write an index of all members: zip, name, size."""
import io, json, sys, urllib.request, zipfile, concurrent.futures as cf
BASE = "http://127.0.0.1:8765/"

class HTTPRangeFile(io.RawIOBase):
    def __init__(self, url):
        self.url, self.pos = url, 0
        req = urllib.request.Request(url, method="HEAD")
        self.size = int(urllib.request.urlopen(req).headers["Content-Length"])
    def seekable(self): return True
    def readable(self): return True
    def tell(self): return self.pos
    def seek(self, off, whence=0):
        self.pos = off if whence == 0 else self.pos + off if whence == 1 else self.size + off
        return self.pos
    def read(self, n=-1):
        if n < 0: n = self.size - self.pos
        if n == 0 or self.pos >= self.size: return b""
        end = min(self.pos + n, self.size) - 1
        req = urllib.request.Request(self.url, headers={"Range": f"bytes={self.pos}-{end}"})
        data = urllib.request.urlopen(req).read()
        self.pos += len(data)
        return data
    def readinto(self, b):
        d = self.read(len(b)); b[:len(d)] = d; return len(d)

def index(zname):
    f = io.BufferedReader(HTTPRangeFile(BASE + zname), buffer_size=1 << 16)
    with zipfile.ZipFile(f) as z:
        return [{"zip": zname, "name": i.filename, "size": i.file_size} for i in z.infolist() if not i.is_dir()]

if __name__ == "__main__":
    zips = [l.strip() for l in open(sys.argv[1]) if l.strip()]
    out = []
    with cf.ThreadPoolExecutor(8) as ex:
        for rows in ex.map(index, zips):
            out += rows
    json.dump(out, open(sys.argv[2], "w"))
    print(len(out), "members indexed")
