"""Writes android/app/src/test/resources/hand_colour_fixture.json: colour
models and sample points from maskmodel.py for the JVM test HandFeedTest
(the Kotlin port, HandColour, must give the same numbers).

Run: python -I tools/hand_mask/write_colour_fixture.py  (numpy only)
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import maskmodel as mm  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
rng = np.random.default_rng(5)
cases = []
for i in range(16):
    base = np.array([0.75, 0.55, 0.45]) * rng.uniform(0.4, 1.2)
    skin = np.clip(base + rng.normal(0, 0.03, (len(mm.SKIN), 3)), 0, 1)
    if i % 4 == 1:
        skin[:5] = rng.uniform(0, 1, (5, 3))  # outliers (a sleeve, a background pixel)
    if i % 4 == 2:
        room = np.clip(base + rng.normal(0, 0.04, (mm.RING, 3)), 0, 1)  # the room looks like skin
    else:
        room = rng.uniform(0, 1, (mm.RING, 3))
    if i == 7:
        skin[:] = 0.01  # too dark: no model
    thr = [6.0, 9.0, 14.0][i % 3]
    want = mm.colour_model(skin, room, thr=thr)
    cases.append({"skin": skin.ravel().tolist(), "room": room.ravel().tolist(), "thr": thr, "want": list(want)})
points = []
for i in range(4):
    q = rng.uniform(0.2, 1.2, (21, 2))
    w = [1.0, 1.15, 0.9, 1.0][i]
    skin, room = mm.samples(q, w)
    points.append({"q": q.ravel().tolist(), "width": w, "want": np.concatenate([skin, room]).ravel().tolist()})
out = os.path.join(ROOT, "android/app/src/test/resources/hand_colour_fixture.json")
json.dump({"cases": cases, "points": points}, open(out, "w"), indent=0)
print(out, len(cases), "cases")
