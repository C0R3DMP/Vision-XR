# R30 — native tagged Natural rendering handshake

This adds an explicit native entry point for the still-dormant tagged Natural
path. Existing Flutter shell continues to submit V1; no automatic prepare,
camera-frustum display mode, input thaw or production activation occurs.
The orion/spatial_input thaw method still fails closed.

- Report an actual eligible render-session owner, camera epoch and basis
  revision from the GL thread. A native prepare additionally requires the
  exact bridge/session input drain acknowledgement and must bind the current
  EGL session, camera source, immutable Params and actual calibration basis.
  Check actual viewport and offscreen extents, requested/accepted revision,
  camera-only environment, recording/debug exclusion. Query/prepare callbacks
  are bounded and cannot arm a late or superseded request.
- Latching a new UI buffer retires its predecessor's proof immediately, even
  if pose validation later exits. Only a new valid V2 generation with an
  actual newer HwImageSource latch ordinal and post-prepare-ack pose qualifies.
  V1 or corrupt/wrong V2 never becomes an implicit rollback. Native overlay
  pointer/world hints are suppressed in tagged mode.
- Tagged camera pose uses raw capture time in the current sensor history
  without boundary clamp, latency guess, future extrapolation or interpolation
  across >50ms sensor gaps. Legacy rendering keeps its existing pose fallback.
- Draw with the actual eligible camera and world/UI layers, then verify
  owner/params/camera/gyro and native drain before swap. Only successful EGL
  and no observed GL error can create a receipt. Recheck the exact preparation
  and freshness on the main-thread hop. "World UI visible" means the matching
  layer was enabled in the actual compositor draw, not proof that each optical
  pixel or individual window was visible on a physical headset.
- A previously proven held texture can be reprojected while its correct pose
  and current camera are fresh but cannot emit a duplicate receipt or extend
  its deadline. Never use the legacy camera acceptance callback as tagged proof.

Host regressions exercise the actual adapter used by the compositor (exact
prepare, latch/wrong tag, strict capture pose, layout resize, failed swap,
camera/params retirement, repeat and stale main receipt). They do not execute
the Android EGL driver or demonstrate field performance. The next step is
the Dart exact scene registry/receipt coordinator, followed by the native
proof-bound thaw/refresh and physical Galaxy S21 FE test. The current frozen
input predicate must be replaced by a distinct exact frozen-or-open render
lease when enabling thaw: the one-time prepare still requires both drains;
a later OPEN state must not invalidate its own tagged rendering, and retired
or expired leases must not render. Do not enable or
deliver the experimental tagged path before those gates.

A rejected/timed-out prepare may already have switched native to its sticky
tagged state. The Dart coordinator must recover via a fresh tagged Natural
generation or explicit owner retirement; it must never infer that V1 or input
is safe just because an acknowledgement was lost. Also route cursors into the
actual tagged Flutter layer: current handsInFront/maskRunning policy cannot
silently omit them while the tagged native overlay is disabled.
