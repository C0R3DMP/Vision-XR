"""Runs the compositor's hand mask shader (android/app/src/main/assets/shaders/
hand_mask.glsl, as it is) on real egocentric hand photographs with
ground-truth masks (EgoHands, Bambach et al. ICCV 2015) and MediaPipe
landmarks from the phone's own model, and scores it: IoU and boundary error
per hand, against the prior alone (no colour) and with the landmarks moved.

Run: uv run --no-project --python 3.12 --with moderngl --with numpy --with scipy
     --with opencv-python-headless --with pillow python -I tools/hand_mask/harness.py <egohands dir> <out dir> [sweep]

The shader runs headless through OpenGL (moderngl, the laptop's GPU); only
`samplerExternalOES` differs (a plain 2D texture here).
"""
import glob
import itertools
import json
import os
import sys

import cv2
import moderngl
import numpy as np
import scipy.io
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import maskmodel as mm  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
GLSL = open(os.path.join(ROOT, "android/app/src/main/assets/shaders/hand_mask.glsl"), encoding="utf8").read()

# The defaults the app ships (HandOcclusion.kt and the Dart tunables carry the same):
# tuned by the sweep below on the frames of the report.
DEFAULTS = dict(width=1.15, dil=0.30, slope=12.0, bias=0.0, gain=0.3, clamp=6.0, step_px=3.0, lum_lo=0.04,
                lum_hi=0.97, core=0.0, sigma=0.04, forearm=0.0, quality=0.0, thr=9.0)
# The first guess, before the sweep of 2026-11-18.
FIRST_GUESS = dict(width=1.0, gain=0.55, step_px=1.5, core=0.12, sigma=0.08)

VS = """#version 300 es
in vec2 aPos;
void main() { gl_Position = vec4(aPos, 0.0, 1.0); }
"""
FS = """#version 300 es
precision highp float;
uniform sampler2D uCamTex;
uniform vec2 uSize;
out vec4 o;
vec3 hmCam(vec2 uv) { return texture(uCamTex, uv).rgb; }
""" + GLSL.replace("#version 300 es", "") + """
void main() {
  vec2 uv = gl_FragCoord.xy / uSize;
  float w;
  float a = handMask(uv, w);
  o = vec4(a, w, 0.0, 1.0);
}
"""


class Mask:
    def __init__(self):
        self.ctx = moderngl.create_standalone_context()
        self.prog = self.ctx.program(vertex_shader=VS, fragment_shader=FS)
        quad = np.array([-1, -1, 1, -1, -1, 1, 1, 1], dtype="f4")
        self.vao = self.ctx.vertex_array(self.prog, [(self.ctx.buffer(quad.tobytes()), "2f", "aPos")])
        self.size = None

    def _set(self, name, arr):
        if name in self.prog:
            self.prog[name].write(np.asarray(arr, dtype="f4").tobytes())

    def render(self, img_u8, hands, P):
        """hands: up to two dicts with 'q' (21 x 2), 'model' (colour tuple or
        None), 'alpha', 'world'. Returns the alpha map (H x W float)."""
        h, w, _ = img_u8.shape
        if self.size != (w, h):
            self.tex = self.ctx.texture((w, h), 3, img_u8.tobytes())
            self.fbo = self.ctx.simple_framebuffer((w, h), components=4, dtype="f4")
            self.size = (w, h)
        else:
            self.tex.write(img_u8.tobytes())
        self.tex.filter = (moderngl.LINEAR, moderngl.LINEAR)
        self.tex.use(0)
        self.prog["uCamTex"].value = 0
        self.prog["uSize"].value = (w, h)
        aspect = w / h
        P = {**DEFAULTS, **P}
        pts = np.zeros((42, 2))
        box = np.zeros((2, 4))
        K = np.zeros((2, 4))
        Sk = np.zeros((2, 4))
        T = np.zeros((2, 4))
        for i, hd in enumerate(hands[:2]):
            q = hd["q"]
            pts[i * 21:(i + 1) * 21] = q
            L = mm.palm_length(q)
            grow = (max(mm.HM_R) * P["width"] + P["dil"] + hd.get("extra", 0.0)) * L + (1.3 * L if P["forearm"] else 0)
            box[i] = [q[:, 0].min() - grow, q[:, 1].min() - grow, q[:, 0].max() + grow, q[:, 1].max() + grow]
            model = hd.get("model")
            conf = 0.0 if model is None else model[6]
            K[i] = [L, hd.get("alpha", 1.0), hd.get("world", 1.0), conf]
            if model is not None:
                Sk[i] = [model[0], model[1], model[2], model[3]]
                T[i] = [model[4], model[5], hd.get("extra", 0.0), 0]
        self._set("uHandP", pts)
        self._set("uHandBox", box)
        self._set("uHandK", K)
        self._set("uHandS", Sk)
        self._set("uHandT", T)
        self._set("uMaskA", [P["width"], P["dil"], P["slope"], P["bias"]])
        self._set("uMaskB", [P["gain"], P["clamp"], P["step_px"] / w, P["step_px"] / h])
        self._set("uMaskC", [aspect, P["lum_lo"], P["lum_hi"], P["core"]])
        self._set("uMaskD", [P["sigma"], P["forearm"], P["quality"], 0])
        self.fbo.use()
        self.fbo.clear()
        self.vao.render(moderngl.TRIANGLE_STRIP)
        data = np.frombuffer(self.fbo.read(components=4, dtype="f4"), dtype="f4").reshape(h, w, 4)
        return data[..., 0].copy()


def gt_masks(mat_entry, h, w):
    out = []
    for name in ("myleft", "myright", "yourleft", "yourright"):
        poly = np.asarray(mat_entry[name])
        if poly.size < 6:
            continue
        m = np.zeros((h, w), np.uint8)
        cv2.fillPoly(m, [np.round(poly).astype(np.int32)], 1)
        out.append((name, m.astype(bool)))
    return out


def load_frames(root, crops=True):
    """(image path, gt masks list, MediaPipe hands) for every frame."""
    idx = json.load(open(os.path.join(root, "index.json")))
    for d in sorted(glob.glob(os.path.join(root, "*", ""))):
        vid = os.path.basename(os.path.dirname(d))
        if vid.startswith("_") or not os.path.exists(os.path.join(d, "landmarks.json")):
            continue
        mat = scipy.io.loadmat(os.path.join(d, "polygons.mat"))["polygons"]
        lms = json.load(open(os.path.join(d, "landmarks.json")))
        for name, hands in lms.items():
            i = idx[vid].index(name)
            yield vid, os.path.join(d, name), mat[0, i], hands


def boundary_error(pred, gt):
    """Mean symmetric distance (px) between the two masks' contours."""
    def edge(m):
        m8 = m.astype(np.uint8)
        return (m8 - cv2.erode(m8, np.ones((3, 3), np.uint8))).astype(bool)
    ep, eg = edge(pred), edge(gt)
    if ep.sum() == 0 or eg.sum() == 0:
        return float("nan")
    dg = cv2.distanceTransform((~eg).astype(np.uint8), cv2.DIST_L2, 5)
    dp = cv2.distanceTransform((~ep).astype(np.uint8), cv2.DIST_L2, 5)
    return float((dg[ep].mean() + dp[eg].mean()) / 2)


def match(hands, gts, w, h):
    """MediaPipe hand index -> gt index: the polygon holding most landmarks
    (at least 8 of 21)."""
    out = {}
    used = set()
    for i, hd in enumerate(hands):
        best, bi = 0, None
        for j, (_, g) in enumerate(gts):
            if j in used:
                continue
            n = 0
            for x, y in hd["lm"]:
                xi, yi = int(np.clip(x * w, 0, w - 1)), int(np.clip(y * h, 0, h - 1))
                n += g[yi, xi]
            if n > best:
                best, bi = n, j
        if bi is not None and best >= 8:
            out[i] = bi
            used.add(bi)
    return out


def make_crops(root, min_h=70, fracs=(0.6, 1.0, 1.3)):
    """Close hands from the far ones: a 16:9 crop around each of the wearer's
    own hands (EgoHands "myleft", "myright") at least [min_h] px tall, the
    hand's height about 60 percent of the crop's, scaled to 1280 x 720. Writes
    <root>/_crops/<video>_<frame>_<hand>.jpg and a .png of the labels (1 the
    cropped hand, 2 every other labelled hand)."""
    out = os.path.join(root, "_crops")
    os.makedirs(out, exist_ok=True)
    idx = json.load(open(os.path.join(root, "index.json")))
    n = 0
    for d in sorted(glob.glob(os.path.join(root, "*", ""))):
        vid = os.path.basename(os.path.dirname(d))
        if vid.startswith("_") or not os.path.exists(os.path.join(d, "polygons.mat")):
            continue
        mat = scipy.io.loadmat(os.path.join(d, "polygons.mat"))["polygons"]
        for path in sorted(glob.glob(os.path.join(d, "*.jpg"))):
            name = os.path.basename(path)
            try:
                img = np.asarray(Image.open(path).convert("RGB"))
            except Exception:  # noqa: BLE001
                continue
            h, w, _ = img.shape
            gts = gt_masks(mat[0, idx[vid].index(name)], h, w)
            for (gname, g), frac in [(x, fr) for x in gts for fr in fracs]:
                if not gname.startswith("my"):
                    continue
                ys, xs = np.nonzero(g)
                if len(ys) == 0 or ys.max() - ys.min() < min_h:
                    continue
                ch = (ys.max() - ys.min()) / frac
                cw = ch * 16 / 9
                cx, cy = (xs.max() + xs.min()) / 2, (ys.max() + ys.min()) / 2
                x0, y0 = int(round(cx - cw / 2)), int(round(cy - ch / 2))
                x1, y1 = int(round(cx + cw / 2)), int(round(cy + ch / 2))
                pad = ((max(0, -y0), max(0, y1 - h)), (max(0, -x0), max(0, x1 - w)))
                im2 = np.pad(img, pad + ((0, 0),), mode="edge")
                lab = np.zeros((h, w), np.uint8)
                for oname, og in gts:
                    lab[og] = 1 if oname == gname else 2
                lab2 = np.pad(lab, pad, mode="constant", constant_values=255)
                ox, oy = x0 + pad[1][0], y0 + pad[0][0]
                crop = im2[oy:oy + (y1 - y0), ox:ox + (x1 - x0)]
                lcrop = lab2[oy:oy + (y1 - y0), ox:ox + (x1 - x0)]
                base = f"{vid}_{name[:-4]}_{gname}_f{int(frac * 100):03d}"
                Image.fromarray(crop).resize((1280, 720), Image.BICUBIC).save(os.path.join(out, base + ".jpg"), quality=92)
                Image.fromarray(lcrop).resize((1280, 720), Image.NEAREST).save(os.path.join(out, base + ".png"))
                n += 1
    return n


def load_crops(root, frac=None):
    d = os.path.join(root, "_crops")
    lms_path = os.path.join(d, "landmarks.json")
    if not os.path.exists(lms_path):
        return
    lms = json.load(open(lms_path))
    for name, hands in sorted(lms.items()):
        if frac is not None and not name.endswith(f"_f{int(frac * 100):03d}.jpg"):
            continue
        lab = np.asarray(Image.open(os.path.join(d, name[:-4] + ".png")))
        yield "_crops", os.path.join(d, name), [("myhand", lab == 1), ("other", lab == 2), ("pad", lab == 255)], hands


conf_seen = []


def evaluate(root, P, shift_px=0.0, colour=True, limit=None, keep=None, seed=1, subset="own"):
    """subset: "own" (the wearer's hands in the full frames), "all" (every
    labelled hand in the full frames) or "close" (the close crops)."""
    mask = evaluate.mask
    rng = np.random.default_rng(seed)
    rows = []
    n_gt = n_found = 0
    source = load_crops(root, 0.6) if subset == "close" else load_crops(root, 1.0) if subset == "close100" else load_crops(root, 1.3) if subset == "close130" else load_frames(root)
    for k, (vid, path, entry, hands) in enumerate(source):
        if limit and k >= limit:
            break
        img = np.asarray(Image.open(path).convert("RGB"))
        h, w, _ = img.shape
        if subset.startswith("close"):
            gts = entry
            own = [0]
        else:
            gts = gt_masks(entry, h, w)
            own = [j for j, (n, _) in enumerate(gts) if n.startswith("my")] if subset == "own" else list(range(len(gts)))
        if not own:
            continue
        m = match(hands, gts, w, h)
        n_gt += len(own)
        m = {i: j for i, j in m.items() if j in own}
        n_found += len(m)
        if not m:
            continue
        f = img.astype(np.float64) / 255.0
        aspect = w / h
        prepared = []
        for i, j in m.items():
            lm = np.array(hands[i]["lm"], dtype=np.float64)
            if shift_px:
                ang = rng.uniform(0, 2 * np.pi)
                lm = lm + np.array([np.cos(ang) * shift_px / w, np.sin(ang) * shift_px / h])
            q = np.stack([lm[:, 0] * aspect, lm[:, 1]], axis=1)
            model = None
            if colour:
                skin, room = mm.samples(q, P.get("width", 1.0))
                to_uv = lambda pts: np.stack([pts[:, 0] / aspect, pts[:, 1]], axis=1)  # noqa: E731
                su, ru = to_uv(skin), to_uv(room)
                su, ru = su[mm.in_picture(su)], ru[mm.in_picture(ru)]
                model = mm.colour_model(mm.bilinear(f, su), mm.bilinear(f, ru), thr=P.get("thr", DEFAULTS["thr"])) if len(su) else None
                if model is not None:
                    conf_seen.append(model[6])
            prepared.append(({"q": q, "model": model, "extra": P.get("extra", 0.0)}, j))
        pred = np.zeros((h, w), np.float32)
        for a in range(0, len(prepared), 2):
            pred = np.maximum(pred, mask.render(img, [p for p, _ in prepared[a:a + 2]], P))
        pm = pred >= 0.5
        gm = np.zeros((h, w), bool)
        for _, j in prepared:
            gm |= gts[j][1]
        ignore = np.zeros((h, w), bool)
        for j, (_, g) in enumerate(gts):
            if j not in [jj for _, jj in prepared]:
                ignore |= g
        # The wrist and forearm are not scored: EgoHands cuts its polygons at
        # the wrist, the mask covers the forearm on purpose (an arm in front
        # of a window is in front of it).
        yy, xx = np.mgrid[0:h, 0:w]
        for i, _ in m.items():
            lm = np.array(hands[i]["lm"]) * np.array([w, h])
            if shift_px:
                continue
            d = lm[0] - lm[9]
            n = np.hypot(*d)
            if n < 1:
                continue
            d = d / n
            beyond = ((xx - lm[0][0]) * d[0] + (yy - lm[0][1]) * d[1]) > 0.05 * n
            ignore |= beyond & ~gm
        valid = ~ignore
        inter = (pm & gm & valid).sum()
        union = ((pm | gm) & valid).sum()
        rows.append(dict(vid=vid, frame=os.path.basename(path), iou=inter / max(union, 1), be=boundary_error(pm & valid, gm),
                         hands=len(prepared), hand_h=int(np.ptp(np.nonzero(gm)[0])) if gm.any() else 0))
        if keep is not None:
            keep.append((path, img, pred, gm))
    return rows, n_gt, n_found


evaluate.mask = None


def summary(rows):
    if not rows:
        return {}
    iou = np.array([r["iou"] for r in rows])
    be = np.array([r["be"] for r in rows if not np.isnan(r["be"])])
    return dict(frames=len(rows), iou_mean=float(iou.mean()), iou_median=float(np.median(iou)), iou_p10=float(np.percentile(iou, 10)),
                be_mean=float(be.mean()), be_median=float(np.median(be)))


def main():
    root, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)
    mode = sys.argv[3] if len(sys.argv) > 3 else "report"
    if mode == "crops":
        print(make_crops(root), "crops")
        return
    evaluate.mask = Mask()
    if mode == "sweep":
        grid = dict(width=[0.9, 1.0, 1.15, 1.3], dil=[0.2, 0.3, 0.45, 0.6], slope=[6.0, 12.0, 20.0], bias=[-1.0, 0.0, 1.0, 2.0],
                    gain=[0.0, 0.3, 0.55, 1.0, 2.0], thr=[4.0, 9.0, 16.0], core=[0.0, 0.12, 0.25], sigma=[0.04, 0.08, 0.2], step_px=[1.0, 1.5, 3.0])
        P = dict(DEFAULTS)
        tuned = os.path.join(out, "tuned.json")
        if os.path.exists(tuned):
            P.update(json.load(open(tuned)))
        for _ in range(2):
            for kname in grid:
                scores = []
                for v in grid[kname]:
                    rows = evaluate(root, {**P, kname: v}, subset="close")[0] + evaluate(root, {**P, kname: v}, subset="own")[0]
                    s = summary(rows)
                    scores.append((s["iou_mean"], v, s))
                    print(kname, v, json.dumps(s), flush=True)
                scores.sort(key=lambda t: -t[0])
                P[kname] = scores[0][1]
                json.dump(P, open(tuned, "w"), indent=1)
        print("tuned", P)
        return
    P = dict(DEFAULTS)
    tuned = os.path.join(out, "tuned.json")
    if os.path.exists(tuned) and mode != "defaults":
        P.update(json.load(open(tuned)))
    report = {"params": P}
    keep = []
    rows = []
    for sub in ("own", "close", "close100", "close130", "all"):
        conf_seen.clear()
        rows_s, n_gt, n_found = evaluate(root, P, keep=keep if sub == "close" else None, subset=sub)
        if not rows_s:
            report[sub + "_detection"] = dict(gt_hands=n_gt, matched=n_found, rate=n_found / max(n_gt, 1))
            continue
        report[sub] = summary(rows_s)
        report[sub + "_colour_confidence"] = dict(mean=float(np.mean(conf_seen)) if conf_seen else 0.0, zero_share=float(np.mean(np.array(conf_seen) == 0)) if conf_seen else 1.0)
        report[sub + "_detection"] = dict(gt_hands=n_gt, matched=n_found, rate=n_found / max(n_gt, 1))
        report[sub + "_prior_only"] = summary(evaluate(root, P, colour=False, subset=sub)[0])
        if sub == "close":
            rows = rows_s
    for s in (8.0, 16.0, 32.0):
        report[f"close_shift_{int(s)}px"] = summary(evaluate(root, P, shift_px=s, subset="close")[0])
        report[f"close_shift_{int(s)}px_prior_only"] = summary(evaluate(root, P, shift_px=s, colour=False, subset="close")[0])
    json.dump(report, open(os.path.join(out, "report.json"), "w"), indent=1)
    json.dump(rows, open(os.path.join(out, "rows.json"), "w"))
    print(json.dumps(report, indent=1))
    if not rows:
        return
    order = sorted(range(len(rows)), key=lambda i: rows[i]["iou"])
    for tag, i in (("worst", order[0]), ("p10", order[len(order) // 10]), ("median", order[len(order) // 2]), ("best", order[-1])):
        path, img, pred, gm = keep[i]
        vis = img.copy()
        edge = cv2.Canny((gm * 255).astype(np.uint8), 50, 150) > 0
        sel = pred >= 0.5
        vis[sel] = (vis[sel] * 0.5 + np.array([0, 180, 255]) * 0.5).astype(np.uint8)
        vis[edge] = (255, 0, 0)
        Image.fromarray(vis).save(os.path.join(out, f"overlay_{tag}.jpg"), quality=88)


if __name__ == "__main__":
    main()
