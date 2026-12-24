# Run: uv run --no-project --python 3.12 --with mediapipe==0.10.21 --with pillow --with numpy python -I tools/close_hands/measure_pad.py <hand_landmarker.task> <dir of .jpg hand photos> <out.json>
# Photos used on 2026-11-16: the MediaPipe sample images (storage.googleapis.com/mediapipe-assets and mediapipe-tasks).
"""Close hands and the padded model input, measured on the laptop CPU.

For each sample photo the hand is found at full size, then views like a
close hand are cut around it (4:3, 640 x 480): the hand's height is F of the
view's height (F over 1 cuts it), centred or pushed toward the bottom edge
(the wrist cut, as when the hand is held low and near). Each view goes
through MediaPipe's HandLandmarker in IMAGE mode (the palm detector every
time, the acquisition case) as it is and padded with black on every side.
"""
import json
import sys
import numpy as np
import mediapipe as mp
from mediapipe.tasks import python as mpt
from mediapipe.tasks.python import vision
from PIL import Image

model, img_dir, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
import glob, os

def landmarker(det, pres):
    opts = vision.HandLandmarkerOptions(
        base_options=mpt.BaseOptions(model_asset_path=model),
        running_mode=vision.RunningMode.IMAGE,
        num_hands=1,
        min_hand_detection_confidence=det,
        min_hand_presence_confidence=pres,
    )
    return vision.HandLandmarker.create_from_options(opts)

full = landmarker(0.5, 0.5)
configs = {"0.5/0.5": landmarker(0.5, 0.5), "0.4/0.35": landmarker(0.4, 0.35)}

def detect(lm, arr):
    r = lm.detect(mp.Image(image_format=mp.ImageFormat.SRGB, data=np.ascontiguousarray(arr)))
    return len(r.hand_landmarks) > 0

def pad(arr, p):
    h, w, _ = arr.shape
    out = np.zeros((int(round(h * (1 + 2 * p))), int(round(w * (1 + 2 * p))), 3), dtype=np.uint8)
    t, l = int(round(h * p)), int(round(w * p))
    out[t:t + h, l:l + w] = arr
    return out

fractions = [0.4, 0.6, 0.8, 1.0, 1.2, 1.4]
shifts = [0.0, 0.3]
pads = [0.0, 0.25, 0.4]
rows = []
for path in sorted(glob.glob(os.path.join(img_dir, "*.jpg"))):
    im = np.asarray(Image.open(path).convert("RGB"))
    H, W, _ = im.shape
    r = full.detect(mp.Image(image_format=mp.ImageFormat.SRGB, data=np.ascontiguousarray(im)))
    if not r.hand_landmarks:
        continue
    xs = [p.x * W for p in r.hand_landmarks[0]]
    ys = [p.y * H for p in r.hand_landmarks[0]]
    cx, cy = (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2
    hh = max(max(ys) - min(ys), (max(xs) - min(xs)) * 0.75)
    for f in fractions:
        for s in shifts:
            vh = hh / f
            vw = vh * 4 / 3
            # Pushed toward the bottom: the view's centre moves up, the wrist leaves it.
            vcx, vcy = cx, cy - s * vh
            x0, y0 = vcx - vw / 2, vcy - vh / 2
            # Outside the photo is grey (a wall), not black: only the pad is black.
            canvas = Image.new("RGB", (int(vw), int(vh)), (128, 128, 128))
            canvas.paste(Image.fromarray(im), (int(-x0), int(-y0)))
            view = np.asarray(canvas.resize((640, 480), Image.BILINEAR))
            for name, lm in configs.items():
                for p in pads:
                    ok = detect(lm, pad(view, p) if p > 0 else view)
                    rows.append({"image": os.path.basename(path), "fraction": f, "shift": s, "conf": name, "pad": p, "found": ok})

json.dump(rows, open(out_path, "w"), indent=1)
# Summary: found share by fraction, per conf and pad.
summary = {}
for r in rows:
    k = (r["fraction"], r["conf"], r["pad"])
    a = summary.setdefault(k, [0, 0])
    a[0] += r["found"]
    a[1] += 1
images = len({r["image"] for r in rows})
print(f"{images} images with a hand, views per cell = {len(shifts) * images}")
print("hand height / view | conf | pad 0 | pad 0.25 | pad 0.4")
for f in fractions:
    for name in configs:
        cells = [summary[(f, name, p)] for p in pads]
        print(f"{f:>4} | {name:>8} | " + " | ".join(f"{a}/{n}" for a, n in cells))
