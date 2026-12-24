# R18: focused improvements from comparable XR systems

Base: Vision-XR `7021b4dd3469c15d3f7c4568040dc06e103bf9ab` (R17). The earlier ready-frame scheduling fix, virtual environments, thermal limits, UI and optical mask are preserved. No third-party source code or model weights were copied into R18.

## Applied independently

| Reference | Design lesson | R18 application |
| --- | --- | --- |
| [Monado frame pacing](https://monado.pages.freedesktop.org/monado/structu__pacing__app.html) and [ALVR frame metadata](https://github.com/alvr-org/ALVR/blob/main/alvr/client_openxr/src/stream.rs) | A rendered image and its source pose belong together; display and producer cadences differ. | Capture the source pose once for each latched valid Flutter texture. Reject a timestamp outside the represented history, except the strip's ±500 ns rounding. Do not use an old source pose for a new texture with unreadable metadata. Keep head-locked sampling independent; use the existing Flutter fallback if source poses are continuously unavailable for three seconds. |
| [NextVR Android tracking investigation](https://github.com/mt-VR/NextVR-Android/blob/main/docs/hand-tracking-investigation.md) and [AOSP MotionEvent](https://github.com/aosp-mirror/platform_frameworks_base/blob/master/core/java/android/view/MotionEvent.java) | Actual touchscreen events include a finger tool identity. | WebView touch uses explicit one-finger metadata while preserving the existing pointer lifetime, coordinates, cancellation and down time. |
| [CardboardXR](https://github.com/brenpoly/CardboardXR) and [Monado](https://monado.freedesktop.org/) | Independent source and presentation cadences should not introduce unrelated visual gaps. | After the actual calibration presentation is acknowledged by the matching scene, fresh camera color no longer disappears solely because hand inference is delayed. Hand masks still require fresh matching data; initial handoff and stale-camera rejection remain strict. |

## Deferred deliberately

- Cardboard [device parameters](https://github.com/googlevr/cardboard/blob/master/proto/cardboard_device.proto): optional validated QR viewer profiles can improve optical alignment; they cannot add rays the physical camera never captures. Keep normal-size projection and legacy viewer settings.
- [CardboardXR passthrough](https://github.com/brenpoly/CardboardXR): recovering a cropped camera texture requires a *measured* retained UV crop and corrected matching projection. Previous S21 FE diagnostics showed full UV bounds, so do not blindly widen, zoom or replace ARCore.
- [PhoneXR](https://github.com/Safeer1877/PhoneXR) and [FullyMobileVR](https://github.com/yepistream/FullyMobileVR): native Vulkan / OpenXR architectures are useful research, but transplanting device-specific lens constants or rewriting the renderer risks thermal and alignment regressions. Benchmark before changing rendering backend.
- [MediaPipe Android sample](https://github.com/google-ai-edge/mediapipe-samples/blob/main/examples/hand_landmarker/android/app/src/main/java/com/google/mediapipe/examples/handlandmarker/HandLandmarkerHelper.kt): it recommends same-thread GPU setup and submission; pinned [0.10.26 inference implementation](https://github.com/google-ai-edge/mediapipe/blob/v0.10.26/mediapipe/calculators/tensor/inference_calculator_gl.cc) also owns native GL context internally. Record actual delegate errors and thread ownership before restructuring. Handedness category certainty is not hand-presence confidence.
- [Android ADPF thermal guidance](https://developer.android.com/games/optimize/adpf/thermal): R17 already reduces quality before lowering frame cadence. Maintain sustained cadence and measure thermal headroom, not a forced 120 fps target.
- Degenerate landmark rejection and graph initialization retry are separate testable hand-tracking candidates. Do not change pinch thresholds before reproducible fixtures.

## Verification boundary

Run source checks, native host regression and `tools/run_host_regressions.sh`. Full Flutter, Android unit/lint/build and instrumentation tests require the authorized server assets listed in the R17 manifest. The WebView instrumentation test must run on an Android device/emulator. Physical headset visual coverage, S21 FE heat and tracking reliability require device checks; source CI alone cannot establish those outcomes.
