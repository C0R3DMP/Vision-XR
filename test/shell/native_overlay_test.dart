
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/shell/native_overlay.dart' show HandDepthGate;
import 'package:vector_math/vector_math_64.dart' show Vector3;

/// What the shell sends the native compositor with each frame for the hands
/// in front of the windows: the depth gate's
/// hysteresis.
void main() {
  HandState hand({int id = 1, double pinch = 0.3, bool pinching = false, WorldPoint? pinchWorld}) => HandState(
        hand: Handedness.right,
        landmarks: [for (var i = 0; i < 21; i++) Offset(0.4 + 0.01 * (i % 5), 0.5 + 0.01 * (i ~/ 5))],
        pinch: pinch,
        pinching: pinching,
        timestampMs: 0,
        id: id,
        pinchPointWorld: pinchWorld,
      );

  test('the depth gate: a hand covers the window unless confidently behind it, with hysteresis', () {
    final g = HandDepthGate();
    final head = Vector3.zero();
    HandPointer at(double z) => HandPointer(handId: 1, eyePx: Offset.zero, hitWorld: (x: 0, y: 0, z: z));
    // Window at 1.2 m, hand at 0.3 m: in front.
    expect(g.update(hand(pinchWorld: (x: 0, y: 0, z: 0.3)), at(1.2), head), 1);
    // A window pulled to 0.4 m with the hand at 0.5 m (10 cm behind): behind.
    expect(g.update(hand(pinchWorld: (x: 0, y: 0, z: 0.5)), at(0.4), head), 0);
    // 6 cm behind: still behind (comes back in front only within 4 cm).
    expect(g.update(hand(pinchWorld: (x: 0, y: 0, z: 0.46)), at(0.4), head), 0);
    expect(g.update(hand(pinchWorld: (x: 0, y: 0, z: 0.43)), at(0.4), head), 1);
    // 5 cm behind from in front: not yet confident, stays in front.
    expect(g.update(hand(pinchWorld: (x: 0, y: 0, z: 0.45)), at(0.4), head), 1);
    // No hit or no depth: in front.
    expect(g.update(hand(), null, head), 1);
  });
}
