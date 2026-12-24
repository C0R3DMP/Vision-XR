// The hand mask at the eye's resolution from the low-resolution mask pass.
//
// Shared by the native compositor's eye shader (NativeCompositor.kt) and the
// laptop bench (tools/hand_mask/bench.py). The mask pass writes, in the
// camera picture's own uv (v down), one texel per uMaskSize cell:
//   r  hand 0's alpha, g  hand 1's alpha (before fade and world factor),
//   b  the camera's luminance averaged over the texel (the edge guide).
// Each eye pixel takes the mask bilinearly (one tap, the texture filters
// linearly). Where that is neither 0 nor 1 (the hand's edge), it takes the
// four nearest texels again, each weighted also by its luminance likeness to
// this pixel's own camera colour (a joint bilateral upsample), so the edge
// follows the picture at full resolution rather than the mask's coarse grid.

uniform sampler2D uMask;
uniform vec2 uMaskSize;     // the mask texture's size in texels
uniform vec4 uMaskBox;      // uv box holding every hand's texels: u0, v0, u1, v1 (empty: no hand)
uniform vec4 uHandMix;      // x, y fade of hand 0, 1; z, w world factor of hand 0, 1
uniform vec2 uMaskEdge;     // x 1 edge-aware, 0 bilinear; y luminance sigma

// x: the hands' alpha, y: the part over the world layer.
vec2 handMaskUp(vec2 uv, float lum) {
  if (uv.x < uMaskBox.x || uv.y < uMaskBox.y || uv.x > uMaskBox.z || uv.y > uMaskBox.w) return vec2(0.0);
  // The texture filters linearly: inside and outside the hand one tap.
  vec2 a = texture(uMask, uv).rg;
  if (uMaskEdge.x > 0.5 && ((a.x > 0.01 && a.x < 0.99) || (a.y > 0.01 && a.y < 0.99))) {
    vec2 p = uv * uMaskSize - 0.5;
    vec2 f = fract(p);
    ivec2 i = ivec2(floor(p));
    ivec2 mx = ivec2(uMaskSize) - 1;
    vec4 t00 = texelFetch(uMask, clamp(i, ivec2(0), mx), 0);
    vec4 t10 = texelFetch(uMask, clamp(i + ivec2(1, 0), ivec2(0), mx), 0);
    vec4 t01 = texelFetch(uMask, clamp(i + ivec2(0, 1), ivec2(0), mx), 0);
    vec4 t11 = texelFetch(uMask, clamp(i + ivec2(1, 1), ivec2(0), mx), 0);
    float s2 = 1.0 / max(uMaskEdge.y * uMaskEdge.y, 1e-6);
    vec4 l = vec4(t00.b, t10.b, t01.b, t11.b) - lum;
    vec4 w = vec4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y) * exp(-l * l * s2);
    float sw = w.x + w.y + w.z + w.w;
    // Nothing alike among the four (a thin feature): the plain bilinear.
    if (sw > 1e-3) a = (t00.rg * w.x + t10.rg * w.y + t01.rg * w.z + t11.rg * w.w) / sw;
  }
  vec2 ah = a * uHandMix.xy;
  return vec2(max(ah.x, ah.y), max(ah.x * uHandMix.z, ah.y * uHandMix.w));
}
