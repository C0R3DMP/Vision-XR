# R25: geometry input lease and binding cancellation

This revision connects a per-runtime input fence and a forwarded-contact
ledger to the actual OrionBinding dispatch path and MouseInputScope. Legacy
input remains enabled by default; there is no code that begins a tagged
geometry transition yet.

Once a future coordinator begins a freeze, input closes synchronously.
The lease identity/monotonic epoch fences delayed callbacks. Actual Flutter
pointer cancellation is deferred past the current dispatch, not replaced by
an UP: the ledger tracks right-eye replay and mouse-router output as well as
direct pointers, and checks ownership before cancelling each one. A fresh
contact must begin in the new lease; late movement/up from an old contact
does not reach hit testing. Reused pointer IDs also require a non-regressing
timestamp for movement/up. Mouse and raw-touch cancellation remain possible. Framework pointer-only
CANCEL is normalized to stored device/kind/position before remapping.
Drain ownership is rechecked after reentrant callbacks; contact identity
prevents an old drain from cancelling a replacement with a reused ID.
A same-device CANCEL is allowed to abort a contact even without a timestamp.

The fence does not open unless Flutter, WebView and external drains are
acknowledged for the exact lease, the current scene and actual geometry
presentation agree, and both native thaw acknowledgements match. It checks
freshness before dispatch and reevaluates the earliest of the camera, UI pose
and receipt watchdog deadlines. A new receipt may extend a valid lease;
an old callback cannot reopen a newer one. Loss of clock/time/ownership
fails closed. The binding/mouse drain alone deliberately never acknowledges
the entire Flutter or native barrier.

Remaining before activation: hand/gaze/assistant timers, WindowInteraction,
WM entrypoints, WebView raw/scheduled cancellation and Shizuku queue drain,
all in one coordinated freeze. Real producer-owned camera frame stamp and
tagged Natural actual presentation must also be wired. This revision is not
proof that native window input, physical keyboard/accessibility or camera
geometry is fixed. No test APK or default tagged path.
