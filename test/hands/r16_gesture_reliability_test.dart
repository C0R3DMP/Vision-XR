import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/hand_tunables.dart';
import 'package:orion_vision/core/input.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'synthetic_hand.dart';

class _Rig {
  _Rig({this.modelMode = 'rule'});
  final String modelMode;
  final hub = InputHub();
  final k = CameraIntrinsics.fromHfov(75, 640, 360);
  late final builder = TrackBuilder(k: k, hz: 10);
  late final tracker = HandTracker(hub,
      tunables: HandTunables()..pinchModel = modelMode, drawIntrinsics: (w, h) => k.scaledTo(w, h),
      nowUs: () => now);
  int? now;
  int t = 1000000;

  void sample(double pinch, {double score = 1, bool stale = false, bool? modelDown}) {
    t += 100000;
    final h = builder.hand(pinchHead: builder.aimPoint(
        Vector3(0, 0, 1.2), .42, builder.head), pinch: pinch);
    if (stale) now = t + 600000;
    tracker.ingestLive(HandFrame(
      hands: [RawHand(label: h.label, score: score, image: h.image, world: h.world,
        model: modelDown == null ? null : HandModelOut(
          pinchP: modelDown ? .9 : .05, pinchDown: modelDown,
        ))],
      tMs: t ~/ 1000, captureUs: t, width: 640, height: 360, head: builder.head,
    ));
  }

  void dispose() {
    tracker.stop();
    hub.dispose();
  }
}

void main() {
  test('unreliable open frames cannot arm a closed hand for a phantom press', () {
    final r = _Rig();
    addTearDown(r.dispose);
    for (var i = 0; i < 5; i++) {
      r.sample(0, score: .1);
    }
    r.sample(0);
    r.sample(1);
    r.sample(1);
    expect(r.tracker.presses, 0);
    expect(r.hub.hands.value.single.pinching, isFalse);
  });

  test('low-quality samples hold then cancel an established pinch, never release it', () {
    final r = _Rig();
    addTearDown(r.dispose);
    for (var i = 0; i < 5; i++) {
      r.sample(0);
    }
    for (var i = 0; i < 4; i++) {
      r.sample(1);
    }
    final held = r.hub.hands.value.single;
    expect(held.pinching, isTrue);
    r.sample(0, score: .1);
    r.sample(0, score: .1);
    expect(r.hub.hands.value.single, same(held));
    r.sample(0, score: .1);
    expect(r.hub.hands.value, isEmpty);
  });

  test('motion and contact confirmation do not span a low-quality sample', () {
    final r = _Rig();
    addTearDown(r.dispose);
    for (var i = 0; i < 5; i++) {
      r.sample(0);
    }
    r.sample(.5, score: .1);
    r.sample(1);
    expect(r.tracker.presses, 0, reason: 'one reliable close cannot confirm a contact');
    r.sample(1);
    expect(r.tracker.presses, 1, reason: 'a real confirmed press still works');
  });

  test('a model cannot press a hand first seen already closed', () {
    final r = _Rig(modelMode: 'tcn');
    addTearDown(r.dispose);
    for (var i = 0; i < 4; i++) {
      r.sample(1, modelDown: true);
    }
    expect(r.tracker.presses, 0);
    for (var i = 0; i < 4; i++) {
      r.sample(0, modelDown: false);
    }
    r.sample(1, modelDown: true);
    expect(r.tracker.presses, 1);
  });

  test('classifier-up releases a held pinch on the first reliable reacquired sample', () {
    final r = _Rig(modelMode: 'tcn');
    addTearDown(r.dispose);
    for (var i = 0; i < 5; i++) {
      r.sample(0, modelDown: false);
    }
    r.sample(1, modelDown: true);
    final held = r.hub.hands.value.single;
    expect(held.pinching, isTrue);
    r.sample(0, score: .1, modelDown: false);
    expect(r.hub.hands.value.single, same(held));
    r.sample(0, modelDown: false);
    expect(r.hub.hands.value.single.pinching, isFalse);
  });

  test('monotonic but stale live samples cannot fire delayed presses', () {
    final r = _Rig();
    addTearDown(r.dispose);
    for (var i = 0; i < 5; i++) {
      r.sample(0);
    }
    r.sample(1, stale: true);
    r.sample(1, stale: true);
    expect(r.tracker.presses, 0);
    expect(r.tracker.rejectedResults, 2);
    expect(r.hub.hands.value, isEmpty);
  });
}
