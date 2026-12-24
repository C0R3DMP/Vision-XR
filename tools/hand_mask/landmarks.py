"""MediaPipe hand landmarks on the harness frames, on the laptop CPU, with the
phone's own model (android/app/src/main/assets/hand_landmarker.task).

Run: uv run --no-project --python 3.12 --with mediapipe==0.10.21 --with numpy --with pillow
     python -I tools/hand_mask/landmarks.py <model.task> <egohands dir> [crops]
Writes <video>/landmarks.json: {frame: [{"lm": [[x, y], ...21], "score": s, "label": l}]}
(normalised image coordinates). With "crops" it also runs on <dir>/_crops/*.jpg.
"""
import glob
import json
import os
import sys

import mediapipe as mp
import numpy as np
from mediapipe.tasks import python as mpt
from mediapipe.tasks.python import vision
from PIL import Image

model, root = sys.argv[1], sys.argv[2]
opts = vision.HandLandmarkerOptions(
    base_options=mpt.BaseOptions(model_asset_path=model),
    running_mode=vision.RunningMode.IMAGE,
    num_hands=4,
    min_hand_detection_confidence=0.4,
    min_hand_presence_confidence=0.4,
)
lmk = vision.HandLandmarker.create_from_options(opts)


def run(paths, out):
    res = {}
    if os.path.exists(out):
        res = json.load(open(out))
    for p in paths:
        name = os.path.basename(p)
        if name in res:
            continue
        try:
            im = np.asarray(Image.open(p).convert("RGB"))
        except Exception:  # noqa: BLE001  (a file still being written)
            continue
        r = lmk.detect(mp.Image(image_format=mp.ImageFormat.SRGB, data=np.ascontiguousarray(im)))
        hands = []
        for i, h in enumerate(r.hand_landmarks):
            c = r.handedness[i][0] if i < len(r.handedness) and r.handedness[i] else None
            hands.append({"lm": [[q.x, q.y] for q in h], "score": c.score if c else 0, "label": c.category_name if c else "?"})
        res[name] = hands
    json.dump(res, open(out, "w"))
    return res


for d in sorted(glob.glob(os.path.join(root, "*", ""))):
    if os.path.basename(os.path.dirname(d)) == "_crops":
        continue
    jpgs = sorted(glob.glob(os.path.join(d, "*.jpg")))
    if jpgs:
        r = run(jpgs, os.path.join(d, "landmarks.json"))
        print(os.path.basename(os.path.dirname(d)), len(r), "frames,", sum(len(v) for v in r.values()), "hands")
if len(sys.argv) > 3 and sys.argv[3] == "crops":
    jpgs = sorted(glob.glob(os.path.join(root, "_crops", "*.jpg")))
    r = run(jpgs, os.path.join(root, "_crops", "landmarks.json"))
    print("crops", len(r), "frames,", sum(len(v) for v in r.values()), "hands")
