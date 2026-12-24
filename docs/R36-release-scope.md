# R36: default camera compositor release scope

R35's exact private build passed 351 Flutter tests and all 158 JVM tests, including the repaired cross-host ONNX model reference gate. Android Lint then rejected the dormant R34 trial recovery's legacy Activity Back override (GestureBackNavigation). The tagged trial has no production caller and its platform Back behavior was never device-verified.

This release restores the R33/R32 dormant tagged input lifecycle and removes only the never-activated R34 experimental trial entry/recovery plumbing and corresponding new tests from the release branch. The R34 experimental design remains available on its own draft branch for future real-device recovery work; do not activate it until Android-owned Back is verified across API levels.

Retained: R33 real camera rays beyond the old UI crop, existing R32 default behavior, R34 read-only coverage estimates, and R35 exact ONNX precision gate. No production zoom, lens geometry, UI layout, input threshold, camera model, or dependency changes. No lint suppression. A full private gate and original-key signing are required before user delivery. Physical headset coverage and performance are still unverified.
