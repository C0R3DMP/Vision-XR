"""Fetch a slice of EgoHands (Bambach et al., ICCV 2015) without the whole zip.

The lab's URL now redirects to its home page; the Internet Archive holds the
zip (1,332,784,625 bytes) and answers range requests, so the zip's central
directory and only the chosen members are read.

Run: python -I tools/hand_mask/fetch_egohands.py <out dir> [videos] [frames per video]
Writes <out>/<video>/frame_XXXX.jpg and <out>/<video>/polygons.mat.
Use: research evaluation only, not redistributed (the project page asks for
a citation of the paper).
"""
import io
import os
import sys
import urllib.request
import zipfile

URL = "https://web.archive.org/web/20250318231346id_/https://vision.soic.indiana.edu/egohands_files/egohands_data.zip"
BLOCK = 1 << 20


class RangeFile(io.RawIOBase):
    def __init__(self, url):
        self.url = url
        for attempt in range(8):
            try:
                req = urllib.request.Request(url, headers={"Range": "bytes=0-0", "User-Agent": "range-reader"})
                with urllib.request.urlopen(req, timeout=300) as r:
                    self.size = int(r.headers["Content-Range"].split("/")[1])
                break
            except Exception as e:  # noqa: BLE001
                print("retry size", e, file=sys.stderr)
        else:
            raise IOError("no size")
        self.pos = 0
        self.cache = {}

    def seekable(self):
        return True

    def readable(self):
        return True

    def tell(self):
        return self.pos

    def seek(self, off, whence=0):
        self.pos = off if whence == 0 else self.pos + off if whence == 1 else self.size + off
        return self.pos

    def _block(self, i):
        if i not in self.cache:
            a = i * BLOCK
            b = min(self.size, a + BLOCK) - 1
            for attempt in range(10):
                try:
                    req = urllib.request.Request(self.url, headers={"Range": f"bytes={a}-{b}", "User-Agent": "range-reader"})
                    with urllib.request.urlopen(req, timeout=300) as r:
                        data = r.read()
                    if len(data) == b - a + 1:
                        break
                except Exception as e:  # noqa: BLE001
                    print("retry", i, e, file=sys.stderr)
            else:
                raise IOError(f"block {i}")
            if len(self.cache) > 64:
                self.cache.clear()
            self.cache[i] = data
        return self.cache[i]

    def read(self, n=-1):
        if n < 0:
            n = self.size - self.pos
        out = bytearray()
        while n > 0 and self.pos < self.size:
            i, o = divmod(self.pos, BLOCK)
            blk = self._block(i)
            take = blk[o:o + n]
            out += take
            self.pos += len(take)
            n -= len(take)
        return bytes(out)

    def readinto(self, b):
        d = self.read(len(b))
        b[:len(d)] = d
        return len(d)


def main():
    out = sys.argv[1]
    n_videos = int(sys.argv[2]) if len(sys.argv) > 2 else 8
    per = int(sys.argv[3]) if len(sys.argv) > 3 else 50
    z = zipfile.ZipFile(RangeFile(URL))
    names = z.namelist()
    vids = sorted({n.split("/")[-2] for n in names if n.endswith("polygons.mat") and n.count("/") >= 1})
    print(len(names), "members,", len(vids), "labelled videos")
    # Spread over the four activities and the locations (names hold both).
    step = max(1, len(vids) // n_videos)
    chosen = vids[::step][:n_videos]
    for v in chosen:
        d = os.path.join(out, v)
        os.makedirs(d, exist_ok=True)
        members = sorted(n for n in names if n.count("/") >= 1 and n.split("/")[-2] == v)
        frames = [m for m in members if m.endswith(".jpg")]
        pick = frames[:: max(1, len(frames) // per)][:per]
        for m in [n for n in members if n.endswith("polygons.mat")] + pick:
            dst = os.path.join(d, os.path.basename(m))
            if not os.path.exists(dst):
                with open(dst, "wb") as f:
                    f.write(z.read(m))
        print(v, len(pick), "frames")


if __name__ == "__main__":
    main()
