# R27: complete local spatial producer drain

This adds the remaining Dart side of the geometry-input barrier on top of
R25's actual binding/mouse ledger. The default remains legacy; no tagged
geometry transition is activated by this revision.

After the fence closes, the runtime defers cancellation until outside the
current event dispatch, then cancels fake/live hand contacts, held pinch,
poke/scale, gaze/assistant ownership, window interaction hold/drag,
raw WebView touches and pending local native taps, and the actual
binding/mouse ledger. Raw cancels issued before or during freeze are tracked
until completion, including concurrent/superseded drains; uncertain cancellation
fails closed. The runtime coalesces same-lease drains and serializes later
leases behind outstanding cancels. The Flutter acknowledgement is issued only for the
still-current closed lease after all local drains have completed. No
native WebView scheduled-action or Shizuku executor acknowledgement is
implied by this result.

Hand samples in tagged mode require positive monotonic capture time
strictly after the exact thaw and inside the freshness window. The hand
synthesizer requires fresh open/warmup before rearming a held pinch.
Synthetic debug/replay input is not accepted in tagged mode. Assistant
tap/drag callbacks keep the original lease across delays; cancellation
is a CANCEL rather than an UP. Window hold and scroll resolver callbacks
also retain the exact original lease. Window-manager raw web and native
contacts retain a lease, contact identity and window lifetime, with independent
entry checks so stale releases or cancels cannot terminate a newer contact. A content cancel resets local
ownership before awaiting the bridge.

Tests exercise real Flutter GestureDetector/HoverTarget contact and
repeat cancellation, held pinch across thaw, assistant delayed tap and
drag, live capture boundary, and mocked WebView raw-contact paths with
concurrent/failed cancels, legacy cancel in flight, and stale tagged tokens.
These are not proof of a native Android gesture queue drain, physical
keyboard/accessibility gating, or physical hand tracking. The separate
native WebView/Shizuku fences and actual tagged Natural presentation
remain necessary before any tagged mode is enabled.
