import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/input.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'synthetic_hand.dart';

/// Every recorded session in test/hands/fixtures (the phone's hand_logs,
/// pulled with adb, and the synthetic ones) replays through the tracker:
/// the numbers it gives are printed, and a session whose header carries an
/// `expect` block is checked against it.
///
/// `HANDS_WRITE_FIXTURES=1 flutter test test/hands/fixtures_test.dart`
/// rewrites the synthetic sessions.
void main() {
  final dir = Directory('test/hands/fixtures');

  test('write the synthetic sessions', () {
    if (Platform.environment['HANDS_WRITE_FIXTURES'] != '1') return;
    dir.createSync(recursive: true);
    final k = CameraIntrinsics.fromHfov(75, 640, 360);
    void write(String name, Map<String, Object?> expect, void Function(TrackBuilder b) script) {
      final b = TrackBuilder(k: k, imageNoisePx: 0.8, worldNoiseM: 0.002, seed: name.hashCode & 0xffff);
      script(b);
      final out = StringBuffer()
        ..writeln(jsonEncode({
          'type': 'header',
          'format': 'orion-hands-replay',
          'version': 1,
          'device': 'synthetic',
          'cameraHfovDeg': 75,
          'note': name,
          'expect': expect,
        }));
      for (final f in b.frames) {
        out.writeln(jsonEncode(f.toJson()));
      }
      File('${dir.path}/$name.jsonl').writeAsStringSync(out.toString());
    }

    const deg = math.pi / 180;
    write('synthetic_taps_grid', {'presses': 9}, (b) {
      for (final y in [-15.0, 0.0, 15.0]) {
        for (final p in [-8.0, 0.0, 8.0]) {
          b.tap(directionOfAngles(y * deg, p * deg) * 1.2);
        }
      }
    });
    write('synthetic_idle_relaxed', {'presses': 0}, (b) {
      final rng = math.Random(9);
      var aim = Vector3(0.05, -0.2, 1.2);
      for (var i = 0; i < 30 * 30; i++) {
        aim += Vector3((rng.nextDouble() - 0.5) * 0.004, (rng.nextDouble() - 0.5) * 0.004, 0);
        b.emit([b.hand(pinchHead: b.aimPoint(aim, 0.42, b.head), pinch: 0.45 + 0.1 * math.sin(i / 40))]);
      }
    });
    write('synthetic_drag_head_turn', {'presses': 1}, (b) {
      final grab = Vector3(0, -0.2, 1.3);
      final dest = directionOfAngles(40 * deg, 0) * grab.length;
      b.hold(grab, 300);
      b.pinchTo(grab, 0, 1, 130);
      b.move(grab, dest, 900, pinch: 1, headTo: const HeadPose(yaw: 30 * deg, pitch: 0, roll: 0, timestampUs: 0));
      b.pinchTo(dest, 1, 0, 130);
      b.hold(dest, 100);
    });
  });

  final files = dir.existsSync() ? (dir.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jsonl')).toList()..sort((a, b) => a.path.compareTo(b.path))) : <File>[];
  for (final f in files) {
    test('replay ${f.uri.pathSegments.last}', () {
      final r = HandReplay.parse(f.readAsStringSync());
      expect(r.header['format'], 'orion-hands-replay');
      final hfov = (r.header['cameraHfovDeg'] as num?)?.toDouble() ?? 75;
      final hub = InputHub();
      final t = HandTracker(hub, drawIntrinsics: (w, h) => CameraIntrinsics.fromHfov(hfov, w, h), nowUs: () => null);
      var seen = 0, pinched = 0;
      for (final fr in r.frames) {
        final hs = t.ingest(fr);
        if (hs.isNotEmpty) seen++;
        if (hs.any((h) => h.pinching)) pinched++;
      }
      final caps = [for (final fr in r.frames) fr.captureUs].where((v) => v > 0).toList();
      final spanS = caps.length < 2 ? 0.0 : (caps.last - caps.first) / 1e6;
      final lat = [for (final fr in r.frames) if (fr.sentUs > 0 && fr.captureUs > 0) (fr.sentUs - fr.captureUs) / 1000]..sort();
      final ptr = [
        for (final p in r.pointers)
          if (p['dispatchUs'] != null && (p['captureUs'] as num) > 0) ((p['dispatchUs'] as num) - (p['captureUs'] as num)) / 1000,
      ]..sort();
      double med(List<double> v) => v.isEmpty ? double.nan : v[v.length ~/ 2];
      double p95(List<double> v) => v.isEmpty ? double.nan : v[((v.length - 1) * 0.95).round()];
      // ignore: avoid_print
      print('${f.uri.pathSegments.last}: ${r.frames.length} frames over ${spanS.toStringAsFixed(1)} s '
          '(${spanS > 0 ? (r.frames.length / spanS).toStringAsFixed(1) : '-'} Hz), hands in $seen, pinched in $pinched, '
          'presses ${t.presses} (${spanS > 0 ? (t.presses / spanS * 60).toStringAsFixed(1) : '-'} per minute), '
          'capture-sent median ${med(lat).toStringAsFixed(1)} ms p95 ${p95(lat).toStringAsFixed(1)}, '
          'capture-pointer median ${med(ptr).toStringAsFixed(1)} ms p95 ${p95(ptr).toStringAsFixed(1)}, '
          'inference ${r.frames.isEmpty ? '-' : r.frames.last.inferenceMs.toStringAsFixed(1)} ms, '
          'scenes ${r.scenes.length}, marks ${r.marks.map((m) => m['label']).join(', ')}');
      final expectBlock = r.header['expect'] as Map<String, dynamic>?;
      if (expectBlock != null && expectBlock['presses'] != null) {
        expect(t.presses, expectBlock['presses']);
      }
    });
  }
}
