"""Writes <out>/index.json: every labelled video's frame names in order (the
order of the entries of its polygons.mat), read from the archived zip's
central directory only (see fetch_egohands.py)."""
import json
import os
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fetch_egohands import URL, RangeFile  # noqa: E402

z = zipfile.ZipFile(RangeFile(URL))
idx = {}
for n in z.namelist():
    parts = n.split("/")
    if len(parts) >= 2 and n.endswith(".jpg"):
        idx.setdefault(parts[-2], []).append(parts[-1])
for v in idx:
    idx[v].sort()
json.dump(idx, open(os.path.join(sys.argv[1], "index.json"), "w"), indent=0)
print(len(idx), "videos")
