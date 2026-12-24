import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/hand_tunables.dart';
import 'package:orion_vision/core/input.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'synthetic_hand.dart';

/// The pinch near the camera, after my
/// note of 2026-11-17 on build fd47deb: "I'm pinching but it does not detect
/// it as a pinch". My session b34333bb had the hand nearer than 25 cm in
/// 436 of 455 hand frames; the presses there read 0.25 to 0.30 against the
/// 0.30 threshold and runs of hovers read 0.30 to 0.39 with no press.
///
/// Synthetic hands with MediaPipe-like noise, and replays of my logged
/// gesture rows (test/hands/fixtures/pinch_rows_2026-11-17.json). The rows
/// are events (a hover row when the target changes, a row per press and
/// release), not every frame, so the replay rates are a proxy: each row
/// becomes a short synthetic sequence that reaches the logged ratio at the
/// logged depth.

const k = CameraIntrinsics(fx: 417.0, fy: 417.0, cx: 320, cy: 180, width: 640, height: 360);

final double palm = (SynthHand.joints(0)[Lm.middleMcp] - SynthHand.joints(0)[Lm.wrist]).length;

double tipsAt(double p) {
  final j = SynthHand.joints(p);
  return (j[Lm.thumbTip] - j[Lm.indexTip]).length;
}

/// The pinch amount whose tips read [ratio] hand sizes apart.
double amountForRatio(double ratio) {
  final m = ratio * palm;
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

/// The rules before this change: no near-camera allowance, no contact by
/// motion.
HandTunables oldRules() => HandTunables()
  ..pinchMotion = false
  ..pinchNearBoostRatio = 0;

/// A ratio script: (ms, ratio) points, linear between them, at [depth] m.
({int presses, int motion, double minRatio}) run(
  List<(double, double)> script, {
  required double depth,
  required HandTunables t,
  int hz = 14,
  int seed = 1,
  double imageNoisePx = 0.8,
  double worldNoiseM = 0.0015,
}) {
  final hub = InputHub();
  final tracker = HandTracker(hub, tunables: t, drawIntrinsics: (w, h) => k.scaledTo(w, h), nowUs: () => null);
  final b = TrackBuilder(k: k, hz: hz, imageNoisePx: imageNoisePx, worldNoiseM: worldNoiseM, seed: seed);
  final target = Vector3(0.0, -0.08, 1.2);
  final total = script.last.$1;
  var minR = 9.0;
  for (var tMs = 0.0; tMs <= total; tMs += 1000 / hz) {
    var r = script.first.$2;
    for (var i = 1; i < script.length; i++) {
      if (tMs <= script[i].$1) {
        final (t0, r0) = script[i - 1];
        final (t1, r1) = script[i];
        r = t1 == t0 ? r1 : r0 + (r1 - r0) * (tMs - t0) / (t1 - t0);
        break;
      }
    }
    b.emit([b.hand(pinchHead: b.aimPoint(target, depth, b.head), pinch: amountForRatio(r))]);
  }
  for (final f in b.frames) {
    final s = tracker.ingest(f);
    final pr = s.isEmpty ? null : s.first.pinchRatio;
    if (pr != null && pr < minR) minR = pr;
  }
  return (presses: tracker.presses, motion: tracker.motionPresses, minRatio: minR);
}

/// A pinch whose landmarks stop at [floor]: open at [open], close in
/// [closeMs], hold, open again.
List<(double, double)> pinchTo(double floor, {double open = 0.55, double closeMs = 140, double holdMs = 300}) => [
      (0, open),
      (500, open),
      (500 + closeMs, floor),
      (500 + closeMs + holdMs, floor),
      (500 + closeMs + holdMs + 200, open),
      (500 + closeMs + holdMs + 600, open),
    ];

/// A hand that drifts slowly to [level] and stays there (a hover).
List<(double, double)> hoverAt(double level, {double from = 0.60, double approachMs = 1000, double holdMs = 1500}) => [
      (0, from),
      (400, from),
      (400 + approachMs, level),
      (400 + approachMs + holdMs, level),
    ];

void main() {
  test('near the camera a pinch whose tips stop at 0.31 to 0.36 presses (old rules: never), at 8 to 30 Hz', () {
    final rows = <String>[];
    for (final hz in [8, 14, 20, 30]) {
      for (final depth in [0.10, 0.12, 0.15]) {
        for (final floor in [0.31, 0.33, 0.36]) {
          final seed = hz * 31 + (depth * 100).round() + (floor * 100).round();
          final now = run(pinchTo(floor), depth: depth, t: HandTunables(), hz: hz, seed: seed);
          final before = run(pinchTo(floor), depth: depth, t: oldRules(), hz: hz, seed: seed);
          rows.add('$hz Hz ${depth.toStringAsFixed(2)} m floor ${floor.toStringAsFixed(2)}: now ${now.presses} (${now.motion} by motion), before ${before.presses}, min ratio ${now.minRatio.toStringAsFixed(3)}');
          expect(now.presses, 1, reason: rows.last);
          if (floor >= 0.36) expect(before.presses, 0, reason: rows.last);
        }
      }
    }
    // ignore: avoid_print
    print(rows.join('\n'));
  });

  test('no press from hovering: steady, drifting or half closing, near and far, with noise', () {
    final cases = <(String, List<(double, double)>, double)>[];
    for (final depth in [0.10, 0.15, 0.25, 0.45]) {
      // A steady hover at the levels my hovers read (median 0.45 to 0.54).
      for (final level in [0.45, 0.50, 0.55]) {
        cases.add(('hover $level at $depth', hoverAt(level, holdMs: 20000), depth));
      }
      // A slow drift to just above the threshold in force and back.
      final on = depth <= 0.10 ? 0.36 : depth >= 0.20 ? 0.30 : 0.30 + 0.06 * (0.20 - depth) / 0.10;
      cases.add(('drift to ${(on + 0.06).toStringAsFixed(2)} at $depth', [...hoverAt(on + 0.06, approachMs: 1500, holdMs: 1000), (5000, 0.6)], depth));
      // A quick half close that stops well above the threshold.
      cases.add(('half close to ${(on + 0.12).toStringAsFixed(2)} at $depth', pinchTo(on + 0.12), depth));
    }
    final out = <String>[];
    for (final (name, script, depth) in cases) {
      for (final hz in [14, 30]) {
        final r = run(script, depth: depth, t: HandTunables(), hz: hz, seed: name.hashCode & 0xffff);
        out.add('$name m, $hz Hz: ${r.presses} presses (min ratio ${r.minRatio.toStringAsFixed(3)})');
        expect(r.presses, 0, reason: out.last);
      }
    }
    // ignore: avoid_print
    print(out.join('\n'));
  });

  test('far from the camera nothing changes: 0.30 still the threshold, a slow hold at 0.33 does not press', () {
    for (final depth in [0.25, 0.4, 0.6]) {
      final slow = run([(0, 0.6), (400, 0.6), (2400, 0.33), (4000, 0.33)], depth: depth, t: HandTunables(), seed: 5);
      expect(slow.presses, 0, reason: 'slow to 0.33 at $depth m');
      final real = run(pinchTo(0.15), depth: depth, t: HandTunables(), seed: 6);
      expect(real.presses, 1, reason: 'a real pinch at $depth m');
      expect(HandTracker.pressThreshold(HandTunables(), depth), closeTo(0.30, 1e-9));
    }
    expect(HandTracker.pressThreshold(HandTunables(), 0.10), closeTo(0.36, 1e-9));
    expect(HandTracker.pressThreshold(HandTunables(), 0.15), closeTo(0.33, 1e-9));
    expect(HandTracker.pressThreshold(HandTunables()..pinchSensitivity = 'high', 0.10), closeTo(0.39, 1e-9));
    expect(HandTracker.pressThreshold(HandTunables()..pinchSensitivity = 'high', 0.5), closeTo(0.32, 1e-9));
  });

  test('replay of my logged rows (37ecb34a, 54afcfc2, b34333bb): misses and false presses before and after', () {
    final j = jsonDecode(File('test/hands/fixtures/pinch_rows_2026-11-17.json').readAsStringSync()) as Map<String, dynamic>;
    final rows = (j['rows'] as List).cast<Map<String, dynamic>>();
    // A release ends arming: rows within 1.5 s after one are not attempts.
    final ends = <String, List<double>>{};
    for (final r in rows) {
      if (r['k'] == 'tap' || r['k'] == 'drag' || r['k'] == 'cancel') (ends[r['s'] as String] ??= []).add((r['t'] as num).toDouble());
    }
    bool afterRelease(Map<String, dynamic> r) =>
        (ends[r['s']] ?? const []).any((e) => (r['t'] as num) - e >= 0 && (r['t'] as num) - e < 1.5);
    double depthOf(Map<String, dynamic> r) => ((r['d'] as num?)?.toDouble() ?? 0.3).clamp(0.10, 0.6).toDouble();

    final presses = [for (final r in rows) if (r['k'] == 'pinch' && r['r'] != null) r];
    // Near hovers under 0.40, armed: the runs in b34333bb between presses
    // read as attempts that did not press.
    final attempts = [for (final r in rows) if (r['k'] == 'hover' && r['r'] != null && (r['r'] as num) < 0.40 && (r['d'] as num) < 0.15 && !afterRelease(r)) r];
    final hovers = [for (final r in rows) if (r['k'] == 'hover' && r['r'] != null && !attempts.contains(r) && !afterRelease(r)) r];

    final results = <String, (int, int, int)>{};
    String rate(int n, int of) => '$n of $of (${(100 * n / math.max(1, of)).toStringAsFixed(1)}%)';
    final report = <String>[];
    for (final (name, rules) in [('before', oldRules()), ('after', HandTunables()), ('after, high', HandTunables()..pinchSensitivity = 'high')]) {
      var missed = 0, missedAttempts = 0, falseHover = 0, i = 0;
      final falseList = <String>[];
      for (final r in presses) {
        final res = run(pinchTo((r['r'] as num).toDouble()), depth: depthOf(r), t: rules, seed: i++);
        if (res.presses == 0) {
          missed++;
          falseList.add('missed press ${r['s']} r ${r['r']} d ${r['d']}');
        }
      }
      for (final r in attempts) {
        final res = run(pinchTo((r['r'] as num).toDouble(), open: 0.5), depth: depthOf(r), t: rules, seed: i++);
        if (res.presses == 0) {
          missedAttempts++;
          falseList.add('missed attempt ${r['s']} r ${r['r']} d ${r['d']}');
        }
      }
      for (final r in hovers) {
        final res = run(hoverAt((r['r'] as num).toDouble()), depth: depthOf(r), t: rules, seed: i++);
        if (res.presses > 0) {
          falseHover++;
          falseList.add('hover pressed ${r['s']} r ${r['r']} d ${r['d']}');
        }
      }
      report.add('$name: logged presses missed ${rate(missed, presses.length)}; near attempts missed ${rate(missedAttempts, attempts.length)}; '
          'hovers pressed ${rate(falseHover, hovers.length)}${falseList.isEmpty ? '' : ' [${falseList.join('; ')}]'}');
      results[name] = (missed, missedAttempts, falseHover);
    }
    // ignore: avoid_print
    print(report.join('\n'));
    final before = results['before']!, after = results['after']!, high = results['after, high']!;
    // Every logged press still presses.
    expect(after.$1, 0, reason: report[1]);
    expect(high.$1, 0, reason: report[2]);
    // The near attempts: most missed before, most caught now, all with high.
    expect(before.$2, greaterThan(attempts.length ~/ 2), reason: report[0]);
    expect(after.$2, lessThanOrEqualTo(attempts.length ~/ 5), reason: report[1]);
    expect(high.$2, 0, reason: report[2]);
    // No more hovers press than before (the ones that do read under 0.30 or
    // at it, far from the camera, and pressed under the old rules too).
    expect(after.$3, lessThanOrEqualTo(before.$3), reason: report[1]);
  });
}
