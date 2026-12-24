# R26: producer-owned camera frame provenance

The legacy protocol carried revision "1" independently in calibration, hand
basis and MainActivity presentation messages. It meant one immutable basis
per epoch, not a measurement of arbitrarily changing calibration. Preserve
that protocol, but create the basis once from the producer's actual validated
projection and immutable rotation/output/camera identity. Each native color
submission receives a distinct immutable stamp, with the same basis and its
actual capture time. The bounded frame store rejects duplicate recently submitted timestamps
across resets, foreign bases and old-epoch publication/discard. A GL-owned
latch snapshot resolves the stamp only at an actual newly latched buffer;
it never re-resolves an unchanged texture after a timestamp appears or an
epoch resets. A stale callback cannot reset
a generation after pause/stop retires it.

The compositor freezes the original latch stamp and projection-owner reference
through draw, successful swap and main-thread acknowledgement; it does not
construct a revision or re-look up a different owner's projection. Current
legacy projection receipts still mean the accepted camera basis was swapped
(even in privacy-preserving VR); they are **not** the future tagged Natural
visible camera/world UI receipt.

Hand inference snapshots exact CPU/texture intrinsics from the same submitted
frame (only on wanted inference), not the periodic diagnostics cache. The
cached source remains a legacy fallback when exact intrinsics are unavailable;
no calibrated hand basis is claimed then. Native and Dart require matching
input epoch/revision and capture; native mask resets on basis revision change.
Hidden-camera cadence can still have valid hand samples without a simultaneous
color stamp. One revision per epoch remains deliberate: an independently
observed changed projection would need a coordinated new epoch; this change
does not prove ARCore's dynamic optical profile or actual headset coverage.

Nine pure host tests cover immutable basis/stamps, late pause reset,
duplicate/evicted/foreign stamps, delayed unchanged latch, exact hand revision/capture, hidden-color
basis, inactive hand owner and stale hand ordering. Full Android build/field performance remain
to be checked. No frustum activation, UI changes or new trial APK.
