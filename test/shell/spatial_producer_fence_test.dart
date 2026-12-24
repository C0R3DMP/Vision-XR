import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart' show HoverTarget;
import 'package:orion_vision/core/geometry_transaction.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/spatial_input_fence.dart';
import 'package:orion_vision/core/platform/channels.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/pointer_synth.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/shell/spatial_pointer_dispatch.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

class Gate {
  final tx = GeometryTransaction();
  GeometryTag? sceneTag;
  int now = 10000000000;
  late final fence = SpatialInputFence(transaction: tx, nowNs: () => now, sceneTag: () => sceneTag);
  Gate() { tx.attachOwner(1, 1, 1); }

  void reopen(SpatialInputLease lease) {
    final tag = tx.rollback(now)!;
    expect(tx.acknowledgePrepared(tag, now), isTrue);
    expect(tx.presented((
      tag: tag, latchOrdinal: tag.generation, captureNs: now, uiPoseNs: now,
      swapSucceeded: true, poseValid: true, cameraVisible: true, worldUiVisible: true,
    ), now), isTrue);
    sceneTag = tag;
    expect(fence.acknowledgeFlutterDrain(lease), isTrue);
    expect(fence.acknowledgeWebDrain(lease), isTrue);
    expect(fence.acknowledgeExternalDrain(lease), isTrue);
    expect(fence.acknowledgeWebThaw(lease, tag), isTrue);
    expect(fence.acknowledgeExternalThaw(lease, tag), isTrue);
    expect(fence.openExact(lease, tag), isTrue);
  }
  SpatialWire? wire(SpatialInputLease lease) {
    final tag = sceneTag;
    if (tag == null || !fence.admits(lease)) return null;
    return SpatialWire(bridgeSession:9,epoch:lease.epoch,renderSession:tag.session,
      generation:tag.generation,cameraEpoch:tag.cameraEpoch,cameraRevision:tag.cameraRevision,mode:tag.mode.name);
  }
  int tick() { now += 1000000; return now ~/ 1000; }
}

SceneGeometry scene() => SceneGeometry(
  eyeSize: const Size(400, 300), viewer: ViewerProfile.g10,
  screen: ScreenGeometry.s22Ultra, stereo: false,
  cameraAspect: 16 / 9, cameraHfovDeg: 75, fillPassthrough: false,
);
HandState hand(int capture, {required bool pinching, bool armed = true}) => HandState(
  hand: Handedness.right, id: 1, captureUs: capture, timestampMs: capture ~/ 1000,
  landmarks: List.filled(21, const Offset(.5, .5)), pinch: pinching ? 1 : 0,
  pinching: pinching, armed: armed,
  rayOrigin: (x: 0.0, y: 0.0, z: 0.0), rayDir: (x: 0.0, y: 0.0, z: 1.0),
);

void main() {
  testWidgets('held hand cancels; closed or retained old samples cannot click after thaw', (tester) async {
    final g = Gate(), hub = InputHub(), registry = RegionRegistry();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0), inputFence: g.fence, spatialWireFor: g.wire);
    final s = scene();
    final synth = PointerSynth(hub: hub, windows: wm, registry: registry, scene: () => s,
      inputFence: g.fence)..start();
    int downs = 0, cancels = 0, taps = 0;
    await tester.pumpWidget(MaterialApp(home: Listener(
      onPointerDown: (_) => downs++, onPointerCancel: (_) => cancels++,
      child: GestureDetector(onTap: () => taps++, behavior: HitTestBehavior.opaque,
        child: const SizedBox.expand()),
    )));
    hub.hands.value = [hand(g.tick(), pinching: false)];
    final closed = hand(g.tick(), pinching: true);
    hub.hands.value = [closed];
    expect(downs, 1);
    final lease = g.fence.beginFreeze()!;
    expect(synth.drainSpatial(lease), isTrue);
    expect(cancels, 1);
    g.reopen(lease);
    hub.hands.value = [closed]; // retained capture before thaw
    hub.hands.value = [hand(g.tick(), pinching: true)];
    hub.hands.value = [hand(g.tick(), pinching: true)];
    expect(downs, 1);
    expect(taps, 0);
    hub.hands.value = [hand(g.tick(), pinching: false)];
    hub.hands.value = [hand(g.tick(), pinching: true)];
    hub.hands.value = [hand(g.tick(), pinching: false)];
    await tester.pump();
    expect(downs, 2);
    expect(taps, 1);
    synth.stop(); wm.dispose(); hub.dispose(); g.fence.dispose();
  });

  testWidgets('assistant delayed tap and drag cancel once and cannot release in new lease', (tester) async {
    final g = Gate(), hub = InputHub(), registry = RegionRegistry();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0), inputFence: g.fence, spatialWireFor: g.wire);
    final s = scene();
    final synth = PointerSynth(hub: hub, windows: wm, registry: registry, scene: () => s,
      inputFence: g.fence)..start();
    int downs = 0, cancels = 0, ups = 0, taps = 0;
    await tester.pumpWidget(MaterialApp(home: Listener(
      onPointerDown: (_) => downs++, onPointerCancel: (_) => cancels++, onPointerUp: (_) => ups++,
      child: GestureDetector(onTap: () => taps++, behavior: HitTestBehavior.opaque,
        child: const SizedBox.expand()),
    )));
    synth.tapAt(const Offset(200, 150));
    final drag = synth.dragFromTo(const Offset(200, 150), const Offset(205, 150), 120);
    expect(downs, 2);
    final lease = g.fence.beginFreeze()!;
    expect(synth.drainSpatial(lease), isTrue);
    expect(cancels, 2);
    g.reopen(lease);
    await tester.pump(const Duration(milliseconds: 150));
    await drag;
    expect(ups, 0);
    expect(taps, 0);
    synth.tapAt(const Offset(200, 150));
    await tester.pump(const Duration(milliseconds: 65));
    expect(ups, 1);
    expect(taps, 1);
    synth.stop(); wm.dispose(); hub.dispose(); g.fence.dispose();
  });

  test('live tracker rejects pre-thaw and synthetic samples in tagged mode', () {
    final g = Gate(), hub = InputHub();
    final tracker = HandTracker(hub, inputFence: g.fence, nowUs: () => g.now ~/ 1000);
    HandFrame sample(int t) => HandFrame(hands: const [], tMs: t ~/ 1000, width: 640, height: 480,
      captureUs: t, sentUs: t, rateHz: 30, inferenceMs: 0);
    tracker.ingestLive(sample(g.tick()));
    expect(tracker.frames, 1);
    final lease = g.fence.beginFreeze()!;
    tracker.cancelLiveContacts();
    final preThaw = g.tick();
    tracker.ingestLive(sample(preThaw));
    g.reopen(lease);
    tracker.ingestLive(sample(preThaw));
    tracker.ingest(sample(g.tick())); // synthetic direct ingress
    expect(tracker.frames, 1);
    tracker.ingestLive(sample(g.tick()));
    expect(tracker.frames, 2);
    tracker.stop(); hub.dispose(); g.fence.dispose();
  });

  for (final afterRepeats in [false, true]) {
    testWidgets('actual HoverTarget stops hold repeats on freeze ($afterRepeats)', (tester) async {
      final g = Gate(), ledger = SpatialPointerDispatch(g.fence);
      var taps = 0;
      await tester.pumpWidget(MaterialApp(home: Center(child: HoverTarget(
        onTap: () => taps++, repeatOnHold: const Duration(milliseconds: 50),
        child: const SizedBox(width: 200, height: 200),
      ))));
      final send = GestureBinding.instance.handlePointerEvent;
      const pos = Offset(400, 300);
      ledger.route(const PointerDownEvent(pointer: 501, device: 7, position: pos), send);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(Duration(milliseconds: afterRepeats ? 550 : 100));
      await tester.pump(const Duration(milliseconds: 100));
      final count = taps;
      if (afterRepeats) {
        expect(count, greaterThan(0));
      } else {
        expect(count, 0);
      }
      final lease = g.fence.beginFreeze()!;
      ledger.cancelAll();
      await tester.pump(const Duration(milliseconds: 500));
      expect(taps, count);
      g.reopen(lease);
      ledger.route(const PointerUpEvent(pointer: 501, device: 7, position: pos), send);
      expect(taps, count);
      ledger.route(const PointerDownEvent(pointer: 502, device: 7, position: pos), send);
      ledger.route(const PointerUpEvent(pointer: 502, device: 7, position: pos), send);
      expect(taps, count + 1);
      g.fence.dispose();
    });
  }

  testWidgets('window raw contact drains once, blocked actions never reach web bridge', (tester) async {
    final g = Gate(), hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0), inputFence: g.fence, spatialWireFor: g.wire);
    final s = scene();
    final interaction = WindowInteraction(windows: wm, hub: hub, scene: () => s, inputFence: g.fence);
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('orion/web');
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'create') return {'textureId': 7};
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await wm.open(const WindowSpec(id: 'web', title: 'web', kind: WindowKind.web, url: 'https://example.com', widthM: .5));
    await tester.pump();
    const size = Size(100, 100);
    void emit(PointerEvent e) => interaction.regionPointer('web', WindowRegionKind.content, null, e, size);
    emit(const PointerDownEvent(pointer: 10, position: Offset(20, 30)));
    await tester.pump();
    List<Object?> actions() => calls.where((c) => c.method == 'touch').map((c) => (c.arguments as Map)['action']).toList();
    expect(actions(), ['down']);
    final lease = g.fence.beginFreeze()!;
    expect(await interaction.cancelActive(), isTrue);
    expect(await wm.drainSpatial(lease), isTrue);
    emit(const PointerUpEvent(pointer: 10, position: Offset(20, 30)));
    expect((await wm.inject('web', const InputAction.tap(.2,.3))).ok, isFalse);
    await wm.mouseWheel('web', const Offset(.2,.3), const Offset(0,20));
    expect(actions(), ['down','cancel']);
    expect(calls.where((c) => c.method == 'tap' || c.method == 'mouseWheel'), isEmpty);
    g.reopen(lease);
    emit(const PointerUpEvent(pointer: 10, position: Offset(20, 30)));
    expect(actions(), ['down','cancel']);
    emit(const PointerDownEvent(pointer: 11, position: Offset(20, 30)));
    emit(const PointerUpEvent(pointer: 11, position: Offset(20, 30)));
    await tester.pump();
    expect(actions(), ['down','cancel','down','up']);
    wm.dispose(); hub.dispose(); g.fence.dispose();
  });
  testWidgets('concurrent and superseded drains await actual raw cancel completion', (tester) async {
    final g = Gate(), hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0), inputFence: g.fence, spatialWireFor: g.wire);
    final completer = Completer<void>();
    var cancels = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('orion/web');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'create') return {'textureId': 9};
      if (call.method == 'touch' && (call.arguments as Map)['action'] == 'cancel') {
        cancels++;
        await completer.future;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await wm.open(const WindowSpec(id: 'web', title: 'web', kind: WindowKind.web, url: 'https://example.com', widthM: .5));
    await tester.pump();
    await wm.contentTouch('web', 'down', const Offset(.2,.3));
    final first = g.fence.beginFreeze()!;
    final a = wm.drainSpatial(first);
    final b = wm.drainSpatial(first);
    final newer = g.fence.beginFreeze()!;
    final c = wm.drainSpatial(newer);
    final completed = <bool>[];
    unawaited(a.then(completed.add));
    unawaited(b.then(completed.add));
    unawaited(c.then(completed.add));
    await tester.pump();
    expect(cancels, 1);
    expect(completed, isEmpty);
    completer.complete();
    await tester.pump();
    expect(await a, isFalse);
    expect(await b, isFalse);
    expect(await c, isTrue);
    expect(cancels, 1);
    wm.dispose(); hub.dispose(); g.fence.dispose();
  });

  testWidgets('raw cancel failure cannot become a successful later Dart drain', (tester) async {
    final g = Gate(), hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0), inputFence: g.fence, spatialWireFor: g.wire);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('orion/web');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'create') return {'textureId': 9};
      if (call.method == 'touch' && (call.arguments as Map)['action'] == 'cancel') {
        throw PlatformException(code: 'cancel_failed');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await wm.open(const WindowSpec(id: 'web', title: 'web', kind: WindowKind.web, url: 'https://example.com', widthM: .5));
    await tester.pump();
    await wm.contentTouch('web', 'down', const Offset(.2,.3));
    final lease = g.fence.beginFreeze()!;
    expect(await wm.drainSpatial(lease), isFalse);
    final later = g.fence.beginFreeze()!;
    expect(await wm.drainSpatial(later), isFalse);
    wm.dispose(); hub.dispose(); g.fence.dispose();
  });

  testWidgets('prior tagged raw token cannot release or cancel fresh same-window contact', (tester) async {
    final g = Gate(), hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0), inputFence: g.fence, spatialWireFor: g.wire);
    final actions = <Object?>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('orion/web');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'create') return {'textureId': 9};
      if (call.method == 'touch') actions.add((call.arguments as Map)['action']);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await wm.open(const WindowSpec(id: 'web', title: 'web', kind: WindowKind.web, url: 'https://example.com', widthM: .5));
    await tester.pump();
    final first = g.fence.beginFreeze()!;
    g.reopen(first);
    final token = Object();
    const p = Offset(.2,.3);
    await wm.contentTouch('web', 'down', p, ownerLease: first, contactToken: token);
    final second = g.fence.beginFreeze()!;
    expect(await wm.drainSpatial(second), isTrue);
    g.reopen(second);
    final next = Object();
    await wm.contentTouch('web', 'down', p, ownerLease: second, contactToken: next);
    await wm.contentTouch('web', 'up', p, ownerLease: first, contactToken: token);
    await wm.contentTouch('web', 'cancel', p, ownerLease: first, contactToken: token);
    await wm.contentTouch('web', 'cancel', p, ownerLease: second, contactToken: token);
    expect(actions, ['down','cancel','down']);
    await wm.contentTouch('web', 'up', p, ownerLease: second, contactToken: next);
    expect(actions, ['down','cancel','down','up']);
    wm.dispose(); hub.dispose(); g.fence.dispose();
  });

  testWidgets('actual web dispatch retains opened lease and window/contact identity; legacy maps unchanged', (tester) async {
    final g=Gate(), hub=InputHub();
    final calls=<MethodCall>[];
    final external=<MethodCall>[];
    bool rejectNextDown=false;
    final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const web=MethodChannel('orion/web'), shizuku=MethodChannel('orion/shizuku');
    messenger.setMockMethodCallHandler(web,(call) async {
      calls.add(call);
      if (call.method=='create') return {'textureId':9};
      if (call.method=='mouseWheel') return true;
      if (rejectNextDown && call.method=='touch' && (call.arguments as Map)['action']=='down') {
        rejectNextDown=false;
        throw PlatformException(code:'spatial_input_closed');
      }
      return null;
    });
    messenger.setMockMethodCallHandler(shizuku,(call) async {
      external.add(call);
      if (call.method=='createWindow') return {'textureId':10};
      return null;
    });
    final wm=WindowManagerImpl(input:hub,currentGaze:()=> (0.0,0.0),
      inputFence:g.fence,spatialWireFor:g.wire);
    try {
      await wm.open(const WindowSpec(id:'web',title:'web',kind:WindowKind.web,url:'https://example.com',widthM:.5));
      expect((await wm.inject('web',TapAction(.1,.2))).ok,isTrue);
      final legacy=calls.last.arguments as Map;
      expect(legacy,{'id':'web','x':.1,'y':.2,'holdMs':60});
      final first=g.fence.beginFreeze()!;
      g.reopen(first);
      final created=calls.firstWhere((c)=>c.method=='create').arguments as Map;
      final generation=created['generation'];
      expect((await wm.inject('web',TapAction(.2,.3))).ok,isTrue);
      final tap=calls.last.arguments as Map;
      expect(tap['generation'],generation);
      expect(tap['spatial'],g.wire(first)!.envelope);
      await wm.mouseWheel('web',const Offset(.25,.5),const Offset(0,20));
      expect(calls.last.method,'mouseWheel');
      expect((calls.last.arguments as Map)['spatial'],g.wire(first)!.envelope);
      final token=Object();
      await wm.contentTouch('web','down',const Offset(.1,.2),ownerLease:first,contactToken:token);
      final down=calls.last.arguments as Map;
      final contact=down['contactId'];
      await wm.contentTouch('web','move',const Offset(.3,.4),ownerLease:first,contactToken:token);
      final move=calls.last.arguments as Map;
      expect(move['contactId'],contact);
      expect(move['spatial'],down['spatial']);
      final second=g.fence.beginFreeze()!;
      expect(await wm.drainSpatial(second),isTrue);
      final cancel=calls.last.arguments as Map;
      expect(cancel['action'],'cancel');
      expect(cancel['contactId'],contact);
      expect(cancel['spatial'],down['spatial']);
      g.reopen(second);
      final next=Object();
      await wm.contentTouch('web','down',const Offset(.2,.3),ownerLease:second,contactToken:next);
      final newDown=calls.last.arguments as Map;
      expect(newDown['contactId'],greaterThan(contact as int));
      final count=calls.length;
      await wm.contentTouch('web','cancel',const Offset(.1,.2),ownerLease:first,contactToken:token);
      expect(calls.length,count);
      await wm.contentTouch('web','up',const Offset(.2,.3),ownerLease:second,contactToken:next);
      expect((calls.last.arguments as Map)['contactId'],newDown['contactId']);
      await wm.open(const WindowSpec(id:'external',title:'External',kind:WindowKind.native));
      expect((await wm.inject('external',TapAction(.2,.3))).ok,isFalse);
      await wm.contentTouch('external','down',const Offset(.2,.3),ownerLease:second,contactToken:Object());
      expect(external.where((c)=>c.method=='input'),isEmpty);
      // A lost/rejected actual DOWN stays uncertain, closes this exact
      // lease and keeps its original wire for the subsequent native drain.
      rejectNextDown=true;
      await wm.contentTouch('web','down',const Offset(.2,.3),ownerLease:second,contactToken:Object());
      final rejected=calls.last.arguments as Map;
      expect(g.fence.closed,isTrue);
      final closing=g.fence.lease;
      expect(closing.epoch,greaterThan(second.epoch));
      expect(await wm.drainSpatial(closing),isFalse);
      final lostCancel=calls.last.arguments as Map;
      expect(lostCancel['action'],'cancel');
      expect(lostCancel['contactId'],rejected['contactId']);
      expect(lostCancel['spatial'],rejected['spatial']);
      expect(wm.resolveNativeCancel(closing),isTrue);
    } finally {
      wm.dispose();
      hub.dispose();
      g.fence.dispose();
      messenger.setMockMethodCallHandler(web,null);
      messenger.setMockMethodCallHandler(shizuku,null);
    }
  });

  testWidgets('legacy cancel pending before freeze is included in tagged drain', (tester) async {
    final g = Gate(), hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0), inputFence: g.fence, spatialWireFor: g.wire);
    final hold = Completer<void>();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('orion/web');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'create') return {'textureId': 9};
      if (call.method == 'touch' && (call.arguments as Map)['action'] == 'cancel') await hold.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await wm.open(const WindowSpec(id: 'web', title: 'web', kind: WindowKind.web, url: 'https://example.com', widthM: .5));
    await tester.pump();
    await wm.contentTouch('web', 'down', const Offset(.2,.3));
    final cancel = wm.contentTouch('web', 'cancel', const Offset(.2,.3));
    final lease = g.fence.beginFreeze()!;
    final drain = wm.drainSpatial(lease);
    bool? result;
    unawaited(drain.then((ok) => result = ok));
    await tester.pump();
    expect(result, isNull);
    hold.complete();
    await tester.pump();
    await cancel;
    expect(await drain, isTrue);
    wm.dispose(); hub.dispose(); g.fence.dispose();
  });

}
