import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/native_compositor.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/shell/scene.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final scene = SceneGeometry(
    eyeSize: const Size(540, 440),
    viewer: ViewerProfile.g05,
    screen: const ScreenGeometry(
      sizeLogical: Size(1080, 440),
      pixelRatio: 1,
      xdpi: 347,
    ),
    stereo: true,
    cameraAspect: 16 / 9,
    cameraHfovDeg: 66,
    fillPassthrough: false,
  );
  Future<void> sync(
    NativeCompositorClient c, {
    bool want = true,
    int request = 0,
    int retire = 0,
  }) => c.sync(
    want: want,
    scene: scene,
    screenLogical: const Size(1080, 440),
    dpr: 1,
    arcore: true,
    rollSign: 1,
    camLatencyMs: 0,
    predictMs: 0,
    flipCam: false,
    flipUi: false,
    requestedProjectionEpoch: request,
    retiringProjectionEpoch: retire,
  );

  test(
    'in-flight native viewport update is followed by latest explicit cancel, not stale intermediate epoch',
    () async {
      const ch = MethodChannel('orion/test-queue-cancel');
      final bus =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final release = Completer<void>(), entered = Completer<void>();
      final seen = <Map>[];
      bus.setMockMethodCallHandler(ch, (call) async {
        if (call.method == 'update') {
          seen.add(call.arguments as Map);
          if (seen.length == 1) {
            entered.complete();
            await release.future;
          }
        }
        return null;
      });
      final client = NativeCompositorClient(channel: ch)
        ..active = true
        ..nativeCamera = true;
      final old = sync(client, request: 7);
      await entered.future;
      await sync(client, request: 8);
      await sync(client, retire: 7);
      release.complete();
      await old;
      expect(seen.length, 2);
      expect(seen[0]['projectionEpoch'], '7');
      expect(seen[1].containsKey('projectionEpoch'), isFalse);
      expect(seen[1]['retiringProjectionEpoch'], '7');
      final retired = <int>[];
      client.onLegacyViewport = retired.add;
      await bus.handlePlatformMessage(
        ch.name,
        ch.codec.encodeMethodCall(
          const MethodCall('legacyViewportPresented', {'epoch': '7'}),
        ),
        null,
      );
      expect(retired, [7]);
      bus.setMockMethodCallHandler(ch, null);
    },
  );

  test(
    'latest teardown queued during viewport update really leaves native layout',
    () async {
      const ch = MethodChannel('orion/test-queue-leave');
      final bus =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final release = Completer<void>(), entered = Completer<void>();
      final calls = <String>[];
      final leaveEntered = Completer<void>(), leaveReply = Completer<void>();
      bus.setMockMethodCallHandler(ch, (call) async {
        calls.add(call.method);
        if (call.method == 'update') {
          entered.complete();
          await release.future;
        }
        if (call.method == 'leave') {
          leaveEntered.complete();
          await leaveReply.future;
        }
        return null;
      });
      final client = NativeCompositorClient(channel: ch)
        ..active = true
        ..nativeCamera = true;
      var lost = 0;
      client.onProjectionLost = () {
        expect(client.active, isFalse);
        lost++;
      };
      final update = sync(client, request: 9);
      await entered.future;
      await sync(client, want: false, retire: 9);
      release.complete();
      await leaveEntered.future;
      expect(client.active, isTrue);
      expect(lost, 0);
      leaveReply.complete();
      await update;
      expect(calls, ['update', 'leave']);
      expect(client.active, isFalse);
      expect(lost, 1);
      bus.setMockMethodCallHandler(ch, null);
    },
  );
}
