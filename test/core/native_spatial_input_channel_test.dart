import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/platform/channels.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('orion/spatial_input');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('native barrier requires exact session epoch phase and both drains', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'session') return {'bridgeSession': 19};
      return {'bridgeSession': 19, 'epoch': 3, 'phase': 'drained', 'webDrained': true, 'externalDrained': true};
    });
    expect(await NativeSpatialInputChannel.session(), 19);
    expect(await NativeSpatialInputChannel.freeze(19, 3),
      (bridgeSession: 19, epoch: 3, webDrained: true, externalDrained: true));
    expect(calls.last.arguments, {'bridgeSession': 19, 'epoch': 3});
  });

  test('malformed, stale and incomplete acks do not authorize geometry', () async {
    final good = <String,Object>{'bridgeSession':19, 'epoch':3, 'phase':'drained',
      'webDrained':true, 'externalDrained':true};
    for (final response in [
      null, {...good, 'bridgeSession':20}, {...good, 'epoch':2},
      {...good, 'epoch':3.0}, {...good, 'phase':'incomplete'},
      {...good, 'webDrained':false}, {...good, 'externalDrained':false},
      {...good, 'webDrained':'true'},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => response);
      expect(await NativeSpatialInputChannel.freeze(19, 3), isNull);
    }
    messenger.setMockMethodCallHandler(channel, (_) async => {'bridgeSession':19.0});
    expect(await NativeSpatialInputChannel.session(), isNull);
    expect(await NativeSpatialInputChannel.freeze(19,0), isNull);
  });
}
