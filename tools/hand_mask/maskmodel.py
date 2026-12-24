"""The CPU half of the hand mask, line for line as HandOcclusion.kt does it:
the sample points (skin inside the hand, room around it), the colour model's
robust statistics, the uniforms the shader takes. The GPU half is the shader
android/app/src/main/assets/shaders/hand_mask.glsl itself, which the harness
runs as it is. test/hands/... and the JVM test HandColourTest check the
Kotlin port against fixtures this file writes.
"""
import math

import numpy as np

# Skin samples: (landmark a, landmark b, t) on a to b, inside the hand away
# from its edges (palm interior, the middle of the proximal and middle
# phalanges, the thumb's base); no fingertips.
SKIN = [
    (0, 9, 0.30), (0, 9, 0.55), (0, 9, 0.80), (0, 5, 0.45), (0, 5, 0.70), (0, 13, 0.45),
    (0, 13, 0.70), (0, 17, 0.50), (5, 17, 0.50), (5, 13, 0.50), (1, 5, 0.50), (2, 5, 0.50),
    (5, 6, 0.50), (9, 10, 0.50), (13, 14, 0.50), (17, 18, 0.50),
    (6, 7, 0.50), (10, 11, 0.50), (14, 15, 0.50), (18, 19, 0.50),
    (2, 3, 0.50), (1, 2, 0.60), (7, 8, 0.35), (11, 12, 0.35),
]
RING = 16

# The shader's joint radii (palm lengths), for the room samples' check.
HM_R = [0.30, 0.16, 0.13, 0.115, 0.100, 0.110, 0.100, 0.090, 0.080, 0.110, 0.100, 0.090, 0.080,
        0.105, 0.095, 0.085, 0.075, 0.095, 0.085, 0.075, 0.068]
BONES = [(0, 1), (1, 2), (2, 3), (3, 4), (5, 6), (6, 7), (7, 8), (9, 10), (10, 11), (11, 12),
         (13, 14), (14, 15), (15, 16), (17, 18), (18, 19), (19, 20), (0, 5), (5, 9), (9, 13), (13, 17), (0, 17)]


def palm_length(q):
    return float(np.hypot(*(q[0] - q[9])))


def samples(q, width=1.0):
    """Skin and room sample points in q space for one hand (21 x 2 array)."""
    skin = [q[a] + (q[b] - q[a]) * t for a, b, t in SKIN]
    c = (q[0] + q[5] + q[9] + q[13] + q[17]) / 5
    reach = max(float(np.hypot(*(p - c))) for p in q)
    L = palm_length(q)
    room = []
    for i in range(RING):
        ang = 2 * math.pi * (i + 0.5) / RING
        room.append(c + np.array([math.cos(ang), math.sin(ang)]) * (reach + 0.45 * L * width))
    return np.array(skin), np.array(room)


def yc(rgb):
    """Luminance and the chroma over the luminance (the shader's hmYC)."""
    rgb = np.asarray(rgb, dtype=np.float64)
    y = rgb[..., 0] * 0.299 + rgb[..., 1] * 0.587 + rgb[..., 2] * 0.114
    n = 1.0 / (y + 0.06)
    return np.stack([y, (rgb[..., 2] - y) * 0.564 * n, (rgb[..., 0] - y) * 0.713 * n], axis=-1)


def colour_model(skin_rgb, room_rgb, lum_lo=0.04, lum_hi=0.97, thr=9.0, min_sd=0.02):
    """The skin model from the sampled colours (0..1 RGB): mean chroma, the
    inverse covariance, the threshold and the confidence. Robust: samples
    outside the luminance band are dropped, then those beyond 3 MADs of the
    median on either chroma axis; at least 8 must stay. The room samples
    set the confidence: when the room's typical colour lies inside the skin
    model, colour cannot tell them apart and the mask keeps to the prior.
    Returns (mb, mr, ibb, ibr, irr, thr, conf)."""
    skin_rgb = np.asarray(skin_rgb, dtype=np.float64).reshape(-1, 3)
    room_rgb = np.asarray(room_rgb, dtype=np.float64).reshape(-1, 3)
    s = yc(skin_rgb)
    s = s[(s[:, 0] >= lum_lo) & (s[:, 0] <= lum_hi)]
    if len(s) < 8:
        return (0.0, 0.0, 0.0, 0.0, 0.0, thr, 0.0)
    med = np.median(s[:, 1:], axis=0)
    mad = np.median(np.abs(s[:, 1:] - med), axis=0) * 1.4826
    lim = np.maximum(3 * mad, 0.02)
    keep = np.all(np.abs(s[:, 1:] - med) <= lim, axis=1)
    k = s[keep, 1:]
    if len(k) < 8:
        return (0.0, 0.0, 0.0, 0.0, 0.0, thr, 0.0)
    m = k.mean(axis=0)
    d = k - m
    cov = d.T @ d / len(k)
    cov[0, 0] += min_sd * min_sd
    cov[1, 1] += min_sd * min_sd
    det = cov[0, 0] * cov[1, 1] - cov[0, 1] * cov[1, 0]
    inv = np.array([[cov[1, 1], -cov[0, 1]], [-cov[1, 0], cov[0, 0]]]) / det
    conf = len(k) / len(skin_rgb)
    r = yc(room_rgb)
    r = r[(r[:, 0] >= lum_lo) & (r[:, 0] <= lum_hi)]
    if len(r) >= 4:
        dr = r[:, 1:] - m
        m2 = np.einsum('ni,ij,nj->n', dr, inv, dr)
        sep = float(np.median(m2))
        # The room's median at the skin's threshold or nearer: no colour.
        conf *= min(1.0, max(0.0, (sep - 0.5 * thr) / (1.5 * thr)))
        thr = min(thr, 0.5 * sep) if sep > 2.0 else thr
    return (float(m[0]), float(m[1]), float(inv[0, 0]), float(inv[0, 1]), float(inv[1, 1]), float(thr), float(conf))


def in_picture(pts_uv):
    """Sample points inside the picture, 1 percent in from its edges (a hand
    larger than the picture puts some off it; they would read the edge)."""
    pts_uv = np.asarray(pts_uv)
    return (pts_uv[:, 0] >= 0.01) & (pts_uv[:, 0] <= 0.99) & (pts_uv[:, 1] >= 0.01) & (pts_uv[:, 1] <= 0.99)


def bilinear(img, pts_uv):
    """img: H x W x 3 float 0..1; pts in uv (0..1): bilinear samples, as the
    GPU's linear filter reads them (texel centres at (i + 0.5) / W)."""
    h, w, _ = img.shape
    out = []
    for u, v in pts_uv:
        x = min(max(u * w - 0.5, 0), w - 1.001)
        y = min(max(v * h - 0.5, 0), h - 1.001)
        x0, y0 = int(x), int(y)
        fx, fy = x - x0, y - y0
        a = img[y0, x0] * (1 - fx) + img[y0, x0 + 1] * fx
        b = img[y0 + 1, x0] * (1 - fx) + img[y0 + 1, x0 + 1] * fx
        out.append(a * (1 - fy) + b * fy)
    return np.array(out)
