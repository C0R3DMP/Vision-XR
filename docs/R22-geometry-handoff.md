# R22: tagged camera geometry handoff, policy stage

This branch introduces the independent Dart and Java transaction policies only.
No live compositor, renderer, input route, preset, application UI, or default is
changed. The R21 native bridge rejection stays in effect. This is not a phone
release or evidence of physical optical coverage.

## Contract

A new geometry needs a monotonically increasing 48-bit generation, the exact
native framebuffer/source owner and render-loop ticket, the camera basis
(epoch and revision), and a mode. Use the same immutable scene for the world
and head-locked rows, and bind the tag to the actual latched UI buffer. Input
must be cancelled/frozen **before** the prepare request. After native
acknowledges preparation, Flutter may draw that tagged geometry; it may not
enable input yet.

On the GL owner, authorize only a matching tagged UI latch with a valid pose
and fresh matching camera. A single-use draw ticket must still be valid
immediately before EGL swap; only a successful swap may issue a receipt.
Recheck ownership when dispatching the receipt. In Dart, only the exact
pending/committed generation and an increasing latch ordinal can admit
input. Camera timestamp is nondecreasing within a camera basis. Local clock
must be monotonic. Failed/old/superseded receipts cannot open input; deadline
expiry and owner/camera change block. Rollback is a new Natural generation
with the same protocol. Exhaustion fails closed. An old frame must never be
paired with new geometry; fallback must be a verified compatible scene or a
neutral safe background, not fabricated live imagery.

## Remaining integration

* V2 strip: six RGB cells (distinct magic, pose low/high 24-bit, original
  sequence/virtual bit, generation low/high 24-bit). Update FBO width,
  decoder, cell shader, and strip exclusion together; validate both languages
  against common fixtures. V1 is only legacy idle Natural, not a candidate.
* Carry immutable parameters including explicit camera-center tangent,
  calibration revision and source/layout/lens/environment session identity.
  Tie the actual latched texture's identity to the GL owner and generation.
* Wire prepare acknowledgement and successful presentation receipt through
  platform bridge; retire before releasing the texture. Add bounded timeout
  rollback/exit and all-pointer cancellation/interlock before activation.
* Test actual EGL failure, mode/source transitions, lifecycle, held
  pinch/mouse/touch, stale queued wheel/press, and renewed input when exact
  geometry becomes visible. Only then consider activating camera-frustum
  mode on measured optics. Do not stretch or repeat uncaptured pixels.

The policies in this stage intentionally do not claim to perform a real swap,
physically track a hand, or open a camera. They make the assumptions explicit
and testable before integration. HyperXR is a conceptual reference only;
no source code has been copied.
