// The wearer's hands in front of the windows.
//
// Shared by the native compositor's eye shader (NativeCompositor.kt) and the
// laptop harness (tools/hand_mask/harness.py), which runs this same text on
// real hand photographs with ground-truth masks. The includer defines
//   vec3 hmCam(vec2 uv)   the camera picture at uv (0..1, v down), RGB 0..1
// before this text, and calls handMask(uv, worldA).
//
// Space: q = (u * aspect, v), so distances are in camera-image heights.
// Per hand (two at most) the 21 landmarks in q (already moved to the camera
// frame's capture time), a box, the palm length, a fade and a colour model
// of the wearer's own skin fitted from this picture.
//
// The mask, per pixel:
//  1. the prior: a signed distance to the hand's shape (a capsule along each
//     finger bone with radii per joint scaled by the palm length, the palm
//     polygon grown by its own radius, the wrist and forearm), negative
//     inside, in palm lengths;
//  2. outside the prior grown by the dilation: 0; deeper inside than the
//     core: 1;
//  3. between: a logistic of the prior's distance plus the colour evidence,
//     the pixel's normalised chroma against the skin model (Mahalanobis),
//     after a joint-bilateral average of four neighbours weighted by
//     luminance likeness, so the edge sits where the colour changes.

uniform vec2 uHandP[42];
uniform vec4 uHandBox[2];   // q box of the grown prior: x0, y0, x1, y1
uniform vec4 uHandK[2];     // x palm length (q), y alpha (fade), z world factor, w colour confidence
uniform vec4 uHandS[2];     // skin: mean chroma b, r; inverse covariance bb, br
uniform vec4 uHandT[2];     // x inverse covariance rr, y threshold (Mahalanobis^2), z extra dilation (palm lengths), w unused
uniform vec4 uMaskA;        // x width scale, y dilation (palm lengths), z prior slope (logit per palm length), w bias (logit)
uniform vec4 uMaskB;        // x colour gain (logit per unit of Mahalanobis^2), y colour clamp, z neighbour step u, w neighbour step v
uniform vec4 uMaskC;        // x aspect, y luminance low, z luminance high, w core (palm lengths)
uniform vec4 uMaskD;        // x bilateral luminance sigma, y forearm (0 off, 1 on), z quality (0 full, 1 lite), w unused

// Joint radii in palm lengths (wrist to middle knuckle).
const float HM_R[21] = float[21](
  0.30, 0.16, 0.13, 0.115, 0.100,
  0.110, 0.100, 0.090, 0.080,
  0.110, 0.100, 0.090, 0.080,
  0.105, 0.095, 0.085, 0.075,
  0.095, 0.085, 0.075, 0.068);

float hmSeg(vec2 p, vec2 a, vec2 b, float ra, float rb) {
  vec2 pa = p - a, ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-10), 0.0, 1.0);
  return length(pa - ba * h) - mix(ra, rb, h);
}

// Signed distance to the polygon wrist, thumb base, index, middle, ring and
// little knuckles (in this order round the palm).
float hmPalm(vec2 p, int o) {
  vec2 v[6];
  v[0] = uHandP[o + 0]; v[1] = uHandP[o + 1]; v[2] = uHandP[o + 5];
  v[3] = uHandP[o + 9]; v[4] = uHandP[o + 13]; v[5] = uHandP[o + 17];
  float d = dot(p - v[0], p - v[0]);
  float s = 1.0;
  for (int i = 0, j = 5; i < 6; j = i, i++) {
    vec2 e = v[j] - v[i];
    vec2 w = p - v[i];
    vec2 b = w - e * clamp(dot(w, e) / max(dot(e, e), 1e-10), 0.0, 1.0);
    d = min(d, dot(b, b));
    bvec3 c = bvec3(p.y >= v[i].y, p.y < v[j].y, e.x * w.y > e.y * w.x);
    if (all(c) || all(not(c))) s *= -1.0;
  }
  return s * sqrt(d);
}

// The hand's signed distance, q units.
float hmDist(vec2 q, int h) {
  int o = h * 21;
  float L = uHandK[h].x;
  float k = L * uMaskA.x;
  float d = hmPalm(q, o) - 0.06 * k;
  // Fingers: from the knuckle (the thumb from its base) to the tip.
  for (int f = 0; f < 5; f++) {
    int a = f == 0 ? 1 : 1 + 4 * f;
    for (int s = 0; s < 3; s++) {
      int i = a + s;
      d = min(d, hmSeg(q, uHandP[o + i], uHandP[o + i + 1], HM_R[i] * k, HM_R[i + 1] * k));
    }
  }
  d = min(d, hmSeg(q, uHandP[o], uHandP[o + 1], HM_R[0] * k, HM_R[1] * k));
  if (uMaskD.y > 0.5) {
    // Wrist and forearm: a palm length on from the wrist, away from the
    // middle knuckle.
    vec2 w = uHandP[o];
    vec2 dir = w - uHandP[o + 9];
    float len = length(dir);
    if (len > 1e-6) d = min(d, hmSeg(q, w, w + dir / len * L * 1.2, HM_R[0] * k, 0.36 * k));
  }
  return d;
}

// Luminance, then the chroma over the luminance (shading cancels).
vec3 hmYC(vec3 c) {
  float y = dot(c, vec3(0.299, 0.587, 0.114));
  float n = 1.0 / (y + 0.06);
  return vec3(y, (c.b - y) * 0.564 * n, (c.r - y) * 0.713 * n);
}

// The colour evidence for hand h at uv: positive for the wearer's skin.
float hmColour(vec2 uv, int h, vec3 yc0) {
  vec3 yc = yc0;
  if (uMaskD.z < 0.5) {
    // Joint bilateral: four neighbours, weighted by luminance likeness.
    float s2 = 1.0 / max(uMaskD.x * uMaskD.x, 1e-6);
    vec2 acc = yc0.yz;
    float wsum = 1.0;
    vec2 st = uMaskB.zw;
    vec3 n0 = hmYC(hmCam(uv + vec2(st.x, 0.0)));
    vec3 n1 = hmYC(hmCam(uv - vec2(st.x, 0.0)));
    vec3 n2 = hmYC(hmCam(uv + vec2(0.0, st.y)));
    vec3 n3 = hmYC(hmCam(uv - vec2(0.0, st.y)));
    float w0 = exp(-(n0.x - yc0.x) * (n0.x - yc0.x) * s2);
    float w1 = exp(-(n1.x - yc0.x) * (n1.x - yc0.x) * s2);
    float w2 = exp(-(n2.x - yc0.x) * (n2.x - yc0.x) * s2);
    float w3 = exp(-(n3.x - yc0.x) * (n3.x - yc0.x) * s2);
    acc += n0.yz * w0 + n1.yz * w1 + n2.yz * w2 + n3.yz * w3;
    wsum += w0 + w1 + w2 + w3;
    yc.yz = acc / wsum;
  }
  if (yc.x < uMaskC.y || yc.x > uMaskC.z) return 0.0;
  vec2 dc = yc.yz - uHandS[h].xy;
  float m2 = dc.x * dc.x * uHandS[h].z + 2.0 * dc.x * dc.y * uHandS[h].w + dc.y * dc.y * uHandT[h].x;
  return clamp(uMaskB.x * (uHandT[h].y - m2), -uMaskB.y, uMaskB.y) * uHandK[h].w;
}

// The alpha of hand h at uv before its fade and world factor: 0 outside its
// box or its dilated prior. The native compositor runs this in its
// low-resolution mask pass;
// haveC and yc0 carry the camera pixel's colour between the two hands.
float handAlpha(vec2 uv, int h, inout bool haveC, inout vec3 yc0) {
  if (uHandK[h].y <= 0.0) return 0.0;
  vec2 q = vec2(uv.x * uMaskC.x, uv.y);
  vec4 b = uHandBox[h];
  if (q.x < b.x || q.y < b.y || q.x > b.z || q.y > b.w) return 0.0;
  float L = max(uHandK[h].x, 1e-5);
  float d = hmDist(q, h) / L;
  if (d > uMaskA.y + uHandT[h].z) return 0.0;
  if (d < -uMaskC.w) return 1.0;
  float logit = -d * uMaskA.z + uMaskA.w;
  if (uHandK[h].w > 0.0) {
    if (!haveC) {
      yc0 = hmYC(hmCam(uv));
      haveC = true;
    }
    logit += hmColour(uv, h, yc0);
  }
  float ah = 1.0 / (1.0 + exp(-logit));
  // Fade to nothing at the dilated prior's edge (no step there).
  float D = uMaskA.y + uHandT[h].z;
  return ah * (1.0 - smoothstep(0.6 * D, D, d));
}

// The hands' alpha at uv (0 room or window, 1 hand); worldA is the part that
// also covers the world layer (hands nearer than the window). Full
// resolution, as the laptop harness scores it.
float handMask(vec2 uv, out float worldA) {
  worldA = 0.0;
  float a = 0.0;
  bool haveC = false;
  vec3 yc0 = vec3(0.0);
  for (int h = 0; h < 2; h++) {
    float ah = handAlpha(uv, h, haveC, yc0) * uHandK[h].y;
    a = max(a, ah);
    worldA = max(worldA, ah * uHandK[h].z);
  }
  return a;
}
