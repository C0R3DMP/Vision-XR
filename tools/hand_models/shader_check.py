"""The model outline's mask-pass program (HandModelMaskGl.kt) compiled and run on the laptop's GL: its fragment text as the app builds it (HEAD + hand_mask.glsl + MAIN, with a plain 2D texture for
the camera, as tools/hand_mask/bench.py does), one pass with the mask model's fixture output in hand slot 0, and the
written alpha compared with the mask sampled the way the shader should (bilinear, inside the crop's box, 0 outside).

python tools/hand_models/shader_check.py
"""
import json, os, re, sys
import numpy as np
import moderngl

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
GLSL = open(os.path.join(ROOT, "android/app/src/main/assets/shaders/hand_mask.glsl"), encoding="utf8").read()
KT = open(os.path.join(ROOT, "android/app/src/main/kotlin/dev/orion/vision/HandModelMaskGl.kt"), encoding="utf8").read()
MAIN = re.search(r'private const val MAIN = """(.*?)"""', KT, re.S).group(1)
HEAD = """#version 300 es
precision highp float;
uniform sampler2D uCam;
uniform int uFlipCam;
uniform vec2 uPassSize;
out vec4 o;
vec3 hmCam(vec2 uv) { return texture(uCam, uFlipCam == 1 ? vec2(uv.x, 1.0 - uv.y) : uv).rgb; }
"""
VS = """#version 300 es
in vec2 aPos;
void main() { gl_Position = vec4(aPos, 0.0, 1.0); }
"""

ctx = moderngl.create_standalone_context()
prog = ctx.program(vertex_shader=VS, fragment_shader=HEAD + GLSL + MAIN)
W, H = 160, 120
fbo = ctx.framebuffer(color_attachments=[ctx.texture((W, H), 4, dtype="f4")])
cam = ctx.texture((64, 48), 3, data=(np.full((48, 64, 3), 128, np.uint8)).tobytes())
lg = np.fromfile(os.path.join(ROOT, "android/app/src/test/fixtures/handmodels/mask_logits_v2.bin"), "<f4").reshape(128, 128)
alpha = (255 / (1 + np.exp(-lg.astype(np.float64))) + 0.5).astype(np.uint8)
tex_data = np.concatenate([alpha, np.zeros_like(alpha)], 0)
mtex = ctx.texture((128, 256), 1, data=tex_data.tobytes())
mtex.filter = (moderngl.LINEAR, moderngl.LINEAR)
mtex.repeat_x = mtex.repeat_y = False
cam.use(0); mtex.use(3)
box = [0.3, 0.2, 0.7, 0.8]


def setu(n, v):
    if n in prog:
        prog[n].value = v


setu("uCam", 0); setu("uFlipCam", 0); setu("uPassSize", (W, H)); setu("uModelTex", 3)
prog["uModelBox"].write(np.array(box + [0, 0, 0, 0], "f4").tobytes())
setu("uModelOn", (1.0, 0.0))
prog["uHandK"].write(np.array([0.1, 1.0, 1.0, 0.0, 0.1, 0.0, 1.0, 0.0], "f4").tobytes())
vbo = ctx.buffer(np.array([-1, -1, 1, -1, -1, 1, 1, 1], "f4").tobytes())
vao = ctx.vertex_array(prog, [(vbo, "2f", "aPos")])
fbo.use(); fbo.clear(0, 0, 0, 0)
vao.render(moderngl.TRIANGLE_STRIP)
out = np.frombuffer(fbo.read(components=4, dtype="f4"), "f4").reshape(H, W, 4)  # row 0 = gl y 0

# The expected: pixel centre uv -> crop coordinates -> bilinear of the top half (texel centres).
ys, xs = np.mgrid[0:H, 0:W]
u = (xs + 0.5) / W; v = (ys + 0.5) / H
cx = (u - box[0]) / (box[2] - box[0]); cy = (v - box[1]) / (box[3] - box[1])
inside = (cx >= 0) & (cy >= 0) & (cx <= 1) & (cy <= 1)
cy = np.clip(cy, 0.5 / 128, 1 - 0.5 / 128)
tx = cx * 128 - 0.5; ty = (cy + 0) * 0.5 * 256 - 0.5
x0 = np.clip(np.floor(tx).astype(int), 0, 127); y0 = np.clip(np.floor(ty).astype(int), 0, 255)
x1 = np.clip(x0 + 1, 0, 127); y1 = np.clip(y0 + 1, 0, 255)
fx = np.clip(tx - np.floor(tx), 0, 1); fy = np.clip(ty - np.floor(ty), 0, 1)
T = tex_data.astype(np.float64) / 255
exp = (T[y0, x0] * (1 - fx) * (1 - fy) + T[y0, x1] * fx * (1 - fy) + T[y1, x0] * (1 - fx) * fy + T[y1, x1] * fx * fy) * inside
d = np.abs(out[..., 0] - exp)
res = {"renderer": ctx.info["GL_RENDERER"], "compiled": True, "max_abs_diff": float(d.max()), "mean_abs_diff": float(d.mean()),
       "hand_px_written": int((out[..., 0] > 0.5).sum()), "hand_px_expected": int((exp > 0.5).sum()),
       "slot1_max": float(out[..., 1].max()), "luminance": float(out[..., 2].mean())}
print(json.dumps(res, indent=1))
ok = res["max_abs_diff"] < 0.02 and res["slot1_max"] == 0.0 and abs(res["luminance"] - 128 / 255) < 0.01
sys.exit(0 if ok else 1)
