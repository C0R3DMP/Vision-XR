import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/di.dart';

/// The hold's switches reach the running tracker (the same path as adb and
/// Settings > Developer), are saved, and the metrics row carries the hold's
/// figures.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('orion_hold_settings');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('orion/shell'), (call) async {
      switch (call.method) {
        case 'externalFilesDir':
          return dir.path;
        case 'displayInfo':
          return {'widthPx': 3088, 'heightPx': 1440, 'xdpi': 500.0, 'ydpi': 500.0, 'density': 3.5, 'rotation': 1, 'refreshHz': 60.0};
      }
      return null;
    });
    for (final c in ['orion/audio', 'orion/camera', 'orion/hands/control', 'orion/log', 'orion/shizuku', 'orion/spatial', 'orion/wake', 'orion/web', 'orion/record', 'orion/compositor']) {
      m.setMockMethodCallHandler(MethodChannel(c), (call) async => null);
    }
    for (final c in ['orion/camera/status', 'orion/hands', 'orion/hands/mask', 'orion/head', 'orion/keys', 'orion/log/events', 'orion/wake/events', 'orion/web/events', 'orion/record/events']) {
      m.setMockStreamHandler(EventChannel(c), MockStreamHandler.inline(onListen: (_, _) {}));
    }
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  testWidgets('zupt, leashM, holdReturn and the thresholds reach the tracker and the leash, and are saved', (tester) async {
    final rt = (await tester.runAsync(OrionRuntime.create))!;
    // The defaults.
    expect(rt.head.holdWhileStill, isTrue);
    expect(rt.head.holdOnReturn, isTrue);
    expect(rt.leash.leashM, 4);
    final stats = rt.zuptStats();
    expect(stats.keys, containsAll(['ar_still', 'ar_rej_cm_min', 'ar_offset_m', 'ar_acc_rms', 'ar_gyr_rms', 'ar_motion']));
    expect(stats['ar_still'], isNull, reason: 'no motion summary yet: unknown');

    await tester.runAsync(() async {
      for (final kv in ['zupt=off', 'leashM=6', 'holdReturn=off', 'stillAcc=0.3', 'moveAcc=0.7', 'stillGyro=0.9']) {
        expect(await rt.spatialCommand('set $kv'), 'set $kv');
      }
    });
    expect(rt.head.holdWhileStill, isFalse);
    expect(rt.head.holdOnReturn, isFalse);
    expect(rt.leash.leashM, 6);
    expect(rt.head.motion.stillAcc, 0.3);
    expect(rt.head.motion.moveAcc, 0.7);
    expect(rt.head.motion.stillGyro, 0.9);
    final saved = await tester.runAsync(() => File('${dir.path}/spatial.json').readAsString());
    expect(saved, contains('"zupt": false'));
    expect(saved, contains('"leashM": 6.0'));
    await tester.runAsync(() => rt.spatialCommand('set zupt=on'));
    expect(rt.head.holdWhileStill, isTrue);
    rt.dispose();
  });
}
