import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/hand_tunables.dart';
import 'package:orion_vision/core/input.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'synthetic_hand.dart';

const _deg = math.pi / 180;
const k = CameraIntrinsics(fx: 417.0, fy: 417.0, cx: 320, cy: 180, width: 640, height: 360);

/// The ray's one euro filter against synthetic jittered landmark streams:
/// the jitter of a hand held still (root mean square of the frame to frame
/// change of the ray, degrees, what `hands_jit_deg` measures on the phone)
/// and the lag behind a hand sweeping at 40 degrees a second (ms), at the
/// hand rates the phone runs (12.5 Hz full model on the GPU, 25 Hz lite or
/// CPU) and two landmark noise levels. The grid prints a table; the test
/// holds the shipped settings to their measured figures.
({double jitterDeg, double lagMs}) measure({required double minCutoff, required double beta, required int hz, required double noisePx, int seed = 3, double speed = 40, double sweepDeg = 40}) {
  final t = HandTunables()
    ..rayMinCutoffHz = minCutoff
    ..rayBeta = beta;
  final hub = InputHub();
  final tracker = HandTracker(hub, tunables: t, drawIntrinsics: (w, h) => k.scaledTo(w, h), nowUs: () => null);

  // Held still at 1.2 m, 10 degrees right and 5 down, for 4 s.
  final still = TrackBuilder(k: k, hz: hz, seed: seed, imageNoisePx: noisePx, worldNoiseM: 0.0015);
  final target = directionOfAngles(10 * _deg, -5 * _deg) * 1.2;
  still.hold(target, 4000);
  final dirs = <Vector3>[];
  for (final f in still.frames) {
    final s = tracker.ingest(f);
    if (s.isNotEmpty && s.first.rayDir != null) dirs.add(v3(s.first.rayDir!));
  }
  // The first second settles the filter.
  final settled = dirs.sublist(hz);
  var sum2 = 0.0;
  for (var i = 1; i < settled.length; i++) {
    final a = angleBetween(settled[i - 1], settled[i]) / _deg;
    sum2 += a * a;
  }
  final jitter = math.sqrt(sum2 / (settled.length - 1));

  // A sweep of 40 degrees at 40 degrees a second (an aimed move), then held.
  final tracker2 = HandTracker(InputHub(), tunables: t, drawIntrinsics: (w, h) => k.scaledTo(w, h), nowUs: () => null);
  final move = TrackBuilder(k: k, hz: hz, seed: seed + 1, imageNoisePx: noisePx, worldNoiseM: 0.0015);
  final from = directionOfAngles(-sweepDeg / 2 * _deg, 0) * 1.2;
  move.hold(from, 1000);
  final n0 = move.frames.length;
  final steps = (hz * sweepDeg / speed).round();
  final truth = <Vector3>[];
  for (var i = 1; i <= steps; i++) {
    final yaw = -sweepDeg / 2 + sweepDeg * i / steps;
    final p = directionOfAngles(yaw * _deg, 0) * 1.2;
    truth.add(p);
    move.hold(p, 1000 / hz);
  }
  final errs = <double>[];
  for (var i = 0; i < move.frames.length; i++) {
    final s = tracker2.ingest(move.frames[i]);
    final j = i - n0;
    // The middle half of the sweep: the filter has reached its steady lag.
    if (j >= steps ~/ 4 && j < steps * 3 ~/ 4 && s.isNotEmpty && s.first.rayDir != null) {
      errs.add(angleBetween(v3(s.first.rayDir!), truth[j]) / _deg);
    }
  }
  final meanErr = errs.reduce((a, b) => a + b) / errs.length;
  return (jitterDeg: jitter, lagMs: meanErr / speed * 1000);
}

void main() {
  test('one euro grid: jitter held still against lag in a sweep (prints the table)', () {
    final rows = <String>[];
    for (final hz in [12, 25]) {
      for (final noise in [1.0, 2.0]) {
        for (final mc in [0.8, 1.4, 2.0, 3.0]) {
          for (final beta in [0.01, 0.035, 0.07, 0.15]) {
            final m = measure(minCutoff: mc, beta: beta, hz: hz, noisePx: noise);
            rows.add('$hz Hz noise ${noise}px minCutoff $mc beta $beta: jitter ${m.jitterDeg.toStringAsFixed(3)} deg, lag ${m.lagMs.toStringAsFixed(0)} ms');
          }
        }
      }
    }
    // ignore: avoid_print
    print(rows.join('\n'));
  });

  test('slow aiming: lag at 5 degrees a second', () {
    final rows = <String>[];
    for (final hz in [12, 25]) {
      for (final (mc, beta) in [(1.4, 0.035), (0.8, 0.15), (1.0, 0.1), (1.0, 0.15), (1.2, 0.1)]) {
        final slow = measure(minCutoff: mc, beta: beta, hz: hz, noisePx: 1.5, speed: 5, sweepDeg: 10);
        final fast = measure(minCutoff: mc, beta: beta, hz: hz, noisePx: 1.5);
        rows.add('$hz Hz minCutoff $mc beta $beta: jitter ${fast.jitterDeg.toStringAsFixed(3)} deg, lag at 40 deg/s ${fast.lagMs.toStringAsFixed(0)} ms, '
            'at 5 deg/s ${slow.lagMs.toStringAsFixed(0)} ms');
      }
    }
    // ignore: avoid_print
    print(rows.join(' | '));
  });

  test('the shipped ray filter: jitter and lag at the phone\'s rates', () {
    final t = HandTunables();
    for (final hz in [12, 25]) {
      final raw = measure(minCutoff: 1000, beta: 0, hz: hz, noisePx: 1.5);
      final m = measure(minCutoff: t.rayMinCutoffHz, beta: t.rayBeta, hz: hz, noisePx: 1.5);
      // ignore: avoid_print
      print('$hz Hz, 1.5 px: unfiltered jitter ${raw.jitterDeg.toStringAsFixed(3)} deg lag ${raw.lagMs.toStringAsFixed(0)} ms; '
          'shipped (${t.rayMinCutoffHz} Hz, beta ${t.rayBeta}) jitter ${m.jitterDeg.toStringAsFixed(3)} deg lag ${m.lagMs.toStringAsFixed(0)} ms');
      expect(m.jitterDeg, lessThan(raw.jitterDeg * 0.6), reason: 'the filter takes out at least 40% of the jitter');
      expect(m.lagMs, lessThan(120), reason: 'an aimed sweep stays within 120 ms');
    }
  });

  test('a hands_tunables.json saved with the old ray defaults gets the new ones; a real choice is kept', () {
    final old = HandTunables()..apply({'rayMinCutoffHz': 1.4, 'rayBeta': 0.035});
    expect(old.rayMinCutoffHz, HandTunables.rayMinCutoffDefault);
    expect(old.rayBeta, HandTunables.rayBetaDefault);
    final chosen = HandTunables()..apply({'rayMinCutoffHz': 2.0, 'rayBeta': 0.035});
    expect(chosen.rayMinCutoffHz, 2.0);
    expect(chosen.rayBeta, 0.035);
  });

  test('taps at 12 Hz with 2 px noise: nine presses, each stays a tap (ray travel under the press slop)', () {
    final rows = <String>[];
    for (final (mc, beta) in [(1.4, 0.035), (HandTunables.rayMinCutoffDefault, HandTunables.rayBetaDefault)]) {
      final t = HandTunables()
        ..rayMinCutoffHz = mc
        ..rayBeta = beta;
      final tracker = HandTracker(InputHub(), tunables: t, drawIntrinsics: (w, h) => k.scaledTo(w, h), nowUs: () => null);
      final b = TrackBuilder(k: k, hz: 12, seed: 9, imageNoisePx: 2.0, worldNoiseM: 0.002);
      final targets = [
        for (final y in [-15.0, 0.0, 15.0])
          for (final p in [-8.0, 0.0, 8.0]) directionOfAngles(y * _deg, p * _deg) * 1.2,
      ];
      for (final target in targets) {
        b.tap(target);
      }
      Vector3? down;
      final travels = <double>[];
      final aims = <double>[];
      var was = false;
      var ti = 0;
      for (final f in b.frames) {
        final s = tracker.ingest(f);
        final now = s.isNotEmpty && s.first.pinching;
        if (now && !was) {
          down = v3(s.first.pressRayDir ?? s.first.rayDir!);
          aims.add(angleBetween(down, targets[math.min(ti, targets.length - 1)]) / _deg);
          ti++;
        }
        if (!now && was && down != null && s.isNotEmpty && s.first.rayDir != null) travels.add(angleBetween(down, v3(s.first.rayDir!)) / _deg);
        was = now;
      }
      final maxTravel = travels.isEmpty ? 0.0 : travels.reduce(math.max);
      final maxAim = aims.isEmpty ? 0.0 : aims.reduce(math.max);
      rows.add('$mc Hz beta $beta: ${tracker.presses} presses, aim max ${maxAim.toStringAsFixed(2)} deg, '
          'ray travel down to up max ${maxTravel.toStringAsFixed(2)} deg (slop ${t.pressSlopDeg})');
      expect(tracker.presses, targets.length);
      expect(maxTravel, lessThan(t.pressSlopDeg));
      expect(maxAim, lessThan(1.0));
    }
    // ignore: avoid_print
    print(rows.join(' | '));
  });

  test('the ray filter choice: previous survives a save, numbers set over adb make it custom', () {
    final t = HandTunables()..set('rayFilter', 'previous');
    expect(t.rayMinCutoffHz, HandTunables.rayMinCutoffPrevious);
    final back = HandTunables()..apply(t.toJson());
    expect(back.rayFilter, 'previous');
    expect(back.rayBeta, HandTunables.rayBetaPrevious);
    back.set('rayMinCutoffHz', '2.5');
    expect(back.rayFilter, 'custom');
    expect(back.rayMinCutoffHz, 2.5);
    back.set('rayFilter', 'new');
    expect(back.rayMinCutoffHz, HandTunables.rayMinCutoffDefault);
  });
}
