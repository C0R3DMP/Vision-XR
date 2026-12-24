import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/di.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/input.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Camera restart FIFO and early/late matching failure ownership', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('orion_camera_race');
      final m =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final names = [
        'orion/audio',
        'orion/camera',
        'orion/hands/control',
        'orion/log',
        'orion/shizuku',
        'orion/spatial',
        'orion/wake',
        'orion/web',
        'orion/record',
        'orion/compositor',
        'orion/system',
        'orion/perf',
        'orion/hands/models',
      ];
      final streams = [
        'orion/hands',
        'orion/hands/mask',
        'orion/head',
        'orion/keys',
        'orion/log/events',
        'orion/wake/events',
        'orion/web/events',
        'orion/record/events',
        'orion/spatial',
      ];
      m.setMockMethodCallHandler(
        const MethodChannel('orion/shell'),
        (call) async => call.method == 'externalFilesDir' ? dir.path : null,
      );
      for (final n in names) {
        m.setMockMethodCallHandler(MethodChannel(n), (call) async => null);
      }
      for (final n in streams) {
        m.setMockStreamHandler(
          EventChannel(n),
          MockStreamHandler.inline(onListen: (_, _) {}),
        );
      }
      MockStreamHandlerEventSink? sink;
      const statuses = EventChannel('orion/camera/status');
      m.setMockStreamHandler(
        statuses,
        MockStreamHandler.inline(
          onListen: (_, s) {
            sink = s;
          },
        ),
      );
      final rt = await OrionRuntime.create();
      rt.spatial.arcore = false;
      final calls = <String>[];
      final pending = <Completer<Map<String, Object?>>>[];
      const cam = MethodChannel('orion/camera');
      m.setMockMethodCallHandler(cam, (c) async {
        if (c.method == 'stop') {
          calls.add('stop');
          return null;
        }
        if (c.method == 'start') {
          calls.add('start');
          final f = Completer<Map<String, Object?>>();
          pending.add(f);
          return f.future;
        }
        return null;
      });
      Future<void> turn() => Future<void>.delayed(Duration.zero);
      Future<void> waitStarts(int n) async {
        for (var i = 0; i < 100 && pending.length < n; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(pending.length, n);
      }

      Map<String, Object?> reply(int id) => {
        'textureId': id,
        'mode': 'camerax',
        'width': 1280,
        'height': 720,
      };
      var disposed = false;
      try {
        final first = rt.startSensors();
        await waitStarts(1);
        expect(sink, isNotNull);
        sink!.success({
          'event': 'cameraError',
          'textureId': 10,
          'reason': 'early',
        });
        await turn();
        pending[0].complete(reply(10));
        await first;
        expect(rt.cameraTextureId.value, isNull);
        expect(rt.cameraError, contains('early'));
        final a = rt.restartCamera();
        await waitStarts(2);
        final b = rt.restartCamera();
        await turn();
        expect(calls, ['start', 'stop', 'start']);
        pending[1].complete(reply(11));
        await a;
        await waitStarts(3);
        pending[2].complete(reply(12));
        await b;
        expect(calls, ['start', 'stop', 'start', 'stop', 'start']);
        expect(rt.cameraTextureId.value, 12);
        expect(rt.cameraError, isNull);
        // A sentinel hand state establishes that a stale error leaves current
        // input alone and the matching error clears it. Real pointer cancel
        // behavior is covered in the shell replay test.
        const sentinel = HandState(hand: Handedness.right, landmarks: [],
          pinch: 1, pinching: true, timestampMs: 1);
        rt.hub.hands.value = const [sentinel];
        sink!.success({
          'event': 'cameraError',
          'textureId': 11,
          'reason': 'stale',
        });
        await turn();
        expect(rt.cameraTextureId.value, 12);
        expect(rt.hub.hands.value, [sentinel]);
        sink!.success({
          'event': 'cameraError',
          'textureId': 12,
          'reason': 'current',
        });
        await turn();
        expect(rt.cameraTextureId.value, isNull);
        expect(rt.cameraError, 'current');
        expect(rt.hub.hands.value, isEmpty);
        sink!.success({
          'event': 'fallback',
          'textureId': 12,
          'reason': 'old fallback',
        });
        await turn();
        expect(
          rt.cameraTextureId.value,
          isNull,
          reason: 'known failed texture cannot be resurrected by fallback',
        );
        // A permission prompt from a previous enable cannot activate
        // native apps after the user toggles the feature off.
        final permission = Completer<bool>();
        final requested = Completer<void>();
        var binds = 0;
        const shizuku = MethodChannel('orion/shizuku');
        m.setMockMethodCallHandler(shizuku, (call) async {
          if (call.method == 'status') {
            return {'running': true, 'granted': false, 'bound': false};
          }
          if (call.method == 'requestPermission') {
            requested.complete();
            return permission.future;
          }
          if (call.method == 'bind') {
            binds++;
            return true;
          }
          return null;
        });
        rt.settings.shizukuEnabled = true;
        final enable = rt.applyShizuku();
        await requested.future;
        rt.settings.shizukuEnabled = false;
        await rt.applyShizuku();
        permission.complete(true);
        await enable;
        expect(rt.hub.nativeApps, isFalse);
        expect(binds, 0);
        // A failed current ARCore fallback clears its old texture, but an
        // old fallback must not be allowed to replace a new camera.
        rt.cameraMode = 'arcore';
        rt.cameraTextureId.value = 33;
        sink!.success({
          'event': 'fallbackError',
          'previousTextureId': 33,
          'reason': 'fallback failed',
        });
        await turn();
        expect(rt.cameraMode, 'camerax');
        expect(rt.cameraTextureId.value, isNull);
        expect(rt.cameraError, 'fallback failed');
        rt.cameraMode = 'arcore';
        rt.cameraTextureId.value = 34;
        sink!.success({
          'event': 'fallbackError',
          'previousTextureId': 33,
          'reason': 'stale fallback',
        });
        await turn();
        expect(rt.cameraTextureId.value, 34);
        // An early error for the replacement can arrive before its matching
        // fallback: both old AR and failed CameraX must be discarded.
        sink!.success({
          'event': 'cameraError',
          'textureId': 35,
          'reason': 'early fallback surface',
        });
        await turn();
        sink!.success({
          'event': 'fallback',
          'previousTextureId': 34,
          'textureId': 35,
        });
        await turn();
        expect(rt.cameraMode, 'camerax');
        expect(rt.cameraTextureId.value, isNull);
        expect(rt.cameraError, 'early fallback surface');
        // The remaining disposal test starts with no active texture.
        rt.cameraTextureId.value = null;
        rt.hub.hands.value = const [sentinel];
        final c = rt.restartCamera();
        await waitStarts(4);
        expect(rt.hub.hands.value, isEmpty);
        rt.dispose();
        disposed = true;
        pending[3].complete(reply(13));
        await c;
        expect(rt.cameraTextureId.value, isNull);
      } finally {
        if (!disposed) rt.dispose();
        await turn();
        HandClock.instance.stop();
        for (final n in names) {
          m.setMockMethodCallHandler(MethodChannel(n), null);
        }
        for (final n in streams) {
          m.setMockStreamHandler(EventChannel(n), null);
        }
        m.setMockStreamHandler(statuses, null);
        m.setMockMethodCallHandler(const MethodChannel('orion/shell'), null);
        await dir.delete(recursive: true);
      }
    });
  });
}
