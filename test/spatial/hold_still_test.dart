import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/head_tracker.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/spatial.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

/// The hold while still, the return that never moves the head, and the
/// leash, against my session a6b2bb39
/// (2026-11-18, seated the whole time): ARCore, tracking at 30 Hz in a dim
/// room, walked the head from (0, 0, 0) to (2.15, 0.81, -7.55) m and the
/// World windows ended 5 to 7 m away.

/// ARCore's display oriented camera pose (column major) for a yaw (radians,
/// the app's: positive to the right) and an ARCore position (z backward).
List<double> _arPose(double yaw, Vector3 p) {
  final a = -yaw;
  final c = math.cos(a), s = math.sin(a);
  return [c, 0, -s, 0, 0, 1, 0, 0, s, 0, c, 0, p.x, p.y, p.z, 1];
}

/// An app world position as ARCore's (z flipped).
Vector3 _toAr(Vector3 app) => Vector3(app.x, app.y, -app.z);

/// The tracker with the phone's defaults (SpatialSettings): 15 frames to
/// settle, 6 cm a frame, the hold and the return hold on.
HeadTracker _tracker({bool hold = true}) => HeadTracker(InputHub())
  ..aligner.mount = null
  ..warpPassthrough = true
  ..syncToFrame = false
  ..stableFrames = 15
  ..maxStepM = 0.06
  ..reanchorM = 0.15
  ..reanchorDeg = 5
  ..holdWhileStill = hold
  ..holdOnReturn = hold;

/// Seated (the phone on the head, no walking) and walking, as the motion
/// summary of HeadSensors.kt reads them (RMS m/s^2, rad/s).
const _seated = (0.08, 0.15);
const _walking = (1.6, 0.4);

class _Run {
  _Run(this.h);
  final HeadTracker h;
  int tUs = 1000000;
  double yaw = 0;

  /// One camera frame (33 ms) with the rotation sensor's sample and the
  /// motion summary of the same moment.
  void frame({Vector3? ar, (double, double) motion = _seated, String? failure}) {
    tUs += 33333;
    h.motion.add(motion.$1, motion.$2, tUs);
    h.addRotation(HeadPose(yaw: yaw, pitch: 0, roll: 0, timestampUs: tUs));
    h.onArFrame(ar == null
        ? ArFrame(tracking: 'paused', timestampUs: tUs, failure: failure ?? 'insufficient_light')
        : ArFrame(tracking: 'tracking', timestampUs: tUs, pose: _arPose(yaw, ar)));
    // The next rotation sample (120 Hz on the phone) draws the frame's position.
    h.addRotation(HeadPose(yaw: yaw, pitch: 0, roll: 0, timestampUs: tUs + 8000));
  }

  Vector3 get head => headPositionOf(h.hub.head.value);
}

void main() {
  group('the still detector', () {
    test('seated reads still after half a second, a step reads moving at once, no sensor reads unknown', () {
      final d = StillDetector();
      expect(d.at(0), Motion.unknown);
      d.add(0.08, 0.1, 1000000);
      expect(d.at(1000000), Motion.moving, reason: 'not yet quiet for 0.5 s');
      d.add(0.08, 0.1, 1600000);
      expect(d.at(1600000), Motion.still);
      // A head turn of about 25 degrees a second stays still.
      d.add(0.18, 0.45, 1700000);
      expect(d.at(1700000), Motion.still);
      d.add(1.4, 0.3, 1800000);
      expect(d.at(1800000), Motion.moving);
      // The sensor stops: unknown after a second.
      expect(d.at(2900000), Motion.unknown);
    });
  });

  group('session a6b2bb39 replayed (seated, 397 s, ARCore drifting in the dark)', () {
    final doc = jsonDecode(File('test/spatial/fixtures/session_a6b2bb39_head.json').readAsStringSync()) as Map<String, dynamic>;
    final rows = (doc['rows'] as List).cast<List<dynamic>>();
    final reanchors = (doc['reanchors'] as List).cast<List<dynamic>>();

    /// Plays the session: ARCore's position is the logged head position (it
    /// walked while tracking) in a map that moves by the logged jump at each
    /// return; the losses as logged; the wearer seated throughout. Returns the
    /// largest distance of the head from where it started while tracking,
    /// and the Home View's largest change of place in the wearer's view.
    ({double headM, double viewM, int losses, int reanchors}) play(HeadTracker h, {(double, double) Function(double tS)? motionAt}) {
      final run = _Run(h);
      final rng = math.Random(7);
      var mapShift = Vector3.zero();
      var nextReanchor = 0;
      // Home placed 1.2 m in front at the start (the head at the origin).
      final home = Vector3(0, 0, 1.2);
      Vector3? start;
      var headM = 0.0, viewM = 0.0;
      for (var i = 0; i + 1 < rows.length; i++) {
        final r0 = rows[i], r1 = rows[i + 1];
        final t0 = (r0[0] as num).toDouble(), t1 = (r1[0] as num).toDouble();
        final tracking = r0[1] == 'tracking';
        final p0 = Vector3.array([for (final v in r0[2] as List) (v as num).toDouble()]);
        final p1 = Vector3.array([for (final v in r1[2] as List) (v as num).toDouble()]);
        final n = math.max(1, ((t1 - t0) * 30).round());
        for (var k = 0; k < n; k++) {
          final tS = t0 + (t1 - t0) * k / n;
          // ARCore relocalises into a moved map at each logged return.
          while (nextReanchor < reanchors.length && (reanchors[nextReanchor][0] as num) <= tS) {
            final j = (reanchors[nextReanchor][1] as num).toDouble();
            final dir = Vector3(rng.nextDouble() - 0.5, (rng.nextDouble() - 0.5) * 0.3, rng.nextDouble() - 0.5)..normalize();
            mapShift += dir * j;
            nextReanchor++;
          }
          final app = p0 + (p1 - p0) * (k / n);
          run.frame(ar: tracking ? _toAr(app + mapShift) : null, failure: r0[3] as String?, motion: motionAt?.call(tS) ?? _seated);
          if (h.state.value != SpatialState.tracking) continue;
          start ??= run.head;
          headM = math.max(headM, (run.head - start).length);
          // Home in the view: its position in the head's frame (the yaw is
          // the sensor's, 0 here) against the one at the start.
          final inView = home - run.head;
          viewM = math.max(viewM, (inView - (home - start)).length);
        }
      }
      return (headM: headM, viewM: viewM, losses: h.losses, reanchors: h.reanchors);
    }

    test('with the hold: the head stays within 3 cm and Home stays where the wearer saw it', () {
      final h = _tracker();
      final r = play(h);
      // ignore: avoid_print
      print('session a6b2bb39 with the hold: head moved at most ${(r.headM * 100).toStringAsFixed(1)} cm, Home moved in the view '
          '${(r.viewM * 100).toStringAsFixed(1)} cm; ${r.losses} losses, ${r.reanchors} re-anchors, ARCore translation not used '
          '${h.rejectedM.toStringAsFixed(2)} m, world corrected ${h.offset.length.toStringAsFixed(2)} m');
      expect(r.losses, greaterThan(10), reason: 'the losses are replayed');
      expect(r.headM, lessThan(0.03));
      expect(r.viewM, lessThan(0.03));
      expect(h.rejectedM, greaterThan(5), reason: 'metres of ARCore drift held out');
    });

    test('with the hold, seated but looking around (a 1.5 s head turn every 15 s): the head stays within 15 cm', () {
      final h = _tracker();
      // A fast head turn: about 85 degrees a second, a little acceleration, no step.
      final r = play(h, motionAt: (t) => t % 15 < 1.5 ? (0.35, 1.5) : _seated);
      // ignore: avoid_print
      print('session a6b2bb39 with the hold and head turns: head moved at most ${(r.headM * 100).toStringAsFixed(1)} cm, '
          'Home moved in the view ${(r.viewM * 100).toStringAsFixed(1)} cm');
      expect(r.headM, lessThanOrEqualTo(0.151));
      expect(r.viewM, lessThanOrEqualTo(0.151));
    });

    test('without it (the build I ran): the head walks metres and Home ends metres away', () {
      final h = _tracker(hold: false);
      final r = play(h);
      // ignore: avoid_print
      print('session a6b2bb39 without the hold: head moved ${r.headM.toStringAsFixed(2)} m, Home moved in the view ${r.viewM.toStringAsFixed(2)} m');
      expect(r.headM, greaterThan(3));
    });
  });

  group('walking', () {
    test('walking 3 m at 1.2 m/s: the head moves 3 m, the hold takes nothing out', () {
      final h = _tracker();
      final run = _Run(h);
      for (var i = 0; i < 20; i++) {
        run.frame(ar: Vector3.zero(), motion: _walking);
      }
      expect(h.state.value, SpatialState.tracking);
      final start = run.head;
      // 1.2 m/s forward (app +z), 75 frames.
      for (var i = 1; i <= 75; i++) {
        run.frame(ar: _toAr(Vector3(0, 0, 0.04 * i)), motion: _walking);
      }
      expect((run.head - start).z, closeTo(3.0, 0.01));
      expect(h.rejectedM, lessThan(0.001));
    });

    test('a real re-anchor while walking: no jump at the return, the walk after it moves the head', () {
      final h = _tracker();
      final run = _Run(h);
      final reanchors = <double>[];
      h.onReanchor = reanchors.add;
      for (var i = 0; i < 20; i++) {
        run.frame(ar: Vector3.zero(), motion: _walking);
      }
      for (var i = 1; i <= 50; i++) {
        run.frame(ar: _toAr(Vector3(0, 0, 0.04 * i)), motion: _walking);
      }
      final beforeLoss = run.head;
      expect(beforeLoss.z, closeTo(2.0, 0.01));
      // Lost for a second; ARCore comes back in a map moved 0.8 m sideways,
      // at the walked place.
      for (var i = 0; i < 30; i++) {
        run.frame(motion: _walking);
      }
      expect(run.head.z, closeTo(2.0, 0.01), reason: 'held through the loss');
      final shift = Vector3(0.8, 0, 0);
      Vector3? atReturn;
      for (var i = 1; i <= 40; i++) {
        run.frame(ar: _toAr(Vector3(0, 0, 3.2 + 0.04 * i) + shift), motion: _walking);
        if (h.state.value == SpatialState.tracking && atReturn == null) {
          atReturn = run.head;
          expect((atReturn - beforeLoss).length, lessThan(0.001), reason: 'a returned pose never moves the head');
        }
      }
      expect(reanchors, hasLength(1));
      // 40 steps of 4 cm, 15 of them settling: 25 accepted, 1 m.
      expect((run.head - atReturn!).z, closeTo(0.04 * 25, 0.05));
      expect((run.head - atReturn).x.abs(), lessThan(0.001), reason: 'the map shift is not a walk');
    });
  });

  group('the leash', () {
    test('drift past 4 m with no walk: the frame is corrected, the window stays', () {
      // The hold off, the phone still: ARCore drifts 5 m in 25 s.
      final h = _tracker(hold: false);
      final run = _Run(h);
      final leash = DriftLeash();
      final events = <(String, double)>[];
      h.onLeash = (id, grew, walked, shift) => events.add((id, grew));
      for (var i = 0; i < 20; i++) {
        run.frame(ar: Vector3.zero());
      }
      final home = run.head + Vector3(0, 0, 1.2);
      const anchor = 'home-anchor';
      final windows = [(id: 'home', anchor: anchor as Object, centre: home)];
      h.checkLeash(leash, windows);
      final start = run.head;
      for (var i = 1; i <= 750; i++) {
        run.frame(ar: _toAr(Vector3(0, 0, -0.00667 * i)));
        if (i % 15 == 0) h.checkLeash(leash, windows);
      }
      expect(events, hasLength(1));
      expect(events.single.$1, 'home');
      expect(events.single.$2, greaterThan(4));
      // Back where it was when Home was placed, then drifting again (1 m of
      // the 5 m came after the correction).
      expect((run.head - start).length, lessThan(1.2));
      expect(windows.single.centre, home, reason: 'the window is not moved');
    });

    test('with the hold on: short bursts that read as walking let drift through; the leash still pulls it back', () {
      // Seated; every 5 s a 0.8 s burst (a head shake: 1.0 m/s^2, 2 rad/s)
      // reads as walking, and ARCore drifts 1 m/s during it.
      final h = _tracker();
      final run = _Run(h);
      final leash = DriftLeash();
      var fired = 0;
      h.onLeash = (_, _, _, _) => fired++;
      for (var i = 0; i < 30; i++) {
        run.frame(ar: Vector3.zero());
      }
      final start = run.head;
      final windows = [(id: 'home', anchor: 'a' as Object, centre: start + Vector3(0, 0, 1.2))];
      h.checkLeash(leash, windows);
      var drift = 0.0;
      for (var i = 1; i <= 1200; i++) {
        final burst = (i % 150) < 24;
        if (burst) drift += 0.0333;
        run.frame(ar: _toAr(Vector3(0, 0, -drift)), motion: burst ? (1.0, 2.0) : _seated);
        if (i % 15 == 0) h.checkLeash(leash, windows);
      }
      // ignore: avoid_print
      print('bursts: ARCore drifted ${drift.toStringAsFixed(1)} m, the leash fired $fired times, the head ends '
          '${(run.head - start).length.toStringAsFixed(2)} m from the start');
      expect(drift, greaterThan(6));
      expect(fired, greaterThanOrEqualTo(1));
      expect((run.head - start).length, lessThan(2.5));
    });

    test('a real walk away from a window is not drift', () {
      final h = _tracker();
      final run = _Run(h);
      final leash = DriftLeash();
      var fired = 0;
      h.onLeash = (_, _, _, _) => fired++;
      for (var i = 0; i < 20; i++) {
        run.frame(ar: Vector3.zero(), motion: _walking);
      }
      final windows = [(id: 'home', anchor: 'a' as Object, centre: run.head + Vector3(0, 0, 1.2))];
      h.checkLeash(leash, windows);
      for (var i = 1; i <= 200; i++) {
        run.frame(ar: _toAr(Vector3(0, 0, -0.04 * i)), motion: _walking);
        if (i % 15 == 0) h.checkLeash(leash, windows);
      }
      expect(fired, 0);
      expect(run.head.z, closeTo(-8, 0.05));
    });
  });
}
