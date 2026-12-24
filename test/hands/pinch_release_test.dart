import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/hand_tunables.dart';
import 'package:orion_vision/core/input.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'synthetic_hand.dart';

/// The pinch in hand-size units, after my
/// note of 2026-11-17: "the pinching is not precise ... even when I open my
/// fingers a little wider than closed it does not release the pinch until I
/// open them much more widely". Synthetic hands with MediaPipe-like noise at
/// 0.2 to 0.6 m and at the rates the phone runs (8 to 30 Hz).

const k = CameraIntrinsics(fx: 417.0, fy: 417.0, cx: 320, cy: 180, width: 640, height: 360);

/// The true tip distance (metres) of the synthetic hand at pinch amount [p].
double tipsAt(double p) {
  final j = SynthHand.joints(p);
  return (j[Lm.thumbTip] - j[Lm.indexTip]).length;
}

/// The synthetic hand's size the ratio uses (wrist to middle knuckle).
final double palm = (SynthHand.joints(0)[Lm.middleMcp] - SynthHand.joints(0)[Lm.wrist]).length;

/// The pinch amount whose tips are [m] apart (bisection; the distance falls
/// as the amount grows).
double amountFor(double m) {
  var lo = 0.0, hi = 1.0;
  for (var i = 0; i < 60; i++) {
    final mid = (lo + hi) / 2;
    if (tipsAt(mid) > m) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return (lo + hi) / 2;
}

({HandTracker tracker, InputHub hub}) _tracker([HandTunables? t]) {
  final hub = InputHub();
  return (
    tracker: HandTracker(hub, tunables: t, drawIntrinsics: (w, h) => k.scaledTo(w, h), nowUs: () => null),
    hub: hub,
  );
}

class PinchRun {
  PinchRun(this.states, this.truth);
  final List<HandState?> states;
  final List<double> truth; // true tip distance per frame, metres

  int get presses {
    var n = 0;
    for (var i = 0; i < states.length; i++) {
      final now = states[i]?.pinching ?? false;
      final before = i > 0 && (states[i - 1]?.pinching ?? false);
      if (now && !before) n++;
    }
    return n;
  }

  int get releases {
    var n = 0;
    for (var i = 1; i < states.length; i++) {
      if ((states[i - 1]?.pinching ?? false) && !(states[i]?.pinching ?? false)) n++;
    }
    return n;
  }
}

/// Approach open, close to [closedM] over 130 ms, hold [holdMs], then open at
/// [openMps] (tip distance per second) up to the open hand.
PinchRun openClose({
  required int hz,
  required double depth,
  required double closedM,
  double holdMs = 600,
  double openMps = 0.05,
  double imageNoisePx = 0.8,
  double worldNoiseM = 0.0015,
  int seed = 3,
  HandTunables? t,
}) {
  final (:tracker, :hub) = _tracker(t);
  final b = TrackBuilder(k: k, hz: hz, imageNoisePx: imageNoisePx, worldNoiseM: worldNoiseM, seed: seed);
  final target = Vector3(0.02, -0.05, 1.2);
  final truth = <double>[];
  void at(double p) {
    b.emit([b.hand(pinchHead: b.aimPoint(target, depth, b.head), pinch: p)]);
    truth.add(tipsAt(p));
  }

  final pc = amountFor(closedM);
  for (var i = 0; i < (0.4 * hz).round(); i++) {
    at(0);
  }
  final nClose = math.max(1, (0.13 * hz).round());
  for (var i = 1; i <= nClose; i++) {
    at(pc * i / nClose);
  }
  for (var i = 0; i < (holdMs / 1000 * hz).round(); i++) {
    at(pc);
  }
  // Open at a steady speed of the tips.
  var m = closedM;
  final step = openMps / hz;
  while (m < 0.09) {
    m = math.min(0.09, m + step);
    at(amountFor(m));
  }
  for (var i = 0; i < (0.2 * hz).round(); i++) {
    at(0);
  }
  final states = [for (final f in b.frames) () {
    final s = tracker.ingest(f);
    return s.isEmpty ? null : s.first;
  }()];
  return PinchRun(states, truth);
}

void main() {
  test('the release follows how closed the fingers were: 1.6 times the closed distance, within 2 frames, 0.2 to 0.6 m, 8 to 30 Hz', () {
    final rows = <String>[];
    for (final hz in [8, 15, 20, 30]) {
      for (final depth in [0.2, 0.3, 0.45, 0.6]) {
        for (final closedM in [0.011, 0.015, 0.020]) {
          final r = openClose(hz: hz, depth: depth, closedM: closedM, seed: hz * 100 + (depth * 100).round());
          expect(r.presses, 1, reason: '$hz Hz, ${depth}m, closed ${closedM * 100} cm: one press');
          expect(r.releases, 1, reason: '$hz Hz, ${depth}m, closed ${closedM * 100} cm: one release');
          final pressed = r.states.indexWhere((s) => s?.pinching ?? false);
          final released = r.states.indexWhere((s) => !(s?.pinching ?? true), pressed);
          // The first frame the fingers are 1.6 times the closed distance apart.
          final crossing = r.truth.indexWhere((m) => m > 1.6 * closedM, pressed);
          final atRelease = r.truth[released];
          rows.add('$hz Hz ${depth.toStringAsFixed(2)} m closed ${(closedM * 100).toStringAsFixed(1)} cm: '
              'released at ${(atRelease * 100).toStringAsFixed(2)} cm (${(atRelease / closedM).toStringAsFixed(2)}x), '
              '${released - crossing} frames after 1.6x');
          expect(released - crossing, lessThanOrEqualTo(2), reason: rows.last);
          // Not before the fingers opened: at least 1.25 times the closed distance.
          expect(atRelease, greaterThan(1.25 * closedM), reason: rows.last);
        }
      }
    }
    // ignore: avoid_print
    print(rows.join('\n'));
  });

  test('a fast opening releases before the threshold, in one frame at 8 Hz', () {
    for (final hz in [8, 20]) {
      final r = openClose(hz: hz, depth: 0.3, closedM: 0.012, openMps: 0.35, seed: 5);
      final pressed = r.states.indexWhere((s) => s?.pinching ?? false);
      final released = r.states.indexWhere((s) => !(s?.pinching ?? true), pressed);
      final started = r.truth.indexWhere((m) => m > 0.0125, pressed);
      // ignore: avoid_print
      print('fast open at $hz Hz: released ${released - started} frames after the fingers started opening, '
          'at ${(r.truth[released] * 100).toStringAsFixed(2)} cm');
      expect(released - started, lessThanOrEqualTo(hz <= 10 ? 1 : 2));
    }
  });

  test('a noisy 5 s drag at 0.3 m with a relaxing grip does not release', () {
    for (final hz in [15, 20, 30]) {
      final (:tracker, :hub) = _tracker();
      final b = TrackBuilder(k: k, hz: hz, imageNoisePx: 1.0, worldNoiseM: 0.002, seed: 11 + hz);
      final from = Vector3(-0.3, 0, 1.2), to = Vector3(0.35, 0.1, 1.2);
      b.hold(from, 400, depth: 0.3);
      b.pinchTo(from, 0, 1, 130, depth: 0.3);
      // The grip relaxes from 1.1 to 1.4 cm (1.27x) while the hand sweeps.
      final n = 5 * hz;
      final pTight = 1.0, pLoose = amountFor(0.014);
      for (var i = 0; i < n; i++) {
        final f = i / n;
        final p = pTight + (pLoose - pTight) * f;
        final aim = from + (to - from) * f;
        b.emit([b.hand(pinchHead: b.aimPoint(aim, 0.3, b.head), pinch: p)]);
      }
      final states = [for (final f in b.frames) tracker.ingest(f)];
      final pressedAt = states.indexWhere((s) => s.isNotEmpty && s.first.pinching);
      expect(pressedAt, greaterThan(0));
      final dropped = states.skip(pressedAt).where((s) => s.isEmpty || !s.first.pinching).length;
      expect(dropped, 0, reason: '$hz Hz: the drag held');
      expect(tracker.presses, 1);
    }
  });

  test('a slow open and close around the thresholds gives exactly one press and one release', () {
    for (final hz in [8, 20, 30]) {
      final (:tracker, :hub) = _tracker();
      final b = TrackBuilder(k: k, hz: hz, imageNoisePx: 0.8, worldNoiseM: 0.0015, seed: 40 + hz);
      final target = Vector3(0, -0.05, 1.2);
      b.hold(target, 400, depth: 0.35);
      // Close slowly from open to 1.2 cm over 1.5 s, hold, open slowly to 3 cm over 1.5 s.
      final n = (1.5 * hz).round();
      final pc = amountFor(0.012), po = amountFor(0.030);
      for (var i = 1; i <= n; i++) {
        b.emit([b.hand(pinchHead: b.aimPoint(target, 0.35, b.head), pinch: pc * i / n)]);
      }
      b.hold(target, 400, pinch: pc, depth: 0.35);
      for (var i = 1; i <= n; i++) {
        b.emit([b.hand(pinchHead: b.aimPoint(target, 0.35, b.head), pinch: pc + (po - pc) * i / n)]);
      }
      // Hover there (the fingers 3 cm apart) for a second: no new press.
      b.hold(target, 1000, pinch: po, depth: 0.35);
      final states = [for (final f in b.frames) tracker.ingest(f)];
      var releases = 0;
      for (var i = 1; i < states.length; i++) {
        final was = states[i - 1].isNotEmpty && states[i - 1].first.pinching;
        final now = states[i].isNotEmpty && states[i].first.pinching;
        if (was && !now) releases++;
      }
      expect(tracker.presses, 1, reason: '$hz Hz');
      expect(releases, 1, reason: '$hz Hz');
    }
  });

  test('the ratio is the same for the same fingers near and far (the hand size cancels)', () {
    final ratios = <double>[];
    for (final depth in [0.2, 0.3, 0.45, 0.6]) {
      final (:tracker, :hub) = _tracker();
      final b = TrackBuilder(k: k, hz: 20);
      final target = Vector3(0, 0, 1.2);
      b.hold(target, 300, pinch: amountFor(0.02), depth: depth);
      final s = [for (final f in b.frames) tracker.ingest(f)].last.first;
      ratios.add(s.pinchRatio!);
    }
    // ignore: avoid_print
    print('2 cm apart at 0.2, 0.3, 0.45, 0.6 m: ${ratios.map((r) => r.toStringAsFixed(3)).join(', ')} (true ${(0.02 / palm).toStringAsFixed(3)})');
    for (final r in ratios) {
      expect(r, closeTo(0.02 / palm, 0.02));
    }
  });

  test('pinchMode=metres keeps the earlier fixed thresholds (the off switch)', () {
    final t = HandTunables()..pinchMode = 'metres';
    // Closed at 1.5 cm, opened slowly to 3.5 cm: the old release (4.2 cm) is
    // never reached; the ratio machine releases at 2.4 cm.
    final old = openClose(hz: 20, depth: 0.35, closedM: 0.015, t: t);
    expect(old.presses, 1);
    final pressed = old.states.indexWhere((s) => s?.pinching ?? false);
    final released = old.states.indexWhere((s) => !(s?.pinching ?? true), pressed);
    expect(old.truth[released], greaterThan(0.042));
    final now = openClose(hz: 20, depth: 0.35, closedM: 0.015);
    final p2 = now.states.indexWhere((s) => s?.pinching ?? false);
    final r2 = now.states.indexWhere((s) => !(s?.pinching ?? true), p2);
    // ignore: avoid_print
    print('closed 1.5 cm, opened slowly: metres mode released at ${(old.truth[released] * 100).toStringAsFixed(1)} cm, '
        'ratio mode at ${(now.truth[r2] * 100).toStringAsFixed(1)} cm');
    expect(now.truth[r2], lessThan(0.027));
  });
}
