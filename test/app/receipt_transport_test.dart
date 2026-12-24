import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/native_compositor.dart';
import 'package:orion_vision/core/viewport_calibration.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'native projection receipt rejects older epochs, malformed payloads and detached camera',
    () async {
      const ch = MethodChannel('orion/test-projection');
      final bus =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bus.setMockMethodCallHandler(ch, (_) async => null);
      final client = NativeCompositorClient(channel: ch)
        ..active = true
        ..nativeCamera = true;
      final receipts = <CameraStamp>[];
      var lost = 0;
      client.onLiveProjection = receipts.add;
      client.onProjectionLost = () => lost++;
      Future<void> inject(Object? body) async {
        await bus.handlePlatformMessage(
          ch.name,
          ch.codec.encodeMethodCall(MethodCall('projectionPresented', body)),
          null,
        );
      }

      Map<String, String> stamp(String e, String at) => {
        'source': 'arcore-rear-upright',
        'epoch': e,
        'revision': '1',
        'captureNs': at,
      };
      await inject(stamp('4', '950000000'));
      await inject(stamp('3', '990000000'));
      await inject(stamp('4', '940000000'));
      await inject(stamp('4', '950000000'));
      await inject({...stamp('4', '999999999'), 'source': 'debug'});
      await inject({...stamp('4', '999999999'), 'captureNs': '-1'});
      expect(receipts, [(epoch: 4, revision: 1, timestampNs: 950000000)]);
      await inject(stamp('4', '970000000'));
      expect(receipts.last.timestampNs, 970000000);
      await client.leave('test fallback');
      expect(lost, 1);
      expect(client.lastProjectionReceipt, isNull);
      await inject(stamp('5', '980000000'));
      expect(receipts.length, 2);
      bus.setMockMethodCallHandler(ch, null);
    },
  );
}
