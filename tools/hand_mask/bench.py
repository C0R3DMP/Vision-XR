"""GPU cost of the hand mask on the laptop: the shader (as it is) over one eye
of the S22 Ultra's eye buffer (1544 x 1440) with a 1920 x 1080 camera picture,
a close hand covering a large part of it, against the same
pass with no hand (the mask's early exit). Timed with GL timer queries.

Then the compositor's path: the mask computed
once per camera or hand frame in the camera picture at a half and a quarter of
its resolution, scissored to the hand's box (hand_mask.glsl's handAlpha), and
each eye pixel taking it through hand_mask_up.glsl (edge-aware upsample).
Reports each pass's time, the pixels shaded, and how far the upsampled alpha
is from the full-resolution one (IoU at 0.5 and mean difference).

Run: uv run --no-project --python 3.12 --with moderngl --with numpy --with pillow
     python -I tools/hand_mask/bench.py <picture.jpg> <picture.json> [tuned.json]
"""
import json
import os
import sys

import moderngl
import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import maskmodel as mm  # noqa: E402
from harness import DEFAULTS, GLSL, ROOT, VS  # noqa: E402

UP_GLSL = open(os.path.join(ROOT, "android/app/src/main/assets/shaders/hand_mask_up.glsl"), encoding="utf8").read()

FS = """#version 300 es
precision highp float;
uniform sampler2D uCamTex;
uniform vec2 uSize;
uniform int uShowAlpha;
out vec4 o;
vec3 hmCam(vec2 uv) { return texture(uCamTex, uv).rgb; }
""" + GLSL + """
void main() {
  vec2 uv = gl_FragCoord.xy / uSize;
  vec3 cam = hmCam(uv);
  float w;
  float a = handMask(uv, w);
  o = uShowAlpha == 1 ? vec4(a, a, a, 1.0) : vec4(mix(vec3(0.2, 0.3, 0.4), cam, a), 1.0);
}
"""

# The compositor's low-resolution pass (NativeCompositor.PASS_MAIN).
FS_PASS = """#version 300 es
precision highp float;
uniform sampler2D uCamTex;
uniform vec2 uPassSize;
out vec4 o;
vec3 hmCam(vec2 uv) { return texture(uCamTex, uv).rgb; }
""" + GLSL + """
void main() {
  vec2 uv = gl_FragCoord.xy / uPassSize;
  bool haveC = false;
  vec3 yc0 = vec3(0.0);
  float a0 = handAlpha(uv, 0, haveC, yc0);
  float a1 = handAlpha(uv, 1, haveC, yc0);
  vec2 d = 0.25 / uPassSize;
  vec3 W = vec3(0.299, 0.587, 0.114);
  float l = 0.25 * (dot(hmCam(uv + vec2(-d.x, -d.y)), W) + dot(hmCam(uv + vec2(d.x, -d.y)), W)
                  + dot(hmCam(uv + vec2(-d.x, d.y)), W) + dot(hmCam(uv + vec2(d.x, d.y)), W));
  o = vec4(a0, a1, l, 1.0);
}
"""

# The eye with the upsampled mask (NativeCompositor.EYE_MASK_MAIN's part).
FS_UP = """#version 300 es
precision highp float;
uniform sampler2D uCamTex;
uniform vec2 uSize;
uniform int uShowAlpha;
out vec4 o;
""" + UP_GLSL + """
void main() {
  vec2 uv = gl_FragCoord.xy / uSize;
  vec3 cam = texture(uCamTex, uv).rgb;
  vec2 hm = handMaskUp(uv, dot(cam, vec3(0.299, 0.587, 0.114)));
  float a = hm.x;
  o = uShowAlpha == 1 ? vec4(a, a, a, 1.0) : vec4(mix(vec3(0.2, 0.3, 0.4), cam, a), 1.0);
}
"""


def timed(ctx, fn, n=200):
    for _ in range(20):
        fn()
    ctx.finish()
    times = []
    for _ in range(n):
        q_ = ctx.query(time=True)
        with q_:
            fn()
        ctx.finish()
        times.append(q_.elapsed / 1e6)
    return float(np.median(times))


def tight_box(q, L, P):
    """The hand's q box as HandOcclusion.prepare builds it since section 18:
    the landmarks and the forearm's end, grown by the widest radius and the
    dilation."""
    pts = [q]
    w, m = q[0], q[9]
    d = w - m
    n = np.linalg.norm(d)
    if n > 1e-6:
        pts.append((w + d / n * L * 1.2)[None])
    a = np.concatenate(pts)
    grow = (0.36 * P["width"] + P["dil"]) * L
    return [a[:, 0].min() - grow, a[:, 1].min() - grow, a[:, 0].max() + grow, a[:, 1].max() + grow]


def lowres(ctx, cam_tex, q, L, model, P, aspect, W, H, alpha_full):
    pp = ctx.program(vertex_shader=VS, fragment_shader=FS_PASS)
    up = ctx.program(vertex_shader=VS, fragment_shader=FS_UP)
    quad = np.array([-1, -1, 1, -1, -1, 1, 1, 1], dtype="f4")
    vbo = ctx.buffer(quad.tobytes())
    pvao = ctx.vertex_array(pp, [(vbo, "2f", "aPos")])
    uvao = ctx.vertex_array(up, [(vbo, "2f", "aPos")])

    def setu(prog, n, v):
        if n in prog:
            prog[n].write(np.asarray(v, dtype="f4").tobytes())

    pts = np.zeros((42, 2))
    pts[:21] = q
    box = tight_box(q, L, P)
    setu(pp, "uHandP", pts)
    setu(pp, "uHandBox", [box, [0, 0, 0, 0]])
    setu(pp, "uHandK", [[L, 1, 1, model[6]], [0, 0, 0, 0]])
    setu(pp, "uHandS", [[model[0], model[1], model[2], model[3]], [0, 0, 0, 0]])
    setu(pp, "uHandT", [[model[4], model[5], 0, 0], [0, 0, 0, 0]])
    setu(pp, "uMaskA", [P["width"], P["dil"], P["slope"], P["bias"]])
    setu(pp, "uMaskB", [P["gain"], P["clamp"], P["step_px"] / 1920, P["step_px"] / 1080])
    setu(pp, "uMaskC", [aspect, P["lum_lo"], P["lum_hi"], P["core"]])
    setu(pp, "uMaskD", [P["sigma"], 1.0, 0, 0])
    pp["uCamTex"].value = 0
    up["uCamTex"].value = 0
    up["uMask"].value = 1
    up["uSize"].value = (W, H)
    ub = [max(0.0, box[0] / aspect), max(0.0, box[1]), min(1.0, box[2] / aspect), min(1.0, box[3])]
    eye_fbo = ctx.simple_framebuffer((W, H), components=4)
    ref = alpha_full > 0.5
    res = dict(box_fraction=round((ub[2] - ub[0]) * (ub[3] - ub[1]), 3))
    for scale in (2, 4):
        mw, mh = 1920 // scale, 1080 // scale
        mtex = ctx.texture((mw, mh), 4)
        mtex.filter = (moderngl.LINEAR, moderngl.LINEAR)
        mfbo = ctx.framebuffer(color_attachments=[mtex])
        pp["uPassSize"].value = (mw, mh)
        x0 = max(0, int(np.floor(ub[0] * mw)) - 1)
        y0 = max(0, int(np.floor(ub[1] * mh)) - 1)
        x1 = min(mw, int(np.ceil(ub[2] * mw)) + 1)
        y1 = min(mh, int(np.ceil(ub[3] * mh)) + 1)
        px = (x1 - x0) * (y1 - y0)

        def run_pass():
            mfbo.use()
            mfbo.scissor = None
            mfbo.clear(0, 0, 0, 0)
            mfbo.scissor = (x0, y0, x1 - x0, y1 - y0)
            cam_tex.use(0)
            pvao.render(moderngl.TRIANGLE_STRIP)
            mfbo.scissor = None

        pass_ms = timed(ctx, run_pass)
        run_pass()
        mtex.use(1)
        cam_tex.use(0)
        up["uMaskSize"].value = (mw, mh)
        up["uHandMix"].value = (1, 0, 1, 0)
        out = {}
        for edge in (1, 0):
            up["uMaskBox"].value = tuple(ub)
            up["uMaskEdge"].value = (float(edge), P["sigma"])
            up["uShowAlpha"].value = 0
            eye_fbo.use()

            def run_eye():
                uvao.render(moderngl.TRIANGLE_STRIP)

            eye_ms = timed(ctx, run_eye)
            up["uShowAlpha"].value = 1
            run_eye()
            a = np.frombuffer(eye_fbo.read(components=1, dtype="f1"), dtype=np.uint8).reshape(H, W) / 255.0
            pred = a > 0.5
            iou = float((pred & ref).sum() / max(1, (pred | ref).sum()))
            out["edge" if edge else "bilinear"] = dict(eye_ms=round(eye_ms, 3), iou_vs_full=round(iou, 4),
                                                       mean_abs_alpha=round(float(np.abs(a - alpha_full).mean()), 4))
            up["uShowAlpha"].value = 0
        # No hand in view: the eye's early exit (box empty).
        up["uMaskBox"].value = (-1.0, -1.0, -1.0, -1.0)
        eye_fbo.use()
        eye_none = timed(ctx, lambda: uvao.render(moderngl.TRIANGLE_STRIP))
        res[f"1/{scale}"] = dict(mask=f"{mw}x{mh}", pass_ms=round(pass_ms, 3), pass_px=px, eye_no_hand_ms=round(eye_none, 3), **out)
    return res


def main():
    pic, js = sys.argv[1], sys.argv[2]
    P = dict(DEFAULTS)
    if len(sys.argv) > 3:
        P.update(json.load(open(sys.argv[3])))
    ctx = moderngl.create_standalone_context()
    prog = ctx.program(vertex_shader=VS, fragment_shader=FS)
    quad = np.array([-1, -1, 1, -1, -1, 1, 1, 1], dtype="f4")
    vao = ctx.vertex_array(prog, [(ctx.buffer(quad.tobytes()), "2f", "aPos")])
    img = np.asarray(Image.open(pic).convert("RGB").resize((1920, 1080)))
    tex = ctx.texture((1920, 1080), 3, img.tobytes())
    tex.filter = (moderngl.LINEAR, moderngl.LINEAR)
    tex.use(0)
    W, H = 1544, 1440
    fbo = ctx.simple_framebuffer((W, H), components=4)
    fbo.use()
    prog["uCamTex"].value = 0
    prog["uSize"].value = (W, H)
    lm = np.array(json.load(open(js))["hands"][0]).reshape(21, 2)
    aspect = 1920 / 1080
    q = np.stack([lm[:, 0] * aspect, lm[:, 1]], 1)
    f = img / 255.0
    sk, rm = mm.samples(q)
    uv = lambda p: np.stack([p[:, 0] / aspect, p[:, 1]], 1)  # noqa: E731
    model = mm.colour_model(mm.bilinear(f, uv(sk)), mm.bilinear(f, uv(rm)))
    L = mm.palm_length(q)

    def setu(n, v):
        if n in prog:
            prog[n].write(np.asarray(v, dtype="f4").tobytes())

    def run(alpha, quality):
        pts = np.zeros((42, 2))
        pts[:21] = q
        grow = (0.3 * P["width"] + P["dil"]) * L + 1.3 * L
        setu("uHandP", pts)
        setu("uHandBox", [[q[:, 0].min() - grow, q[:, 1].min() - grow, q[:, 0].max() + grow, q[:, 1].max() + grow], [0, 0, 0, 0]])
        setu("uHandK", [[L, alpha, 1, model[6]], [0, 0, 0, 0]])
        setu("uHandS", [[model[0], model[1], model[2], model[3]], [0, 0, 0, 0]])
        setu("uHandT", [[model[4], model[5], 0, 0], [0, 0, 0, 0]])
        setu("uMaskA", [P["width"], P["dil"], P["slope"], P["bias"]])
        setu("uMaskB", [P["gain"], P["clamp"], P["step_px"] / 1920, P["step_px"] / 1080])
        setu("uMaskC", [aspect, P["lum_lo"], P["lum_hi"], P["core"]])
        setu("uMaskD", [P["sigma"], 1.0, quality, 0])
        for _ in range(20):
            vao.render(moderngl.TRIANGLE_STRIP)
        ctx.finish()
        times = []
        for _ in range(200):
            q_ = ctx.query(time=True)
            with q_:
                vao.render(moderngl.TRIANGLE_STRIP)
            ctx.finish()
            times.append(q_.elapsed / 1e6)
        return float(np.median(times))

    base = run(0.0, 0)
    full = run(1.0, 0)
    lite = run(1.0, 1)
    run(1.0, 0)
    shot = np.frombuffer(fbo.read(components=3), dtype=np.uint8).reshape(H, W, 3)
    prog["uShowAlpha"].value = 1
    vao.render(moderngl.TRIANGLE_STRIP)
    alpha_full = np.frombuffer(fbo.read(components=1, dtype="f1"), dtype=np.uint8).reshape(H, W) / 255.0
    prog["uShowAlpha"].value = 0
    low = lowres(ctx, tex, q, L, model, P, aspect, W, H, alpha_full)
    pixels = W * H
    out = dict(gpu=ctx.info["GL_RENDERER"], eye=f"{W}x{H}", base_ms=round(base, 3), mask_full_ms=round(full, 3), mask_lite_ms=round(lite, 3),
               mask_cost_full_ms=round(full - base, 3), mask_cost_lite_ms=round(lite - base, 3), hand_box_fraction=round(
                   float(min(1, (np.ptp(q[:, 0]) + 2 * 1.6 * L) * (np.ptp(q[:, 1]) + 2 * 1.6 * L) / aspect)), 2), pixels=pixels)
    out["lowres"] = low
    # The composite's golden (tools/hand_mask/golden/composite.png): the
    # camera where the mask says hand, a flat window colour elsewhere, from
    # the shader as it is; written when missing, else compared.
    golden = os.path.join(os.path.dirname(os.path.abspath(__file__)), "golden", "composite.png")
    small = np.asarray(Image.fromarray(shot).resize((386, 360), Image.BILINEAR)).astype(np.int16)
    if os.path.exists(golden):
        ref = np.asarray(Image.open(golden).convert("RGB")).astype(np.int16)
        diff = float(np.abs(ref - small).mean())
        out["golden_mean_abs_diff"] = round(diff, 3)
        out["golden"] = "match" if diff < 2.0 else "DIFFERS"
    else:
        os.makedirs(os.path.dirname(golden), exist_ok=True)
        Image.fromarray(small.astype(np.uint8)).save(golden)
        out["golden"] = "written"
    print(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
