import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/di.dart';
import 'package:orion_vision/core/hand_tracker.dart' show HandClock;
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/shell/head_locked.dart';
import 'package:orion_vision/shell/mouse_input.dart';
import 'package:orion_vision/app/perf_sweep.dart' show PerfOverrides;
import 'package:orion_vision/shell/shell_screen.dart';

/// Hardware-event route reaches the actual ShellScreen toolbar and opens the real windows.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('orion_hud_controls');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('orion/shell'), (call) async {
      switch (call.method) {
        case 'externalFilesDir':
          return dir.path;
        case 'requestPermissions':
          return true;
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

  for (final mode in ['flutter', 'native']) {
    testWidgets('primary mouse opens real Orion windows and suppresses hands ($mode)', (tester) async {
      tester.view.physicalSize = const Size(3088, 1440);
      tester.view.devicePixelRatio = 3.5;
      addTearDown(tester.view.reset);
      final rt = (await tester.runAsync(OrionRuntime.create))!;
      rt.settings.stereo = true;
      PerfOverrides.lensPass = false;
      addTearDown(() => PerfOverrides.lensPass = true);
      rt.spatial.setSessionPassthrough(mode);
      await tester.pumpWidget(MaterialApp(home: ShellScreen(runtime: rt)));
      // The shell's start (permissions, sensors: mocked channels on the real
      // clock), then its 2 s settle before the compositor is asked for.
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(rt.pointer, isNotNull);
      if (mode == 'native') {
        // The compositor answered 'enter' (the mock): as on the phone, the
        // FlutterView is then made twice the screen's height.
        for (var i = 0; i < 100 && !rt.compositor.active; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(rt.compositor.active, isTrue, reason: 'the shell turned the native compositor on');
        // The phone's configuration: the compositor draws the camera.
        rt.compositor.debugCameraOn = true;
        tester.view.physicalSize = const Size(3088, 2880);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(rt.registry.headLockedOrigin.dy, greaterThan(400), reason: 'the native layout, the bars in the bottom row');
      } else {
        expect(rt.compositor.active, isFalse);
      }
      expect(rt.registry.headLocked.keys, containsAll([HeadLockedBars.topBar, HeadLockedBars.toolbar]),
          reason: 'the head-locked controls are registered for the hand rays');


      final mouse = OrionBinding.mouseRouter!;
      final origin = rt.registry.headLockedOrigin;
      final eyeWidth = rt.windows.eyeSize.width;
      int pointer = 100;
      Future<void> click(Finder finder) async {
        final centres = [for (final e in finder.evaluate())
          tester.getCenter(find.byElementPredicate((x) => identical(x, e)))];
        final left = centres.firstWhere((c) => c.dx < eyeWidth) - origin;
        // Physical desktop width maps onto the logical left eye.
        final raw = Offset(left.dx * 2, left.dy);
        final id = pointer++;
        expect(mouse.route(PointerDownEvent(pointer: id, device: 3,
          kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton, position: raw),
          GestureBinding.instance.handlePointerEvent), isTrue);
        expect(mouse.route(PointerUpEvent(pointer: id, device: 3,
          kind: PointerDeviceKind.mouse, position: raw),
          GestureBinding.instance.handlePointerEvent), isTrue);
        await tester.pump(const Duration(milliseconds: 400));
      }
      await tester.runAsync(() => rt.windows.close('home'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(rt.windows.byId('home'), isNull);
      await click(find.byKey(const ValueKey('toolbar-home')));
      expect(rt.windows.byId('home'), isNotNull);
      await click(find.byKey(const ValueKey('toolbar-more')));
      expect(rt.windows.byId('settings'), isNotNull);
      expect(rt.hub.mouseActive.value, isTrue);
      // No hand/gaze hover can overwrite the owned pointer.
      rt.hub.hands.value = [HandState(hand: Handedness.right,
        landmarks: List.filled(21, const Offset(0.5, 0.5)), pinch: 1,
        pinching: true, timestampMs: 1, id: 1)];
      await tester.pump(const Duration(milliseconds: 100));
      expect(rt.hub.handPointers.value, isEmpty);
      expect(rt.hub.pinching.value, isFalse);
      mouse.cancel();
      await tester.pump();
      expect(rt.hub.mouseActive.value, isFalse);
      HandClock.instance.stop();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      rt.dispose();
    });
  }
}
