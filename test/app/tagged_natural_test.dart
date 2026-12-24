import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/tagged_natural.dart';
import 'package:orion_vision/core/geometry_transaction.dart';
import 'package:orion_vision/core/spatial_input_fence.dart';

class _Harness {
  int now = 10000000000;
  int abortCalls = 0;
  bool ready = true;
  GeometryTag? presented;
  final tx = GeometryTransaction();
  final scene = TaggedNaturalScene(Object(), 'exact-params', 2, 1);
  late final fence = SpatialInputFence(transaction:tx,nowNs:()=>now,sceneTag:()=>presented);
  Completer<bool>? holdDrain, holdPrepare;
  final log = <String>[];
  TaggedPrepare? latest;
  Completer<TaggedThaw?> admission = Completer<TaggedThaw?>();
  final sent = <(TaggedReceipt,bool)>[];
  late final coordinator = TaggedNaturalCoordinator(
    transaction:tx,fence:fence,nowNs:()=>now,bridgeSession:()=>9,
    ready:(_)=>ready,
    drainNative:(lease) async {
      log.add('drain');
      if (holdDrain != null && !await holdDrain!.future) return false;
      return fence.acknowledgeFlutterDrain(lease) && fence.acknowledgeWebDrain(lease) &&
          fence.acknowledgeExternalDrain(lease);
    },
    owner:(signature) async {
      expect(signature,'exact-params');
      log.add('owner');
      return (session:7,cameraEpoch:2,cameraRevision:1);
    },
    prepare:(signature,request) async {
      expect(signature,'exact-params');
      expect(fence.closed,isTrue);
      expect(fence.drained(fence.lease),isTrue);
      log.add('prepare');
      latest=request;
      return holdPrepare == null || await holdPrepare!.future;
    },
    admitNative:(proof,refresh) { sent.add((proof,refresh)); return admission.future; },
    presentedScene:(tag){presented=tag;},
    onAbort: () { abortCalls++; },
  );
  _Harness(){coordinator.observe(scene);}
  TaggedReceipt receipt(TaggedPrepare request,{int ordinal=1}) => (
    request: request,presentedNs:now,
    receipt:(tag:request.tag,latchOrdinal:ordinal,captureNs:now,uiPoseNs:now,
        swapSucceeded:true,poseValid:true,cameraVisible:true,worldUiVisible:true),
  );
  void dispose(){if (!admission.isCompleted) admission.complete(null); coordinator.dispose();fence.dispose();}
}

void main() {
  test('strict native wire rejects coercion, wrong mode, wrong epoch and absent success', () {
    final request=(bridgeSession:9,inputEpoch:2,
      tag:(session:7,generation:3,cameraEpoch:2,cameraRevision:1,mode:GeometryMode.natural));
    final payload=TaggedNaturalWire.encode(request);
    expect(TaggedNaturalWire.prepared({...payload,'phase':'prepared'},request),isTrue);
    expect(TaggedNaturalWire.prepared({...payload,'phase':'prepared','inputEpoch':3},request),isFalse);
    expect(TaggedNaturalWire.prepared({...payload,'phase':'prepared','generation':3.0},request),isFalse);
    expect(TaggedNaturalWire.prepared({...payload,'phase':'prepared','cameraRevision':'1'},request),isFalse);
    expect(TaggedNaturalWire.prepared({...payload,'phase':'prepared','mode':'cameraFrustum'},request),isFalse);
    final receipt={...payload,'latchOrdinal':1,'captureNs':90,'uiPoseNs':100,'presentedNs':110,
      'swapSucceeded':true,'poseValid':true,'cameraVisible':true,'worldUiVisible':true};
    expect(TaggedNaturalWire.receipt(receipt)?.request,request);
    expect(TaggedNaturalWire.receipt({...receipt,'cameraVisible':false}),isNull);
    expect(TaggedNaturalWire.receipt({...receipt,'presentedNs':89}),isNull);
    expect(TaggedNaturalWire.receipt({...receipt,'latchOrdinal':'1'}),isNull);
  });

  test('legacy remains V1, drain precedes prepare and exact ACK precedes render tag', () async {
    final h=_Harness(); addTearDown(h.dispose);
    expect(h.coordinator.requested,isFalse);
    expect(h.fence.permits(),isTrue);
    expect(h.coordinator.tagFor(h.scene),isNull);
    h.holdDrain=Completer<bool>(); h.holdPrepare=Completer<bool>();
    final pending=h.coordinator.begin();
    expect(h.log,['drain']);
    expect(h.fence.closed,isTrue);
    expect(h.coordinator.tagFor(h.scene),isNull);
    h.holdDrain!.complete(true);
    await Future<void>.delayed(Duration.zero);
    expect(h.log,['drain','owner','prepare']);
    final req=h.latest!;
    h.coordinator.receive(h.receipt(req));
    expect(h.presented,isNull);
    expect(h.coordinator.tagFor(h.scene),isNull);
    h.holdPrepare!.complete(true);
    expect(await pending,isTrue);
    // ACK alone is not a successful render or receipt.
    h.coordinator.receive(h.receipt(req));
    expect(h.presented,isNull);
    expect(h.coordinator.tagFor(h.scene),req.tag);
    h.coordinator.receive(h.receipt((bridgeSession:99,inputEpoch:req.inputEpoch,tag:req.tag)));
    expect(h.presented,isNull);
    h.coordinator.receive(h.receipt(req));
    expect(h.presented,isNull);
    expect(h.tx.committed,req.tag);
    expect(h.fence.closed,isTrue); // deliberately no native thaw
    expect(h.fence.permits(),isFalse);
  });

  test('scene supersession retires delayed ACK and retry uses fresh generation', () async {
    final h=_Harness(); addTearDown(h.dispose);
    h.holdPrepare=Completer<bool>();
    final pending=h.coordinator.begin();
    await Future<void>.delayed(Duration.zero);
    final old=h.latest!;
    h.coordinator.observe(TaggedNaturalScene(Object(),'changed-params',2,1));
    h.holdPrepare!.complete(true);
    expect(await pending,isFalse);
    h.coordinator.receive(h.receipt(old));
    expect(h.presented,isNull);
    expect(h.coordinator.tagFor(h.scene),isNull);
    expect(h.fence.closed,isTrue);
    h.holdPrepare=null;
    h.coordinator.observe(h.scene);
    expect(await h.coordinator.begin(),isTrue);
    final retry=h.latest!;
    expect(retry.tag.generation,greaterThan(old.tag.generation));
    expect(retry.inputEpoch,greaterThan(old.inputEpoch));
    expect(h.coordinator.tagFor(h.scene),retry.tag);
    h.coordinator.receive(h.receipt(old));
    expect(h.presented,isNull);
    h.coordinator.receive(h.receipt(retry));
    expect(h.presented,isNull);
    expect(h.fence.closed,isTrue);
  });

  test('exact thaw then refresh, native retirement forces a fresh freeze', () async {
    final h=_Harness(); addTearDown(h.dispose);
    expect(await h.coordinator.begin(),isTrue);
    final req=h.latest!;
    final lease=h.fence.lease;
    h.coordinator.tagFor(h.scene);
    h.coordinator.receive(h.receipt(req));
    expect(h.sent.length,1);
    expect(h.fence.closed,isTrue);
    h.admission.complete((request:req, deadlineNs:h.now+300000000));
    await Future<void>.delayed(Duration.zero);
    expect(h.fence.permits(),isTrue);
    expect(h.presented,req.tag);
    expect(h.coordinator.openedRequestFor(lease),req);
    h.admission=Completer<TaggedThaw?>();
    h.now += 20000000;
    h.coordinator.receive(h.receipt(req,ordinal:2));
    expect(h.sent.last.$2,isTrue);
    h.admission.complete((request:req, deadlineNs:h.now+300000000));
    await Future<void>.delayed(Duration.zero);
    expect(h.fence.permits(),isTrue);
    h.coordinator.retired(req);
    h.coordinator.retired(req);
    expect(h.abortCalls,1);
    expect(h.fence.closed,isTrue);
    expect(h.fence.lease.epoch,greaterThan(lease.epoch));
    expect(h.coordinator.openedRequestFor(lease),isNull);
  });

  test('mismatched native ACK never opens a closed lease', () async {
    final h=_Harness(); addTearDown(h.dispose);
    expect(await h.coordinator.begin(),isTrue);
    final req=h.latest!;
    final lease=h.fence.lease;
    h.coordinator.tagFor(h.scene);
    h.coordinator.receive(h.receipt(req));
    h.admission.complete((request:(bridgeSession:99,inputEpoch:req.inputEpoch,tag:req.tag),
      deadlineNs:h.now+300000000));
    await Future<void>.delayed(Duration.zero);
    expect(h.fence.closed,isTrue);
    expect(h.fence.lease.epoch,greaterThan(lease.epoch));
    expect(h.coordinator.openedRequestFor(lease),isNull);
    expect(h.abortCalls,1);
  });

  testWidgets('presentation watchdog clears missing or expired receipt without thaw', (tester) async {
    final h=_Harness(); addTearDown(h.dispose);
    expect(await h.coordinator.begin(),isTrue);
    final req=h.latest!;
    expect(h.coordinator.tagFor(h.scene),req.tag);
    h.coordinator.receive(h.receipt(req));
    expect(h.presented,isNull);
    h.now+=GeometryTransaction.liveNs+1;
    await tester.pump(const Duration(milliseconds:351));
    expect(h.presented,isNull);
    expect(h.coordinator.renderTag,isNull);
    expect(h.abortCalls,1);
    expect(h.fence.closed,isTrue);
    h.coordinator.receive(h.receipt(req));
    expect(h.presented,isNull);
    expect(h.fence.permits(),isFalse);
    h.admission.complete(null);
    await tester.pump();
  });
}
