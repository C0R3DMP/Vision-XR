import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/platform/channels.dart';
import 'package:orion_vision/app/tagged_natural.dart';
import 'package:orion_vision/core/geometry_transaction.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('orion/spatial_input');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('trial arm accepts only exact explicit bridge ACK; terminal exit exact', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel,(call) async {
      calls.add(call);
      if (call.method == 'armTrial') return {'bridgeSession':19,'phase':'trialArmed'};
      return call.method == 'endTrial';
    });
    expect(await NativeSpatialInputChannel.armTrial(0),isFalse);
    expect(calls,isEmpty);
    expect(await NativeSpatialInputChannel.armTrial(19),isTrue);
    expect(await NativeSpatialInputChannel.endTrial(19),isTrue);
    expect(calls.map((c)=>c.method),['armTrial','endTrial']);
    for (final payload in [null,{'bridgeSession':19.0,'phase':'trialArmed'},
      {'bridgeSession':20,'phase':'trialArmed'}, {'bridgeSession':19,'phase':'drained'}]) {
      messenger.setMockMethodCallHandler(channel,(_) async=>payload);
      expect(await NativeSpatialInputChannel.armTrial(19),isFalse);
    }
  });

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

  test('thaw and refresh require the exact echoed native receipt and disabled external input', () async {
    final tag=(session:7,generation:2,cameraEpoch:4,cameraRevision:1,mode:GeometryMode.natural);
    final proof=(request:(bridgeSession:19,inputEpoch:3,tag:tag),presentedNs:110,
      receipt:(tag:tag,latchOrdinal:5,captureNs:90,uiPoseNs:100,swapSucceeded:true,
        poseValid:true,cameraVisible:true,worldUiVisible:true));
    final expected=TaggedNaturalWire.proof(proof);
    for(final refresh in [false,true]) {
      final good={...expected,'phase':refresh?'refreshed':'thawed','deadlineNs':150,
        'webAdmitted':true,'externalDrained':true,'externalEnabled':false};
      messenger.setMockMethodCallHandler(channel,(call) async {
        expect(call.method,refresh?'refresh':'thaw'); expect(call.arguments,expected); return good;
      });
      expect(await NativeSpatialInputChannel.admitTagged(proof,refresh),
          (request:proof.request,deadlineNs:150));
      for(final bad in [{...good,'latchOrdinal':6},{...good,'captureNs':90.0},
        {...good,'externalEnabled':true},{...good,'deadlineNs':0}]) {
        messenger.setMockMethodCallHandler(channel,(_) async=>bad);
        expect(await NativeSpatialInputChannel.admitTagged(proof,refresh),isNull);
      }
    }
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
