import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/perf_governor.dart';
import 'package:orion_vision/core/hand_tunables.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/shell/hand_mask.dart';

/// An open right hand seen from behind, fingers up, in px (palm length 100).
List<Offset> openHand(Offset at) {
  const pts = [
    Offset(0, 0), // wrist
    Offset(-35, -20), Offset(-55, -45), Offset(-70, -70), Offset(-80, -92), // thumb
    Offset(-28, -95), Offset(-32, -135), Offset(-34, -160), Offset(-35, -180), // index
    Offset(0, -100), Offset(0, -145), Offset(0, -172), Offset(0, -195), // middle
    Offset(25, -95), Offset(28, -137), Offset(30, -162), Offset(31, -182), // ring
    Offset(48, -85), Offset(54, -115), Offset(57, -135), Offset(59, -152), // pinky
  ];
  return [for (final p in pts) p + at];
}

void main() {
  test('the hand silhouette covers the palm, every fingertip and the wrist, and not the gaps far from the hand', () {
    final hand = openHand(const Offset(300, 300));
    final path = Path();
    HandMask.addHand(path, hand);
    // Every landmark is inside (no hole where the sub-paths overlap).
    for (var i = 0; i < 21; i++) {
      expect(path.contains(hand[i]), isTrue, reason: 'landmark $i');
    }
    // The palm's middle and a point on each finger bone.
    expect(path.contains(const Offset(300, 250)), isTrue);
    expect(path.contains((hand[6] + hand[7]) / 2), isTrue);
    expect(path.contains((hand[2] + hand[3]) / 2), isTrue);
    // The forearm below the wrist.
    expect(path.contains(const Offset(300, 360)), isTrue);
    // Far outside the hand.
    expect(path.contains(const Offset(450, 300)), isFalse);
    expect(path.contains(const Offset(300, 60)), isFalse);
    // Between two spread fingertips, past the knuckles: open space.
    expect(path.contains(const Offset(300 - 17, 300 - 185)), isFalse);
  });

  test('the predictor moves the mask by the hand velocity over the lag', () {
    final pred = HandMaskPredictor();
    HandState at(double x, int us) => HandState(
          hand: Handedness.right,
          landmarks: [for (final p in openHand(Offset(x * 1000, 500))) Offset(p.dx / 1000, p.dy / 1000)],
          pinch: 0,
          pinching: false,
          timestampMs: us ~/ 1000,
          id: 1,
          captureUs: us,
        );
    pred.predict(at(0.30, 1000000), 0);
    // 0.01 per 33 ms, smoothed by half on the first step.
    final p = pred.predict(at(0.31, 1033000), 33000);
    final dx = p[0].dx - at(0.31, 1033000).landmarks[0].dx;
    expect(dx, closeTo(0.005, 0.001));
  });

  test('thermal levels: severe and critical use cooling tier; tracking stays at 20Hz; cooling waits 20s', () async {
    final t = HandTunables();
    var thermal = 'severe';
    final g = PerfGovernor(t, statsSource: () async => {'thermal': thermal}, handsSource: () async => {});
    expect(PerfGovernor.levelOf('moderate'), 0);
    await g.tick(nowMs: 0);
    expect(g.level, 1);
    expect(g.blur, isFalse);
    expect(g.handsMaxHz, 20);
    expect(g.warning, contains('HOT'));
    thermal = 'critical';
    await g.tick(nowMs: 1000);
    expect(g.handsMaxHz, 20);
    expect(g.step, 4);
    expect(g.shadows, isFalse);
    thermal = 'light';
    await g.tick(nowMs: 2000);
    expect(g.level, 2);
    await g.tick(nowMs: 23000);
    expect(g.level, 0);
    expect(g.blur, isTrue);
    expect(g.handsMaxHz, 0);
    t.thermalBackoff = false;
    thermal = 'severe';
    await g.tick(nowMs: 24000);
    expect(g.level, 0);
  });
}
