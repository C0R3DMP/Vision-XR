#!/usr/bin/env python3
"""Headless GLES regression for the actual native eye shaders on Mesa; not headset validation."""
import ctypes as C
import os
import pathlib
import re

os.environ.setdefault("EGL_PLATFORM", "surfaceless")
egl = C.CDLL("libEGL.so.1")
gl = C.CDLL("libGLESv2.so.2")
I, U, P, F = C.c_int, C.c_uint, C.c_void_p, C.c_float

def fn(lib, name, ret, *args):
    f = getattr(lib, name)
    f.restype, f.argtypes = ret, args
    return f

def e(name, ret, *args):
    return fn(egl, name, ret, *args)

def g(name, ret, *args):
    return fn(gl, name, ret, *args)

dpy = e("eglGetDisplay", P, P)(None)
maj, minor = I(), I()
assert e("eglInitialize", U, P, P, P)(dpy, C.byref(maj), C.byref(minor))
assert e("eglBindAPI", U, U)(0x30A0)
cfg, n = P(), I()
attrs = (I * 13)(0x3033, 1, 0x3040, 0x40, 0x3024, 8, 0x3023, 8, 0x3022, 8, 0x3021, 8, 0x3038)
assert e("eglChooseConfig", U, P, P, P, I, P)(dpy, attrs, C.byref(cfg), 1, C.byref(n)) and n.value
surf = e("eglCreatePbufferSurface", P, P, P, P)(dpy, cfg, (I * 5)(0x3057, 1, 0x3056, 1, 0x3038))
ctx = e("eglCreateContext", P, P, P, P, P)(dpy, cfg, None, (I * 3)(0x3098, 3, 0x3038))
assert surf and ctx and e("eglMakeCurrent", U, P, P, P, P)(dpy, surf, surf, ctx)
src = (pathlib.Path(__file__).resolve().parents[1] / "android/app/src/main/kotlin/dev/orion/vision/NativeCompositor.kt").read_text()
def literal(name):
    return re.search(r'private const val ' + name + r' = """(.*?)"""', src, re.S).group(1)

vertex = """#version 300 es
uniform vec2 point;
out vec2 vP;
void main() {
  vec2 pos = vec2(gl_VertexID == 1 ? 3. : -1., gl_VertexID == 2 ? 3. : -1.);
  gl_Position = vec4(pos, 0., 1.);
  vP = point;
}
"""
eye = re.search(r'private const val EYE_FRAGMENT = """(.*?)""" \+ ENVIRONMENT_GLSL \+ """(.*?)"""', src, re.S)
base = eye.group(1) + literal("ENVIRONMENT_GLSL") + eye.group(2)
maskhead = literal("EYE_MASK_HEAD") + literal("ENVIRONMENT_GLSL")
mask_up = pathlib.Path(__file__).resolve().parents[1] / "android/app/src/main/assets/shaders/hand_mask_up.glsl"
variants = {"base": base, "mask-fallback": maskhead + literal("NO_MASK_UP") + literal("EYE_OVERLAY") + literal("EYE_MASK_MAIN")}
if mask_up.is_file():
    variants["mask"] = maskhead + mask_up.read_text() + literal("EYE_OVERLAY") + literal("EYE_MASK_MAIN")

def shader(t, source):
    x = g("glCreateShader", U, U)(t)
    encoded = C.c_char_p(source.encode())
    g("glShaderSource", None, U, I, P, P)(x, 1, C.byref(encoded), None)
    g("glCompileShader", None, U)(x)
    ok, buf = I(), C.create_string_buffer(4096)
    g("glGetShaderiv", None, U, U, P)(x, 0x8B81, C.byref(ok))
    if not ok.value:
        g("glGetShaderInfoLog", None, U, I, P, P)(x, len(buf), None, buf)
        raise AssertionError(buf.value.decode())
    return x

def program(fragment):
    x = g("glCreateProgram", U)()
    for t, s in [(0x8B31, vertex), (0x8B30, fragment)]:
        g("glAttachShader", None, U, U)(x, shader(t, s))
    g("glLinkProgram", None, U)(x)
    ok, buf = I(), C.create_string_buffer(4096)
    g("glGetProgramiv", None, U, U, P)(x, 0x8B82, C.byref(ok))
    if not ok.value:
        g("glGetProgramInfoLog", None, U, I, P, P)(x, len(buf), None, buf)
        raise AssertionError(buf.value.decode())
    return x

# A one-pixel panorama tests the actual texture path, not only neutral VR.
g("glActiveTexture", None, U)(0x84C1)
tex = U()
g("glGenTextures", None, I, P)(1, C.byref(tex))
g("glBindTexture", None, U, U)(0x0DE1, tex.value)
g("glTexParameteri", None, U, U, I)(0x0DE1, 0x2801, 0x2600)
g("glTexParameteri", None, U, U, I)(0x0DE1, 0x2800, 0x2600)
g("glTexImage2D", None, U, I, I, I, I, I, U, U, P)(0x0DE1, 0, 0x1908, 1, 1, 0, 0x1908, 0x1401, (C.c_ubyte * 4)(60, 120, 180, 255))

def case(prog, point, state):
    g("glUseProgram", None, U)(prog)
    def loc(name): return g("glGetUniformLocation", I, U, C.c_char_p)(prog, name.encode())
    def ints(name, value): g("glUniform1i", None, I, I)(loc(name), value)
    def floats(name, *value):
        g("glUniform%df" % len(value), None, I, *([F] * len(value)))(loc(name), *value)
    # Separate sampler types into different units; no active camera/UI input.
    ints("uCam", 0); ints("uUi", 0); ints("uEnvironment", 1); ints("uMask", 2)
    ints("uHasCam", 0); ints("uHasUi", 0); ints("uOverlay", 0)
    ints("uLens", 1); ints("uEnvironmentState", state)
    floats("point", *point); floats("uEye", 120, 100); floats("uBand", 0, 0, 120, 100)
    floats("uLensAxis", 60, 50); floats("uLensPx", 100); floats("uScale", 1)
    floats("uK1", .6); floats("uK2", .4); floats("uAxis", 60, 50); floats("uF", 100)
    g("glUniformMatrix3fv", None, I, I, U, P)(loc("uWorldFromHead"), 1, 0, (F * 9)(1,0,0,0,1,0,0,0,1))
    g("glViewport", None, I, I, I, I)(0, 0, 1, 1)
    g("glDrawArrays", None, U, I, I)(4, 0, 3)
    px = (C.c_ubyte * 4)()
    g("glReadPixels", None, I, I, I, I, U, U, P)(0, 0, 1, 1, 0x1908, 0x1401, px)
    assert g("glGetError", U)() == 0
    return tuple(px)

for name, shader_src in variants.items():
    prog = program(shader_src)
    centre = case(prog, (60, 50), 1)
    assert all(abs(a-b) <= 1 for a,b in zip(centre, (14,19,23,255))), (name, centre)
    # Within optical band, inverse lens warp leaves the finite UI texture.
    assert case(prog, (115, 90), 1) == centre, name
    assert case(prog, (125, 90), 1) == (0,0,0,255), name
    assert case(prog, (115, 90), 0) == (0,0,0,255), name
    assert case(prog, (115, 90), 2) == (60,120,180,255), name
    assert case(prog, (125, 90), 2) == (0,0,0,255), name
    print(name, "passed: virtual overflow filled, optical band and real-camera bounds preserved")

# Use the real six-cell read shader with a Mesa EGLImage-backed external
# texture. Synthetic RGBA source is not a hardware-buffer/phone test.
get_proc = e("eglGetProcAddress", P, C.c_char_p)
def ext(name, ret, *args):
    addr = get_proc(name.encode())
    assert addr, name
    return C.CFUNCTYPE(ret, *args)(addr)

g("glActiveTexture", None, U)(0x84C0)
out = U()
fbo = U()
g("glGenTextures", None, I, P)(1, C.byref(out))
bind = g("glBindTexture", None, U, U)
bind(0x0DE1, out.value)
g("glTexImage2D", None, U, I, I, I, I, I, U, U, P)(0x0DE1, 0, 0x8058, 6, 1, 0, 0x1908, 0x1401, None)
g("glGenFramebuffers", None, I, P)(1, C.byref(fbo))
g("glBindFramebuffer", None, U, U)(0x8D40, fbo.value)
g("glFramebufferTexture2D", None, U, U, U, U, I)(0x8D40, 0x8CE0, 0x0DE1, out.value, 0)
assert g("glCheckFramebufferStatus", U, U)(0x8D40) == 0x8CD5
strip = program(literal("STRIP_FRAGMENT"))
g("glUseProgram", None, U)(strip)
g("glUniform1i", None, I, I)(g("glGetUniformLocation", I, U, C.c_char_p)(strip, b"uUi"), 0)

def rgba_of(word):
    return (word >> 16, (word >> 8) & 255, word & 255, 255)

def read_cells(words, dpr, flip):
    # Model 4x4 logical cells at the left of the lower row plus a record
    # strip below it. Other pixels intentionally differ. Native samples
    # each cell centre via its real dpr/texture-size/flip formula.
    source, external = U(), U()
    for item in (source, external):
        g("glGenTextures", None, I, P)(1, C.byref(item))
    width, height = round(40*dpr), round(24*dpr)
    pixel = bytearray()
    for y in range(height):
        logical_y = (height-y-.5 if flip else y+.5)/dpr
        for x in range(width):
            logical_x = (x+.5)/dpr
            cell = int(logical_x/4)
            if 16 <= logical_y < 20 and cell < len(words):
                pixel.extend(rgba_of(words[cell]))
            else:
                pixel.extend((12, 31, 91, 127))
    bind(0x0DE1, source.value)
    for pname in (0x2801, 0x2800):
        g("glTexParameteri", None, U, U, I)(0x0DE1, pname, 0x2601)
    g("glTexImage2D", None, U, I, I, I, I, I, U, U, P)(0x0DE1, 0, 0x8058, width, height, 0, 0x1908, 0x1401, (C.c_ubyte*len(pixel)).from_buffer(pixel))
    image = ext("eglCreateImageKHR", P, P, P, U, P, P)(dpy, ctx, 0x30B1, P(source.value), (I * 1)(0x3038))
    assert image
    bind(0x8D65, external.value)
    for pname in (0x2801, 0x2800):
        g("glTexParameteri", None, U, U, I)(0x8D65, pname, 0x2601)
    ext("glEGLImageTargetTexture2DOES", None, U, P)(0x8D65, image)
    v = 18*dpr/height
    coords = [c for i in range(6) for c in ((4*i+2)*dpr/width, 1-v if flip else v)]
    g("glUniform2fv", None, I, I, P)(g("glGetUniformLocation", I, U, C.c_char_p)(strip, b"uCell"), 6, (F * 12)(*coords))
    g("glViewport", None, I, I, I, I)(0, 0, 6, 1)
    g("glDrawArrays", None, U, I, I)(4, 0, 3)
    pixels = (C.c_ubyte * 24)()
    g("glReadPixels", None, I, I, I, I, U, U, P)(0, 0, 6, 1, 0x1908, 0x1401, pixels)
    assert g("glGetError", U)() == 0
    result = bytes(pixels)
    assert ext("eglDestroyImageKHR", U, P, P)(dpy, image)
    for item in (source, external):
        g("glDeleteTextures", None, I, P)(1,C.byref(item))
    return result

fixture = pathlib.Path(__file__).resolve().parents[1] / "test/fixtures/geometry_strip_v2.tsv"
vectors = [[int(w, 16) for w in line.split()[3:]] for line in fixture.read_text().splitlines() if line and not line.startswith("#")]
legacy = [0x5AC33C, 0x789ABC, 0x123456, 0x80004D]
count = 0
for dpr in (.75, 1, 1.25, 1.5, 2, 3):
    for flip in (False, True):
        for words in vectors + [legacy]:
            expected = bytes(c for word in words for c in rgba_of(word))
            actual = read_cells(words, dpr, flip)
            assert actual[:len(expected)] == expected, (dpr, flip, words, actual.hex(), expected.hex())
            if len(words) == 4:
                assert actual[16:] == bytes((12,31,91,127)*2)
            count += 1
print(f"six-cell external texture strip: {count} scaled/linear/flipped exact readbacks, including V1 neighbors")
