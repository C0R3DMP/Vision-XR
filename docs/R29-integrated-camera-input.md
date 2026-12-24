# R29 — integrate camera provenance and input barriers

This intentionally stacks the validated R26 camera frame-stamp changes onto the
R28 native input-drain branch, without activating tagged presentation or changing
the default rendering mode. R26's Dart receiver additionally requires the
projection input revision; R28's Dart/native drain, window ownership and
admission behavior remain intact.

The R26 exact-source private CI retry passed all 131 Android JVM tests, 316
Flutter tests, lint, instrumentation compilation and release-candidate
verification. Its prior attempt failed the unchanged ONNX hand landmark
reference-crop parity assertion; the cause has not been established. The
threshold stays unchanged. This integration must finish its own full gates;
failed JVM XML reports should be preserved privately for diagnosis.

The build host regression list includes both camera-stamp and input gate tests.
The dependency download may fall back to the alternate Maven Central endpoint
when the primary fails; independent pinned SHA-256 checks precede use of
downloaded artifacts, and a mismatch fails closed. R28 public source CI received
HTTP 429 during dependency fetch, not a reported test assertion failure.

No source proof is fabricated from Flutter, no native thaw is enabled, and no
claim of physical S21 FE tracking, optical coverage or final APK readiness is
made. The next step is exact actual presented proof tied to the prepared
session, committed scene and camera frame, then physical verification.

Independent review found an avoidable camera dropout when a captured stamp
was evicted from the 16-entry producer lookup history. R29 retains already
resolved immutable latch provenance until explicit discard or basis retirement;
new latches still require the exact lookup. Per-basis timestamps must advance
monotonically, preventing an old timestamp from relabeling a buffer after the
duplicate history expires. The existing calibrated capture-age limit stays
unchanged; no stale-tagged proof can bypass it. Legacy projection notices are
not used as input-thaw receipts.
