# R23: geometry strip transport without activation

The existing four-cell legacy marker remains the only marker emitted by the
shell. This change implements the optional six-cell marker in the actual
Flutter painter and native GLES readback path. Its first four words preserve
the pose timestamp and 24-bit sequence (including the VR privacy marker);
two additional RGB words encode the 48-bit geometry generation. V2 has a
distinct magic word and requires positive timestamp and generation.

Native samples all six cells of the *latched* texture, decodes the first four
only for recognized V1, and keeps the original four-cell exclusion rectangle
for V1. For tagged V2, both display and recording reserve six cells. Tagged
UI is blocked from legacy compositing, even for malformed V2; corrupt data
after a tagged frame cannot implicitly re-enable it. Every newly latched UI
requires a valid legacy decode to present in legacy mode; zero legacy pose
still permits head-locked UI as before. V2 magic has a distant bit pattern
from V1. Future tagged mode must also disable legacy admission explicitly. No new geometry can
become active through this path. Actual prepare, exact frame/owner matching,
EGL presentation receipts, and input/lifecycle barriers are still required.

The shared TSV fixture is decoded by Java and round-tripped by Dart; it covers
both unequal 24-bit halves, maximum 48-bit values, and the carry boundary.
The real GLES strip shader is exercised on a Mesa EGLImage-backed external
texture for exact 6-pixel readback. This is not a hardware-buffer acquisition,
mobile GPU, or optical validation. Legacy VR privacy marker and normal rendering
behavior are retained. No changes to actual camera acquisition, lens
calibration, or frame pacing; no release candidate.
