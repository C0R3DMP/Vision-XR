import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_replay.dart';

/// The native hand mask takes the hand model's landmarks in Kotlin
/// with the same mapping from
/// the model's input to the passthrough as Dart's
/// `HandFrame.fromChannelInView`. This test builds channel payloads (padded
/// and scaled inputs, with and without the passthrough's own lens), maps them
/// the Dart way, and writes the cases to
/// android/app/src/test/resources/hand_view_fixture.json; the JVM test
/// HandFeedTest runs the Kotlin port on the same payloads.
void main() {
  test('hand landmarks to the passthrough: the cases for the Kotlin port', () {
    final r = math.Random(17);
    final cases = <Map<String, Object?>>[];
    for (var c = 0; c < 24; c++) {
      final kind = c % 3; // 0: image and view lenses, 1: no view, padded, 2: no view, identity
      final w = 640, h = 480;
      final pad = kind == 2 ? 0.0 : [0.0, 0.25, 0.4][c % 3 == 0 ? (c ~/ 3) % 3 : 1];
      final scale = kind == 2 ? 1.0 : [1.0, 0.75, 0.5][(c ~/ 2) % 3];
      final modelW = ((w + 2 * w * pad) * scale).round(), modelH = ((h + 2 * h * pad) * scale).round();
      final input = {'modelW': modelW, 'modelH': modelH, 'padL': w * pad * scale, 'padT': h * pad * scale, 'scale': scale};
      final intr = <String, Object?>{'fx': 480.0 + r.nextDouble() * 60, 'fy': 480.0 + r.nextDouble() * 60, 'cx': 320.0 + r.nextDouble() * 8 - 4, 'cy': 240.0 + r.nextDouble() * 8 - 4, 'width': w, 'height': h};
      if (kind == 0) {
        intr['view'] = {'fx': 1380.0 + r.nextDouble() * 80, 'fy': 1380.0 + r.nextDouble() * 80, 'cx': 960.0 + r.nextDouble() * 10 - 5, 'cy': 540.0 + r.nextDouble() * 10 - 5, 'width': 1920, 'height': 1080};
      }
      final pts = <double>[for (var i = 0; i < 21; i++) ...[0.1 + r.nextDouble() * 0.8, 0.1 + r.nextDouble() * 0.8, r.nextDouble() * 0.1 - 0.05]];
      final payload = <String, dynamic>{
        'hands': [
          {'landmarks': pts, 'hand': 'Right', 'score': 0.9},
        ],
        't': 1,
        'width': modelW,
        'height': modelH,
        'captureNs': 1000000,
        'intrinsics': intr,
        'input': kind == 2 ? null : input,
      };
      final f = HandFrame.fromChannelInView(payload);
      final want = [for (final p in f.hands.first.image) ...[p.dx, p.dy]];
      cases.add({'landmarks': pts, 'input': kind == 2 ? {'modelW': modelW, 'modelH': modelH, 'padL': 0.0, 'padT': 0.0, 'scale': 1.0} : input, 'intrinsics': intr, 'want': want});
    }
    final out = File('android/app/src/test/resources/hand_view_fixture.json');
    out.writeAsStringSync(const JsonEncoder.withIndent(' ').convert({'cases': cases}));
    expect(cases.length, 24);
  });
}
