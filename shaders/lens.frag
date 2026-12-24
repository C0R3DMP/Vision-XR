#version 460 core
// One eye's lens pre-distortion (Google Cardboard's radial model). For each
// screen px of the eye: the px of the undistorted drawing seen there,
// sampled from the eye's own layer. Outside the visible band, or where the
// sample falls outside the drawing, the screen stays black. The maths is
// LensWarp.sourceFor in lib/core/viewer.dart.
#include <flutter/runtime_effect.glsl>

uniform vec2 u_size;     // set by the engine: the layer's size, physical px
uniform vec2 u_eye;      // the eye's size, logical px
uniform vec2 u_axis;     // the lens axis, logical px
uniform float u_lensPx;  // the lens distance, logical px
uniform float u_scale;   // drawing px per screen px at the axis
uniform float u_k1;
uniform float u_k2;
uniform vec4 u_band;     // left, top, right, bottom, logical px
uniform float u_originPx; // the eye's left edge on the screen, physical px

uniform sampler2D u_input;

out vec4 frag_color;

void main() {
  // GLES flips y once, as Flutter's ImageFilter.shader example does (the
  // axis sits on the eye's vertical centre, so either reading agrees).
  // FlutterFragCoord is the filter's own target (the eye's layer); should a
  // backend give screen coordinates instead, the right eye's x starts past
  // the layer's width and the eye's origin is taken off.
  vec2 fc = FlutterFragCoord().xy;
  if (fc.x >= u_size.x) fc.x -= u_originPx;
  vec2 uv = fc / u_size;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  vec2 p = uv * u_eye;
  if (p.x < u_band.x || p.x > u_band.z || p.y < u_band.y || p.y > u_band.w) {
    frag_color = vec4(0.0, 0.0, 0.0, 1.0);
    return;
  }
  vec2 d = p - u_axis;
  float r2 = dot(d, d) / (u_lensPx * u_lensPx);
  float f = u_scale * (1.0 + u_k1 * r2 + u_k2 * r2 * r2);
  vec2 s = (u_axis + d * f) / u_eye;
  if (s.x < 0.0 || s.x > 1.0 || s.y < 0.0 || s.y > 1.0) {
    frag_color = vec4(0.0, 0.0, 0.0, 1.0);
    return;
  }
  frag_color = texture(u_input, s);
}
