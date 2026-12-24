import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/hand_tunables.dart';
import 'package:orion_vision/core/input.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'synthetic_hand.dart';

const _deg = math.pi / 180;
const k = CameraIntrinsics(fx: 417.0, fy: 417.0, cx: 320, cy: 180, width: 640, height: 360);

/// The tracker as the shell builds it, fed frame by frame. The passthrough
/// is drawn with the same lens (k), so the sight ray uses it.
({HandTracker tracker, InputHub hub}) _tracker({HandTunables? t}) {
  final hub = InputHub();
  final tracker = HandTracker(
    hub,
    tunables: t,
    drawIntrinsics: (w, h) => k.scaledTo(w, h),
    nowUs: () => null,
  );
  return (tracker: tracker, hub: hub);
}

List<List<HandState>> _run(HandTracker t, List<HandFrame> frames) => [for (final f in frames) t.ingest(f)];

double _deg2(WorldPoint d, Vector3 target) => angleBetween(v3(d), target) / _deg;

void main() {
  test('live hand stream rejects duplicate and reversed capture timestamps before pinch', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k:k);
    b.tap(directionOfAngles(0,0)*1.2);
    var time=100000;
    HandFrame frame(HandFrame f,int us)=>HandFrame(hands:f.hands,tMs:us~/1000,width:f.width,height:f.height,captureUs:us);
    for(final f in b.frames){
      time+=33333;
      tracker.ingestLive(frame(f,time));
      final state=hub.hands.value;
      tracker.ingestLive(frame(f,time));
      tracker.ingestLive(frame(b.frames.first,time-33333));
      expect(hub.hands.value,same(state));
    }
    expect(tracker.frames,b.frames.length);
    expect(tracker.rejectedResults,2*b.frames.length);
    expect(tracker.presses,1);
    tracker.ingestLive(HandFrame(hands:const [],tMs:0,width:640,height:360,captureUs:time+400000));
    expect(hub.hands.value,isEmpty);
    expect(tracker.emptyResults,1);
  });

  test('a tap aimed at a point presses once, aimed within half a degree (the rewind absorbs the closing)', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k: k, imageNoisePx: 0.6, worldNoiseM: 0.0015);
    final target = directionOfAngles(12 * _deg, -6 * _deg) * 1.2;
    b.tap(target);
    final out = _run(tracker, b.frames);
    expect(tracker.presses, 1);
    final pressFrame = out.indexWhere((hs) => hs.isNotEmpty && hs.first.pinching);
    final press = out[pressFrame].first;
    final err = _deg2(press.pressRayDir!, target);
    // ignore: avoid_print
    print('tap: press at frame $pressFrame, aim error ${err.toStringAsFixed(2)} deg, '
        'closed-finger ray ${_deg2(press.rayDir!, target).toStringAsFixed(2)} deg');
    expect(err, lessThan(0.5));
    expect(out.last.first.pinching, isFalse, reason: 'released');
  });

  test('the pointer follows the target across the view with the head turned (sight ray, capture pose)', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k: k);
    final errs = <double>[];
    for (final (hy, hp) in [(0.0, 0.0), (25.0, 5.0), (45.0, -8.0)]) {
      b.head = HeadPose(yaw: hy * _deg, pitch: hp * _deg, roll: 0.05, timestampUs: 0);
      for (final (dy, dp) in [(-20.0, -10.0), (0.0, 0.0), (18.0, 8.0)]) {
        final target = directionOfAngles((hy + dy) * _deg, (hp + dp) * _deg) * 1.2;
        b.hold(target, 400);
        final s = _run(tracker, b.frames).last.first;
        b.frames.clear();
        errs.add(_deg2(s.rayDir!, target));
      }
    }
    // ignore: avoid_print
    print('ray error over the view: max ${errs.reduce(math.max).toStringAsFixed(3)} deg');
    // The open-hand pinch point is what is aimed; the image midpoint of the
    // two tips is within a few hundredths of a degree of it.
    expect(errs.reduce(math.max), lessThan(0.2));
  });

  test('idle hands for a minute with noise: no press (false positives per minute)', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k: k, imageNoisePx: 1.2, worldNoiseM: 0.003, seed: 99);
    final rng = math.Random(4);
    // A relaxed hand: half closed (the tips 4 to 5 cm apart), drifting.
    var aim = Vector3(0.05, -0.2, 1.2);
    for (var i = 0; i < 30 * 60; i++) {
      aim += Vector3((rng.nextDouble() - 0.5) * 0.004, (rng.nextDouble() - 0.5) * 0.004, 0);
      final relaxed = 0.45 + 0.1 * math.sin(i / 40);
      b.emit([b.hand(pinchHead: b.aimPoint(aim, 0.42, b.head), pinch: relaxed)]);
    }
    _run(tracker, b.frames);
    // ignore: avoid_print
    print('idle minute: ${tracker.presses} presses');
    expect(tracker.presses, 0);
  });

  test('a hand that enters the view already pinched cannot press until it opens', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k: k);
    final target = Vector3(0, 0, 1.2);
    b.hold(target, 500, pinch: 1);
    _run(tracker, b.frames);
    expect(tracker.presses, 0);
    b.frames.clear();
    b.pinchTo(target, 1, 0, 150);
    b.hold(target, 200);
    b.pinchTo(target, 0, 1, 130);
    b.hold(target, 100, pinch: 1);
    _run(tracker, b.frames);
    expect(tracker.presses, 1);
  });

  test('one bad frame of the model (tips together for a frame) does not press', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k: k);
    final target = Vector3(0, 0, 1.2);
    b.hold(target, 500);
    b.emit([b.hand(pinchHead: b.aimPoint(target, 0.42, b.head), pinch: 1)]);
    b.hold(target, 300);
    _run(tracker, b.frames);
    expect(tracker.presses, 0);
  });

  test('a dropout of 150 ms keeps the pinch, one of 400 ms ends it', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k: k);
    final target = Vector3(0, 0, 1.2);
    b.hold(target, 400);
    b.pinchTo(target, 0, 1, 130);
    b.hold(target, 100, pinch: 1);
    b.gap(150);
    b.hold(target, 100, pinch: 1);
    final out = _run(tracker, b.frames);
    expect(out.where((h) => h.isNotEmpty).last.first.pinching, isTrue);
    expect(out.every((h) => h.isEmpty || h.first.id == out.last.first.id), isTrue, reason: 'one track');
    b.frames.clear();
    b.gap(400);
    final out2 = _run(tracker, b.frames);
    expect(out2.last, isEmpty);
  });

  test('a label flip in the middle of a track keeps the track and its pinch', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k: k);
    final target = Vector3(0, 0, 1.2);
    b.hold(target, 400);
    b.pinchTo(target, 0, 1, 130);
    b.hold(target, 200, pinch: 1);
    // The same hand, labelled Left for three frames.
    for (var i = 0; i < 3; i++) {
      final h = b.hand(pinchHead: b.aimPoint(target, 0.42, b.head), pinch: 1);
      b.emit([RawHand(label: 'Left', score: h.score, image: h.image, world: h.world)]);
    }
    b.hold(target, 100, pinch: 1);
    final out = _run(tracker, b.frames);
    final ids = {for (final h in out) for (final s in h) s.id};
    expect(ids, hasLength(1));
    expect(out.last.first.pinching, isTrue);
    expect(out.last.first.hand, Handedness.right);
    expect(tracker.presses, 1);
  });

  test('two hands are two tracks, each with its own pinch', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k: k);
    final l = Vector3(-0.25, 0, 1.2), r = Vector3(0.25, 0, 1.2);
    for (var i = 0; i < 20; i++) {
      final p = i < 10 ? 0.0 : math.min(1.0, (i - 9) / 4);
      b.emit([
        b.hand(pinchHead: b.aimPoint(l, 0.42, b.head), pinch: 0, left: true),
        b.hand(pinchHead: b.aimPoint(r, 0.42, b.head), pinch: p),
      ]);
    }
    final out = _run(tracker, b.frames).last;
    expect(out, hasLength(2));
    expect(out.map((s) => s.id).toSet(), hasLength(2));
    final right = out.firstWhere((s) => s.hand == Handedness.right);
    final left = out.firstWhere((s) => s.hand == Handedness.left);
    expect(right.pinching, isTrue);
    expect(left.pinching, isFalse);
  });

  test('the pinch distance in metres and the hand depth', () {
    final (:tracker, :hub) = _tracker();
    final b = TrackBuilder(k: k);
    final target = Vector3(0, -0.1, 1.2);
    b.hold(target, 300);
    final open = _run(tracker, b.frames).last.first;
    b.frames.clear();
    b.pinchTo(target, 0, 1, 130);
    b.hold(target, 100, pinch: 1);
    final closed = _run(tracker, b.frames).last.first;
    expect(open.pinchDistanceM!, closeTo(0.091, 0.01));
    expect(closed.pinchDistanceM!, lessThan(0.02));
    final truth = b.handDepth(pinchHead: b.aimPoint(target, 0.42, b.head), pinch: 1);
    expect((closed.depthM! - truth).abs() / truth, lessThan(0.05));
  });

  test('sight ray against arm ray: aim error and jitter of a still hand under tracker noise (why sight is the default)', () {
    Map<String, double> measure(String mode) {
      final t = HandTunables()..rayMode = mode;
      final (:tracker, :hub) = _tracker(t: t);
      // MediaPipe-like noise; the wearer's hand 8 percent bigger than the
      // average hand, so the metric depth is 8 percent short.
      final b = TrackBuilder(k: k, imageNoisePx: 1.0, worldNoiseM: 0.003, handScale: 1.08, seed: 21);
      final target = directionOfAngles(10 * _deg, -5 * _deg) * 1.2;
      b.hold(target, 3000);
      final out = _run(tracker, b.frames).skip(30).map((h) => v3(h.first.rayDir!)).toList();
      // Aim: where the ray meets the window at 1.2 m against the target.
      final hits = [for (final d in out) _hitOnSphere(v3(tracker.hub.hands.value.first.rayOrigin!), d, 1.2)];
      var mean = Vector3.zero();
      for (final h in hits) {
        mean += h;
      }
      mean.scale(1 / hits.length);
      var jitter = 0.0;
      for (final h in hits) {
        jitter += (h - mean).length2;
      }
      jitter = math.sqrt(jitter / hits.length);
      return {
        'aimDeg': angleBetween(mean, target) / _deg,
        'jitterDeg': math.atan(jitter / 1.2) / _deg,
      };
    }

    final sight = measure('sight');
    final arm = measure('arm');
    // ignore: avoid_print
    print('sight ray: aim ${sight['aimDeg']!.toStringAsFixed(2)} deg, jitter ${sight['jitterDeg']!.toStringAsFixed(3)} deg; '
        'arm ray: aim ${arm['aimDeg']!.toStringAsFixed(2)} deg, jitter ${arm['jitterDeg']!.toStringAsFixed(3)} deg');
    expect(sight['aimDeg']!, lessThan(0.3));
    expect(sight['jitterDeg']!, lessThan(arm['jitterDeg']!));
  });
}

Vector3 _hitOnSphere(Vector3 o, Vector3 d, double r) => rayAtRadius(o, d, r) ?? o + d * r;
