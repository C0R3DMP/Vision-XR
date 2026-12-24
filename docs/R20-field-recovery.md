# R20 recovery plan — real-device failures, not another release claim

R18 user feedback (Galaxy S21 FE, headset): repeated closures, unavailable web
microphone, severe heat, temporary blackout during fast turns and persistent
peripheral borders. R19 is an internal baseline only. Keep existing environment
and UI, original source history, no assistant voice service, and no public
release until licensing and real-device verification. Stop wearing the headset
if it becomes hot or causes discomfort. Existing crash log may distinguish
crash, ANR, backgrounding, and intentional thermal suspension without rerunning.

User screenshot comparison: HyperXR output occupies roughly 85% of the screenshot while Orion occupies roughly 30%. These are approximate visible pixel-area estimates, not measured eye FoV. HyperXR panel text also clips at its viewport edges. Use the screenshots as a comparative goal; do not upload them to the repository.

## Reference source review (independent design; no source copied)
- HyperXR, reference revision f96071c921aa3a7baa212721297f18f16db4bb24
  (GPL-3.0; do not transplant its implementation): its SceneRenderer and XrEngine
  use the camera's cropped frustum consistently for background, virtual scene and
  hand coordinates, default to monocular scene geometry in MR, and render separate
  world-positioned panels with fresh pose. A fill mode crops captured rays and
  can change physical perceived scale, so it is not true-size passthrough.
  Its edge-clamped timewarped image can repeat pixels rather than recover new
  real-world rays. Do not use this as a safety fix. Its PERFORMANCE/STATUS documents
  distinguish diagnostics from hardware-tested claims.
  https://github.com/mt-VR/HyperXR/tree/f96071c921aa3a7baa212721297f18f16db4bb24
- Google Cardboard: use an actual viewer's measured/QR asymmetric projection
  and distortion parameters, not a guessed headset or zoom.
  https://developers.google.com/cardboard/develop/c/quickstart
- Monado: independently pace producers and compositor, latch latest completed
  source frames and preserve their timing, measure actual presentation.
  https://monado.pages.freedesktop.org/monado/frame-pacing.html
- Android thermal guidance: reduce work before throttling; 120 Hz panel does
  not guarantee the app can present 120 FPS. Physical thermal measurements are
  required. https://developer.android.com/games/optimize/adpf/thermal

## Immediate R20 repair candidate
1. ARCore frame loop: bounded backoff for repeated exceptions, no immediate
   busy-spin, log exception class and retry counters; fixed-rate camera config
   preferred over hotter alternatives once shape and usable resolution qualify.
   Do not discard the valid fallback route or bypass lifecycle ownership.
2. Distinguish recorded process exit reasons from intentional thermal stop.
   At SEVERE or worse, stop immersive work, show cooling notice, background the
   Activity and block reopening until reported status falls below severe.
   This is a safety limit, not proof that steady-state temperature improved.
3. WebView microphone: only a matching HTTPS top-level origin may request audio
   capture, with explicit site and Android permission, and no mixed/video or
   unknown resource grant. Denial, page retirement, OS dialog race, shutdown,
   and thermal pause retire pending leases. The assistant is still absent.
4. In VR only, the 360-degree background can supply rays beyond the finite UI
   buffer, inside the existing optical mask. Do not sample headlocked UI beyond
   its texture or paint real passthrough using invented pixels. This does not
   repair static real-camera FOV limits or flattened window layer timewarp.

## Architecture milestone before a major release
- Split optical mask, camera coverage, camera age/valid source pose and missing
  virtual layer diagnostics. Record per-stage latency, P50/P95/P99, frame age
  and misses; no per-frame log spam, image collection or automatic uploads.
- Introduce a single camera-frustum contract, explicit Natural vs Full view
  option. Default Natural, no migration from old headset-inert fill option.
  Derive the minimum common focal from calibrated camera UV slopes/centers and
  both optical eye ray extents. Keep lens distortion and physical eye centers
  unchanged. For Full view use the camera-center origin consistently for scene
  and interaction; no independent camera zoom. Reject invalid/extreme geometry,
  report physical angular scale tradeoff, no false claim of new camera pixels.
  Bind accepted ViewportCalibration and new scene generation to presented
  frame, pointer, ray and window geometry; reject stale inputs, cancel contact
  on reconfiguration. In ordinary VR, this camera-specific mode does not apply.
- Render world-space windows using separate textures and current head pose
  instead of reprojecting the old eye-size Flutter ClipRect (currently 20/30 Hz).
  Start with existing WebView virtual-display texture route and one native
  window quad, with surface ownership and EGL retirement tests. Keep Flutter
  menus and head-locked controls; never duplicate web/render pipelines by
  default. Confirm input maps into the very same window/version. No wholesale
  engine replacement merely based on another project's advertised speed.
- Use calibrated eye profile; natural physical size cannot be guaranteed if
  actual lens parameters are unknown. In live camera mode, stale or
  unrepresented source rays must not be passed off as live by repeating edges.
  Provide safe neutral tracking/camera-unavailable state, never fabricate the
  real scene. In VR, analytical panorama has valid rays regardless of UI bounds.

## Verification gates
Host JVM regressions incl. retry and microphone ownership, production GLES
shaders with neutral and actual panorama texture and unchanged physical mask,
full Flutter tests/analyze, Android unit/lint/assemble and permission manifest
audit. Test private signed APK only after independent review and hardware
acceptance with bounded short sessions, outside headset first. Don't ask user
to recreate unsafe overheating. No new build just to inspect geometry.

## R21 isolated projection contract
The first milestone adds a camera-ray coverage calculation, a mono-MR scene
origin, round-trip input/scene tests, and an explicit native bridge refusal
until the presented generation is wired end to end. There is no runtime
activation. An intentionally asymmetric synthetic test profile needs ~3.96x
the natural focal to cover the optical band: a clear reason to reject a
blind full-screen scale. This is not a measured S21 FE/headset value.
Future activation must use a physically measured lens profile, bounded
scale policy and per-window rendering; the natural view remains unchanged.
