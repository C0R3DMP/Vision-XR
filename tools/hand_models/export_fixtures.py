"""Parity fixtures for the hand models in the app.

Writes, from the release's own codecs (releases/hands-20261118/codecs) and models, what the Kotlin ports must
reproduce: the pinch features at 30 Hz (also from 15 and 10 Hz input resampled to 30 Hz, the way pinch_v4.py
interpolates), the pinch TCN's probability and presses, the mask crop with its landmark prior and the mask logits,
the detector's letterbox and boxes, and the landmark crops and points of lm-mp2 and lm-r2.

The pictures are synthetic (a hand drawn from real landmark positions over a textured background): no real hand
image goes into the repo.

python tools/hand_models/export_fixtures.py --release <releases/hands-20261118> --h2o <h2o_test.npz> \
    --out android/app/src/test/fixtures/handmodels
"""
import argparse, json, os, sys
import numpy as np, cv2, onnxruntime as ort

ap = argparse.ArgumentParser()
ap.add_argument("--release", required=True)
ap.add_argument("--h2o", required=True)
ap.add_argument("--out", required=True)
a = ap.parse_args()
sys.path.insert(0, os.path.join(a.release, "codecs"))
import pinch_features as PF  # noqa: E402
import landmarks as LM  # noqa: E402
import prior as PR  # noqa: E402
import detector as DT  # noqa: E402

os.makedirs(a.out, exist_ok=True)
R = a.release


def sess(rel):
    so = ort.SessionOptions(); so.intra_op_num_threads = 1
    return ort.InferenceSession(os.path.join(R, rel), so, providers=["CPUExecutionProvider"])


def r5(x, n=5):
    return np.round(np.asarray(x, np.float64), n).tolist()


def wbin(name, arr):
    np.ascontiguousarray(arr, dtype="<f4").tofile(os.path.join(a.out, name))


summary = {}

# ------------------------------------------------------------------ pinch
z = np.load(a.h2o)
A = {f: z[f] for f in z.files}
names = A.pop("names"); A.pop("side", None); A.pop("fps", None)
order = np.argsort(A["seq"], kind="stable"); sq = A["seq"][order]
bounds = np.flatnonzero(np.r_[True, np.diff(sq) != 0, True])


def runs_ok(ok, n):
    """Start indices of contiguous runs of n ok frames."""
    out, s = [], None
    for i, v in enumerate(ok):
        if v and s is None:
            s = i
        if (not v or i == len(ok) - 1) and s is not None:
            e = i + 1 if v else i
            if e - s >= n:
                out.append(s)
            s = None
    return out


def grid(t):
    """The 30 Hz grid from the first measurement to the last (what the app's resampler emits)."""
    dt = 1000.0 / 30.0
    k = int(np.floor((t[-1] - t[0]) / dt + 1e-9))
    return t[0] + np.arange(k + 1) * dt


def interp(tg, t, P):
    T, J, C = P.shape
    flat = P.reshape(T, J * C).astype(np.float64)
    return np.stack([np.interp(tg, t, flat[:, k]) for k in range(J * C)], 1).reshape(len(tg), J, C)


models = {"v2": ("pinch/pinch_tcn_fp32.onnx", "pinch/norm.npz", "pinch/threshold.json"),
          "v4": ("pinch/pinch_tcn_lmr2_fp32.onnx", "pinch/norm_lmr2.npz", "pinch/threshold_lmr2.json")}
pinch_sess = {k: sess(v[0]) for k, v in models.items()}
norms = {k: np.load(os.path.join(R, v[1])) for k, v in models.items()}
ths = {k: json.load(open(os.path.join(R, v[2]))) for k, v in models.items()}

seqs = []
picked = 0
for b0, b1 in zip(bounds[:-1], bounds[1:]):
    idx = order[b0:b1]
    ok = A["mp_ok"][idx]
    # sequences with a contact in them (the presses are exercised), 150 frames
    gt = A["gt_j"][idx].astype(np.float64)
    _, lab = PF.gt_contact(np.nan_to_num(gt))
    for s in runs_ok(ok, 150):
        if not (lab[s:s + 150] == 1).any():
            continue
        j = idx[s:s + 150]
        seqs.append(dict(name=str(names[sq[b0]]), t=A["t"][j].astype(np.float64), P2=A["mp_img"][j].astype(np.float64),
                         P3=A["mp_world"][j].astype(np.float64)))
        picked += 1
        break
    if picked >= 3:
        break

out = {"img_wh": [640, 480], "models": {k: {"on": ths[k]["on"], "off": ths[k]["off"]} for k in models}, "norm": {}, "cases": []}
for k in models:
    out["norm"][k] = {"mu": r5(norms[k]["mu"], 7), "sd": r5(norms[k]["sd"], 7)}
for si, s in enumerate(seqs):
    for step, tag in ((1, "30hz"), (2, "15hz"), (3, "10hz")):
        sel = np.arange(0, len(s["t"]), step)
        # Rounded as written to the fixture, then everything is computed from the rounded values.
        t = np.round(s["t"][sel] - s["t"][0], 3)
        P2, P3 = np.round(s["P2"][sel], 4), np.round(s["P3"][sel], 6)
        tg = grid(t)
        G2, G3 = interp(tg, t, P2), interp(tg, t, P3)
        F = PF.features(G2, G3, np.ones(len(tg), bool), img_wh=(640, 480))
        case = {"name": f"{s['name']}#{si}_{tag}", "t": r5(t, 3), "P2": r5(P2.reshape(len(t), -1), 4), "P3": r5(P3.reshape(len(t), -1), 6),
                "grid_t": r5(tg, 3), "F": r5(F, 5) if step == 1 or si == 0 else None}
        for mk in models:
            x = ((F - norms[mk]["mu"]) / norms[mk]["sd"]).astype(np.float32)[None]
            lg = pinch_sess[mk].run(None, {"features": x})[0][0]
            p = 1 / (1 + np.exp(-lg[:, 0].astype(np.float64)))
            pr = PF.prob_presses(p, np.ones(len(p), bool), tg, ths[mk]["on"], ths[mk]["off"])
            case[f"p_{mk}"] = r5(p, 6)
            case[f"press_{mk}"] = np.flatnonzero(pr).tolist()
        out["cases"].append(case)
json.dump(out, open(os.path.join(a.out, "pinch_fixture.json"), "w"))
summary["pinch"] = {"cases": len(out["cases"]), "grid_rows": sum(len(c["grid_t"]) for c in out["cases"]),
                    "presses_v2": sum(len(c["press_v2"]) for c in out["cases"])}

# ------------------------------------------------------------------ a synthetic picture with a hand
rng = np.random.default_rng(7)
H, W = 480, 640
yy, xx = np.mgrid[0:H, 0:W]
bg = np.stack([60 + 80 * xx / W, 90 + 40 * yy / H, 120 + 30 * np.sin(xx / 37.0)], -1)
bg += rng.normal(0, 6, bg.shape)
img = np.clip(bg, 0, 255).astype(np.uint8)  # BGR
# a real hand's landmarks (first sequence, a frame with the fingers open), scaled up toward the camera
kp = seqs[0]["P2"][10].copy()
c = kp.mean(0); kp = (kp - c) * 1.6 + np.array([330.0, 250.0])
skin = (120, 150, 205)  # BGR
hs = np.linalg.norm(kp[0] - kp[9])
for a_, b_ in PR.BONES:
    cv2.line(img, tuple(np.round(kp[a_]).astype(int)), tuple(np.round(kp[b_]).astype(int)), skin, max(3, int(0.28 * hs)))
cv2.fillPoly(img, [np.round(kp[[0, 1, 5, 9, 13, 17]]).astype(np.int32)], skin)
img = cv2.GaussianBlur(img, (3, 3), 0)
cv2.imwrite(os.path.join(a.out, "hand_640x480.png"), img)

# ------------------------------------------------------------------ mask
mask = {"kp": r5(kp, 4), "scale": 1.6}
x, M = PR.mask_input(img, kp, scale=1.6)
wbin("mask_input.bin", x[0])
mask["M"] = r5(M, 7)
for tag, rel in (("v2", "mask/hand_mask_small_fp32.onnx"), ("v1", "mask/hand_mask_int8.onnx")):
    lg = sess(rel).run(None, {"crop_prior": x})[0][0]
    wbin(f"mask_logits_{tag}.bin", lg)
    mask[f"hand_px_{tag}"] = int((lg > 0).sum())
json.dump(mask, open(os.path.join(a.out, "mask_fixture.json"), "w"))
summary["mask"] = {k: v for k, v in mask.items() if k.startswith("hand_px")}

# ------------------------------------------------------------------ detector
det = {}
xd, kd = DT.preprocess(img)
h_, w_ = img.shape[:2]
r = cv2.resize(img, (int(round(w_ * kd)), int(round(h_ * kd))), interpolation=cv2.INTER_AREA)
lb = np.full((DT.SZ, DT.SZ, 3), 114, np.uint8); lb[: r.shape[0], : r.shape[1]] = r
cv2.imwrite(os.path.join(a.out, "det_letterbox.png"), lb)
cls, reg = sess("detector/hand_detector_fp32.onnx").run(None, {"input": xd})
wbin("det_cls.bin", cls[0]); wbin("det_reg.bin", reg[0])
det["k"] = float(kd)
for th in (0.5, 0.05):
    b, s_ = DT.decode(cls, reg, kd, th)
    det[f"boxes_{th}"] = r5(b, 3); det[f"scores_{th}"] = r5(s_, 5)
json.dump(det, open(os.path.join(a.out, "det_fixture.json"), "w"))
summary["det"] = {"boxes_0.5": len(det["boxes_0.5"]), "boxes_0.05": len(det["boxes_0.05"])}

# ------------------------------------------------------------------ landmarks
lm = {}
cen, side = LM.region_from_landmarks(kp, 1.25)
lm["centre"] = r5(cen, 4); lm["side"] = float(side)
# lm-mp2: 224, RGB 0..1, the same box x 1.25 (eval_lm.py MPStudent)
k = 224 / side
M2 = np.array([[k, 0, 112 - k * cen[0]], [0, k, 112 - k * cen[1]]], np.float32)
crop2 = cv2.warpAffine(img, M2, (224, 224), flags=cv2.INTER_LINEAR, borderValue=(0, 0, 0))
cv2.imwrite(os.path.join(a.out, "lm_mp2_crop.png"), crop2)
x2 = (cv2.cvtColor(crop2, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0).transpose(2, 0, 1)[None]
o = sess("landmarks/hand_landmarks_small_fp32.onnx").run(None, {"input_1": x2})
pts = o[0].reshape(21, 3)
Mi = cv2.invertAffineTransform(M2)
img_pts = pts[:, :2] @ Mi[:, :2].T + Mi[:, 2]
lm["mp2"] = {"M": r5(M2, 7), "out_landmarks": r5(pts, 4), "presence": float(np.ravel(o[1])[0]), "handedness": float(np.ravel(o[2])[0]),
             "image_pts": r5(img_pts, 3)}
# lm-r2: 256, mean/std, simcc (codecs/landmarks.py)
xr, Mr = LM.preprocess(img, cen, side, 256)
crop_r = cv2.warpAffine(img, Mr, (256, 256), flags=cv2.INTER_LINEAR, borderValue=(0, 0, 0))
cv2.imwrite(os.path.join(a.out, "lm_r2_crop.png"), crop_r)
outs = {}
for tag, rel in (("fp32", "landmarks/hand_landmarks_fp32.onnx"), ("int8", "landmarks/hand_landmarks_int8.onnx")):
    o = sess(rel).run(None, {"input": xr})
    d = LM.decode(o, Mr)
    if tag == "int8":
        wbin("lm_r2_simcc_x.bin", o[0][0]); wbin("lm_r2_simcc_y.bin", o[1][0])
        lm["r2_raw_int8"] = {"depth": r5(o[2][0], 5), "presence": float(np.ravel(o[3])[0]), "handedness": float(np.ravel(o[4])[0])}
    outs[tag] = {"image_pts": r5(d["landmarks"], 3), "depth_m": r5(d["depth_m"], 5), "presence": d["presence"], "right": d["right"]}
    fx = fy = 490.0
    outs[tag]["hand_3d"] = r5(LM.hand_3d(d["landmarks"], d["depth_m"], fx, fy, 320.0, 240.0), 5)
lm["r2"] = outs
lm["r2_M"] = r5(Mr, 7)
json.dump(lm, open(os.path.join(a.out, "lm_fixture.json"), "w"))
summary["lm"] = {"mp2_presence": lm["mp2"]["presence"], "r2_presence": outs["fp32"]["presence"],
                 "r2_int8_vs_fp32_px": float(np.abs(np.array(outs["int8"]["image_pts"]) - np.array(outs["fp32"]["image_pts"])).mean())}

json.dump(summary, open(os.path.join(a.out, "summary.json"), "w"), indent=1)
print(json.dumps(summary, indent=1))
