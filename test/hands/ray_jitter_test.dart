import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_tracker.dart';

/// The ray's jitter figure steps
/// only within one hand: two hands' frames in turn, or a hand found again
/// under a new id, are not jitter.
void main() {
  test('frames of two still hands in turn read their own jitter, not the angle between them', () {
    final j = RayJitter.instance..take();
    var t = 1000000;
    for (var k = 0; k < 40; k++) {
      final n = (k % 3 - 1) * 0.05;
      j.add(10 + n, 0, 10 + n * 0.3, 0, 0, 0, t, id: 1);
      j.add(-15 - n, 5, -15 - n * 0.3, 5, 0, 0, t + 1000, id: 2);
      t += 70000;
    }
    final r = j.take();
    expect(r['hands_still_n'], greaterThan(60));
    expect(r['hands_jit_deg'] as double, lessThan(0.05));
    expect(r['hands_jit_raw_deg'] as double, lessThan(0.15));
  });

  test('a hand found again under a new id far away adds no step', () {
    final j = RayJitter.instance..take();
    j.add(0, 0, 0, 0, 0, 0, 1000000, id: 8);
    j.add(0.1, 0, 0.05, 0, 0, 0, 1070000, id: 8);
    j.add(23, 4, 23, 4, 0, 0, 1140000, id: 9);
    j.add(23.1, 4, 23.05, 4, 0, 0, 1210000, id: 9);
    final r = j.take();
    expect(r['hands_still_n'], 2);
    expect(r['hands_jit_deg'] as double, closeTo(0.05, 1e-9));
  });
}
