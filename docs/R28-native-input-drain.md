# R28: shared native spatial-input drain

The WebView and external-shell routes share an Activity-owned native gate.
A separate native-renderer presentation provider does not exist yet; the
control channel explicitly rejects thaw instead of trusting caller-supplied
geometry or deadlines. Default legacy behavior remains enabled while no
freeze is requested.

The one orion/spatial_input channel returns the native bridge session
(distinct from the EGL window session). A freeze requires that exact session
and a strictly increasing local input epoch, or the same still-frozen epoch
for an idempotent retry. Closing synchronously retires the legacy admission
ticket as well as any previous tagged permit, before any other queued
geometry work could prepare. Web cancels raw and scheduled contacts on
main, revoking callback ownership before sending one CANCEL (never UP).
The Shizuku executor sentinel responds only after all earlier tasks have
returned; queued legacy tasks check their permit and owner before starting.
Already-running shell gestures cannot be interrupted safely; therefore
tagged external input remains disabled, even with a hypothetical open gate.
A timeout is not a drain acknowledgement.

Both exact participant acknowledgements are required. Dart's wrapper rejects
wrong session, stale epoch, nonintegral values, null, incomplete or failed
participant ACK. The runtime can resolve raw CANCEL uncertainty only after
a verified exact native Web drain and no pending cancel futures, then
re-check the complete local Flutter barrier. This is not called by default
and cannot open geometry by itself.

Pure native gate tests cover session/epoch identity, both drains, queued
legacy ticket rejection and a fake executor sentinel, proof freshness and
refresh, expiry and retirement. The actual Web scheduled callbacks check
both their gesture lease and captured native admission before dispatch.
Activity pause/thermal suspension retires tagged admission and cancels
Web input. The native proof policy uses minimum of fresh capture/UI pose
and presentation watchdog and accepts only a Natural-mode tag. An
exact-owner Handler watchdog cancels raw/scheduled Web input on expiry,
including when another method discovered expiry first. Native raw contact
IDs cannot go backwards or be replayed within the same permit. Native
close starts promptly alongside local cancellation; no preparation until
both barriers complete. Production proof transport still needs the actual
tagged EGL presenter, and no tagged external shell input is allowed. No native tagged input is activated here.

This is a spatial gesture barrier, not a way to undo already-executed
JavaScript, text/key operations, navigation or arbitrary external effects.
Independent geometry-insensitive commands are not a presentation receipt.
Full Android compile, actual WebView motion delivery and S21 FE headset
validation remain outstanding.
