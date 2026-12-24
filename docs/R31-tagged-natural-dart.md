# R31 — full-shell Natural preparation coordinator (dormant)

No default activation or user-facing experimental toggle is introduced, and
native thaw remains unavailable. The complete application continues to use
V1 until an explicit internal attempt. The coordinator uses the existing
GeometryTransaction, SpatialInputFence, local/native drain and monotonic clock.

- Freeze admission synchronously and wait for both native participant ACKs
  and the complete Flutter barrier, then read the actual native EGL owner.
  Require the same observed calibrated, camera-mode full-shell scene and
  acknowledged native params signature. Reject malformed, coerced, stale
  bridge, epoch, generation, revision, owner or mode values.
- Bind a monotonically increasing Natural generation. Reuse only the actual
  same owner/basis, never reset generations after a failed prepare. An exact
  prepared ACK is required before the shell emits a V2 strip; one cached scene
  object and generation cover both eye/world and headlocked layers. Geometry
  tag changes do not cause an incidental native params update.
- Validate actual native receipt only for the rendered exact scene and lease.
  Deadlines, camera/pose freshness and receipt order are checked again; only
  this receipt can populate presentedInputSceneTag. No path calls openExact
  or accepts a fabricated receipt as native thaw.
- On scene/source/privacy/layout changes, lost renderer, lifecycle, timeout
  or clock failure, abort, cancel the watchdog and remain input-closed. A lost
  prepare ACK may already have switched native to tagged mode; a V1 strip
  after failure is not a rollback. A new explicit attempt must freeze/drain
  again and mint a higher generation.
- Keep native hand matte but suppress the native pointer/hints for tagged
  attempts. The same Dart scene places future tagged cursor layers; while
  input is closed no stale pointer is drawn, including headlocked and mouse.

Tests cover strict transport fields, actual complete drain before prepare,
delayed ACK, matching rendered scene and receipt, stale/wrong receipt,
superseded scene, fresh-generation recovery and expiry without thaw.
The prior native tests execute the actual renderer policy; physical display
and input are not yet verified. The next stage must implement native exact
render-lease transition from FROZEN to OPEN using the stored actual GL receipt
and real refresh/invalidation. Any loss of an open lease must close native
admission immediately, not wait for its expiry. Do not activate until the
full end-to-end tests and both native/Flutter gates pass.

The coordinator's ownership predicate intentionally requires a closed lease
in this presentation-only stage. Before adding thaw, split its render-owner
predicate from prepare's frozen/drained check so the exact opened lease can
keep rendering. A real full-shell device/widget exercise is still required;
the coordinator and channel fixtures do not establish physical visibility.
