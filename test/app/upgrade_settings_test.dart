import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/di.dart';
import 'package:orion_vision/app/perf_sweep.dart' show PerfOverrides;
import 'package:orion_vision/core/hand_tunables.dart';
import 'package:orion_vision/core/settings.dart';
import 'package:orion_vision/core/spatial_settings.dart';
import 'package:orion_vision/core/viewer_settings.dart';

/// My phone carries the files written by builds 5c06e9a, e9b9e51
/// and fd47deb (fixtures made by those builds' own save code). The new build
/// must start on them and get its new defaults.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Directory copyOf(String build) {
    final src = Directory('test/app/fixtures/upgrade_$build');
    final dir = Directory.systemTemp.createTempSync('orion_upgrade_$build');
    for (final f in src.listSync().whereType<File>()) {
      f.copySync('${dir.path}/${f.uri.pathSegments.last}');
    }
    return dir;
  }

  for (final build in ['5c06e9a', 'e9b9e51', 'fd47deb']) {
    test('files from $build load with the new defaults', () async {
      final dir = copyOf(build);
      addTearDown(() => dir.deleteSync(recursive: true));
      final s = ShellSettings(dir);
      await s.load();
      expect(s.snapshotWindows, isTrue, reason: 'no snapshotWindows key: on');
      final sp = SpatialSettings(dir);
      await sp.load();
      expect(sp.warp, isTrue, reason: 'the old "sync": "frame" was the old default, not a choice');
      expect(sp.passthrough, 'native', reason: 'their "passthrough": "flutter" was the old default, not a choice');
      expect(sp.stableFrames, 15);
      expect(sp.camClock, 'auto');
      final v = ViewerSettings(dir);
      await v.load();
      final t = HandTunables();
      await t.load(dir);
      expect(t.rayFilter, 'new');
      expect(t.rayMinCutoffHz, HandTunables.rayMinCutoffDefault);
      expect(t.rayBeta, HandTunables.rayBetaDefault);
      expect(t.pushEnabled, isTrue);
      expect(t.headRollSign, -1, reason: 'a real choice in the old file is kept');
      // Saved again by the new build and read back: the choice survives.
      t.set('rayFilter', 'previous');
      await t.save(dir);
      final again = HandTunables();
      await again.load(dir);
      expect(again.rayFilter, 'previous');
      expect(again.rayMinCutoffHz, HandTunables.rayMinCutoffPrevious);
      expect(again.rayBeta, HandTunables.rayBetaPrevious);
    });

    test('the compositor choice from $build: an old "native" is kept, a new choice survives a save', () async {
      final dir = copyOf(build);
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File('${dir.path}/spatial.json');
      if (f.existsSync()) f.writeAsStringSync(f.readAsStringSync().replaceAll('"passthrough": "flutter"', '"passthrough": "native"'));
      final sp = SpatialSettings(dir);
      await sp.load();
      expect(sp.passthrough, 'native');
      sp.set('passthrough', 'flutter');
      await sp.save();
      final again = SpatialSettings(dir);
      await again.load();
      expect(again.passthrough, 'flutter', reason: 'switched off in the headset and saved');
      final hands = HandTunables();
      await hands.load(dir);
      expect(hands.ncOcclusion, isTrue);
    });

    testWidgets('the runtime starts on the files from $build', (tester) async {
      final dir = copyOf(build);
      addTearDown(() => dir.deleteSync(recursive: true));
      PerfOverrides.snapshotDefault = false;
      PerfOverrides.snapshotWindows = false;
      // No Kotlin side in a host test: every channel of the app answers
      // nothing, the shell channel gives the folder with the old files.
      final m = tester.binding.defaultBinaryMessenger;
      const channels = [
        'orion/camera/status', 'orion/hands', 'orion/hands/mask', 'orion/head', 'orion/keys', 'orion/log/events',
        'orion/record/events', 'orion/spatial', 'orion/wake/events', 'orion/web/events', 'orion/audio', 'orion/camera',
        'orion/compositor', 'orion/hands/control', 'orion/log', 'orion/perf', 'orion/record', 'orion/shizuku',
        'orion/wake', 'orion/web', 'orion/shell',
      ];
      for (final name in channels) {
        m.setMockMethodCallHandler(MethodChannel(name), (call) async => name == 'orion/shell' && call.method == 'externalFilesDir' ? dir.path : null);
      }
      addTearDown(() {
        for (final name in channels) {
          m.setMockMethodCallHandler(MethodChannel(name), null);
        }
      });
      final rt = await tester.runAsync(() => OrionRuntime.create().timeout(const Duration(seconds: 20)));
      expect(rt, isNotNull);
      expect(PerfOverrides.snapshotWindows, isTrue);
      expect(rt!.spatial.warp, isTrue);
      expect(rt.handTunables.rayMinCutoffHz, HandTunables.rayMinCutoffDefault);
      expect(rt.handTunables.rayBeta, HandTunables.rayBetaDefault);
      PerfOverrides.reset();
    });
  }
}
