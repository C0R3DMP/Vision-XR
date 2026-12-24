
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/camera_geometry.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/core/hand_stats.dart';
import 'package:orion_vision/core/hand_tunables.dart';

/// Close hands: the padded input's geometry as
/// the Kotlin side builds it, the distance statistics and the ultra-wide
/// check.
void main() {
  group('the padded input', () {
    test('a hand that fills the picture is 1 / (1 + 2 pad) of the input', () {
      final g = HandInputGeometry.padded(640, 480, 0.4);
      expect(g.modelW, 1152);
      expect(g.modelH, 864);
      expect(480 / g.modelH, closeTo(1 / 1.8, 1e-9));
      // Kotlin's makeInput with the same numbers: padL = w p k, padT = h p k.
      expect(g.padL, 256);
      expect(g.padT, 192);
    });

    test('a cap on the input keeps the map exact', () {
      final g = HandInputGeometry.padded(640, 480, 0.4, maxSide: 640);
      expect(g.modelW, 640);
      expect(g.scale, closeTo(640 / 1152, 1e-12));
      // The picture's centre and corners come back to the picture.
      final c = g.toImagePx(Offset((g.padL + 320 * g.scale) / g.modelW, (g.padT + 240 * g.scale) / g.modelH));
      expect(c.dx, closeTo(320, 1e-9));
      expect(c.dy, closeTo(240, 1e-9));
    });

    test('a padded frame from the channel lands on the picture, marked padded, with the picture as the seen area', () {
      final g = HandInputGeometry.padded(640, 360, 0.4);
      // A hand point at the picture's bottom right corner, in the padded input.
      final x = (g.padL + 640) / g.modelW, y = (g.padT + 360) / g.modelH;
      final e = <String, dynamic>{
        'hands': [
          {
            'landmarks': [for (var i = 0; i < 21; i++) ...[x, y, 0.0]],
            'hand': 'Right',
            'score': 0.9,
          },
        ],
        't': 5,
        'width': g.modelW,
        'height': g.modelH,
        'input': g.toJson(),
        'intrinsics': const CameraIntrinsics(fx: 470, fy: 470, cx: 320, cy: 180, width: 640, height: 360).toJson(),
      };
      final f = HandFrame.fromChannelInView(e);
      expect(f.padded, isTrue);
      expect(f.width, 640);
      expect(f.hands.single.image.first.dx, closeTo(1, 1e-9));
      expect(f.hands.single.image.first.dy, closeTo(1, 1e-9));
      expect(f.seen.left, closeTo(0, 1e-9));
      expect(f.seen.bottom, closeTo(1, 1e-9));
    });

    test('the defaults: padded, adaptive, lower confidences', () {
      final t = HandTunables();
      expect(t.handsPad, 0.4);
      expect(t.handsPadMode, 'adaptive');
      expect(t.handsMinDetect, lessThan(0.5));
      expect(t.handsMinPresence, lessThan(0.5));
      expect(t.handsMinTracking, lessThan(0.5));
      expect(t.set('handsPadMode', 'off'), isTrue);
      expect(t.handsPadMode, 'off');
      expect(t.set('handsPad', '0.25'), isTrue);
      expect(t.handsPad, 0.25);
    });
  });

  group('detection by distance', () {
    test('frames and losses by depth, acquisitions by input, the rate per second', () {
      final s = HandDistanceStats();
      s.onFrame(padded: false, hands: const []);
      s.onFrame(padded: true, hands: const [(1, 0.6)]);
      s.onFrame(padded: true, hands: const [(1, 0.4)]);
      s.onFrame(padded: true, hands: const [(1, 0.3)]);
      s.onFrame(padded: true, hands: const [(1, 0.22)]);
      s.onFrame(padded: false, hands: const []);
      expect(s.frames, [1, 1, 1, 1]);
      expect(s.losses, [1, 0, 0, 0]);
      expect(s.acquiredPadded, 1);
      expect(s.acquiredPlain, 0);
      expect(s.nearestM, 0.22);
      s.tick();
      expect(s.detectionRate, closeTo(4 / 6, 1e-12));
      expect(s.snapshot()['nearest_cm'], 22);
      expect(s.toString(), contains('<25cm 1 frames 1 lost'));
      s.reset();
      expect(s.hasData, isFalse);
    });
  });

  group('the ultra-wide for the hands', () {
    Map<String, dynamic> report({required List<List<String>> concurrent, bool physical = true}) => {
          'cameras': [
            {'id': '0', 'facing': 'back', 'hfovDeg': 72.0, 'logical': physical, 'physicalIds': physical ? ['2', '3', '4'] : <String>[]},
            {'id': '1', 'facing': 'front', 'hfovDeg': 80.0, 'physicalIds': <String>[]},
            {'id': '2', 'facing': 'back', 'hfovDeg': 72.0, 'logicalOf': physical ? '0' : null, 'physicalIds': <String>[]},
            {'id': '3', 'facing': 'back', 'hfovDeg': 116.0, 'logicalOf': physical ? '0' : null, 'physicalIds': <String>[]},
            {'id': '4', 'facing': 'back', 'hfovDeg': 26.0, 'logicalOf': physical ? '0' : null, 'physicalIds': <String>[]},
          ],
          'concurrent': concurrent,
        };

    test('inside the logical camera ARCore holds: not possible', () {
      final p = ultraWidePlan(report(concurrent: [['0', '1']]), mainId: '0');
      expect(p.id, '3');
      expect(p.concurrent, isFalse);
      expect(p.reason, contains('physical camera inside'));
    });

    test('a separate camera in a concurrent set with the main one: possible', () {
      final p = ultraWidePlan(report(concurrent: [['0', '3']], physical: false), mainId: '0');
      expect(p.concurrent, isTrue);
      expect(ultraWidePlan(report(concurrent: [['0', '1']], physical: false), mainId: '0').concurrent, isFalse);
    });

    test('no wider camera', () {
      final p = ultraWidePlan({'cameras': [{'id': '0', 'facing': 'back', 'hfovDeg': 72.0}]}, mainId: '0');
      expect(p.id, isNull);
    });
  });
}
