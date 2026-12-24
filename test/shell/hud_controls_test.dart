import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/di.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_tracker.dart' show HandClock;
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/places.dart' show windowWorldPose;
import 'package:orion_vision/core/spatial.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;
import 'package:orion_vision/shell/head_locked.dart';
import 'package:orion_vision/shell/ray_caster.dart';
import 'package:orion_vision/shell/shell_screen.dart';

/// Every head-locked control (the top bar's Orion mark, the toolbar's
/// buttons) pressed by a hand through the real pointer path of the running
/// shell (OrionRuntime, ShellScreen, PointerSynth, RayCaster), in both
/// passthrough modes: Flutter draws everything, and the native compositor's
/// layout (Flutter's surface twice the screen's height, the head-locked layer
/// in the bottom row), entered after the shell has started, as on the phone.
///
/// Session a6b2bb39 (2026-11-18, native compositor on): 38 pinches at the
/// toolbar's eye px went "on nothing". The shell moves the bars into the
/// bottom row when the compositor comes on; the old bars' dispose ran after
/// the new bars had registered and removed their entries from the registry,
/// so no hand ray met a head-locked control again in that run.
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
    testWidgets('every HUD control fires from a hand pinch through the real pointer path ($mode passthrough)', (tester) async {
      tester.view.physicalSize = const Size(3088, 1440);
      tester.view.devicePixelRatio = 3.5;
      addTearDown(tester.view.reset);
      final rt = (await tester.runAsync(OrionRuntime.create))!;
      rt.settings.stereo = true;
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
        // Native startup includes real marker I/O before its simulated settle.
        // Poll the actual readiness condition, retaining a bounded deadline.
        for (var i = 0; i < 100 && !rt.compositor.active; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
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

      var t = 1000;
      var id = 100;
      final origin = rt.registry.headLockedOrigin;
      final eyeW = rt.windows.eyeSize.width;
      // A hand whose ray goes through the left eye px [eyePx], open or pinching.
      HandState hand(Offset eyePx, bool pinching) {
        final scene = rt.sceneFor(rt.windows.eyeSize);
        final (o, d) = RayCaster.eyeRay(scene, eyePx, rt.registry.drawnPose);
        return HandState(
          hand: Handedness.right,
          landmarks: List.filled(21, const Offset(0.5, 0.5)),
          pinch: pinching ? 1 : 0,
          pinching: pinching,
          timestampMs: t,
          id: id,
          rayOrigin: wp(o),
          rayDir: wp(d),
        );
      }

      Future<void> pinchAt(Finder f, {bool last = false}) async {
        // The left eye's copy (the right eye's ignores pointers); its global
        // px less the head-locked layer's origin is its left eye px.
        final centres = [for (final e in f.evaluate()) tester.getCenter(find.byElementPredicate((x) => identical(x, e)))];
        final left = centres.where((c) => c.dx < eyeW);
        final global = last ? left.last : left.first;
        final eyePx = global - origin;
        id++;
        Future<void> frame(bool pinching) async {
          t += 33;
          rt.hub.hands.value = [hand(eyePx, pinching)];
          await tester.pump(const Duration(milliseconds: 33));
        }

        for (var i = 0; i < 3; i++) {
          await frame(false);
        }
        for (var i = 0; i < 3; i++) {
          await frame(true);
        }
        for (var i = 0; i < 3; i++) {
          await frame(false);
        }
        rt.hub.hands.value = const [];
        await tester.pump(const Duration(milliseconds: 300));
      }

      Future<void> close(String id) async {
        await tester.runAsync(() => rt.windows.close(id));
        await tester.pump(const Duration(milliseconds: 400));
        expect(rt.windows.byId(id), isNull);
      }

      // Home: closed first; the toolbar's home button opens it again.
      await close('home');
      await pinchAt(find.byKey(const ValueKey('toolbar-home')));
      expect(rt.windows.byId('home'), isNotNull, reason: 'toolbar home fired');

      // Recenter: one action brings the Home View back in front.
      await close('home');
      await pinchAt(find.byKey(const ValueKey('toolbar-recenter')));
      expect(rt.windows.byId('home'), isNotNull, reason: 'toolbar recenter fired and brought the Home View');

      // Recenter with the head turned 60 degrees and walked metres away
      // (ARCore tracking), the Home View open where it was: one press puts
      // it 1.2 m straight ahead of the wearer.
      var tUs = 1000000000;
      List<double> arPose(double a, double x, double y, double z) {
        final c = math.cos(a), sn = math.sin(a);
        return [c, 0, -sn, 0, 0, 1, 0, 0, sn, 0, c, 0, x, y, z, 1];
      }

      void arFrame(double a, double x, double y, double z) {
        tUs += 33333;
        // The rotation sensor's sample of the same moment (its own yaw).
        rt.head.addRotation(HeadPose(yaw: -a, pitch: 0, roll: 0, timestampUs: tUs));
        rt.head.onArFrame(ArFrame(tracking: 'tracking', timestampUs: tUs, pose: arPose(a, x, y, z)));
      }

      for (var i = 0; i < 20; i++) {
        arFrame(0, 0, 0, 0);
      }
      for (var i = 1; i <= 90; i++) {
        final f = i / 90;
        arFrame(-math.pi / 3 * f, 2 * f, 0, 3 * f);
      }
      await tester.pump(const Duration(milliseconds: 50));
      final before = rt.hub.head.value;
      expect(before.yaw, closeTo(math.pi / 3, 0.05), reason: 'turned 60 degrees right');
      expect(Vector3(before.x, before.y, before.z).length, greaterThan(3), reason: 'walked metres away');
      expect(rt.windows.byId('home'), isNotNull);
      await pinchAt(find.byKey(const ValueKey('toolbar-recenter')));
      final head = rt.hub.head.value;
      final home = rt.windows.byId('home')!;
      final hp = windowWorldPose(worldFrameOf(home.anchorMode, home.anchor.frame, head), home.anchor.yaw, home.anchor.pitch, home.anchor.distanceM);
      final rel = hp.centre - Vector3(head.x, head.y, head.z);
      final fwd = Vector3(math.sin(head.yaw), 0, math.cos(head.yaw));
      final right = Vector3(math.cos(head.yaw), 0, -math.sin(head.yaw));
      expect(head.yaw.abs(), lessThan(0.02), reason: 'the wearer\'s direction is straight ahead now');
      expect(rel.dot(fwd), closeTo(1.2, 0.05), reason: 'the Home View 1.2 m in front');
      expect(rel.dot(right).abs(), lessThan(0.05), reason: 'centred: $rel');

      expect(find.byKey(const ValueKey('toolbar-ptt')), findsNothing);

      // More: Settings.
      await pinchAt(find.byKey(const ValueKey('toolbar-more')));
      expect(rt.windows.byId('settings'), isNotNull, reason: 'toolbar more opened Settings');

      expect(rt.windows.byId('orion'), isNull);
      HandClock.instance.stop();
      await tester.pumpWidget(const SizedBox());
      // Drain the stock compositor startup marker once the shell is unmounted.
      await tester.pump(const Duration(seconds: 5));
      rt.dispose();
    });
  }
}
