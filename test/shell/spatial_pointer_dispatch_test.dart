import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/geometry_transaction.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/mouse_input.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/shell/touch_remap.dart';
import 'package:orion_vision/core/spatial_input_fence.dart';
import 'package:orion_vision/shell/spatial_pointer_dispatch.dart';

class Gate {
  final tx = GeometryTransaction();
  GeometryTag? scene;
  int now = 10000000000;
  late final fence = SpatialInputFence(transaction: tx, nowNs: () => now, sceneTag: () => scene);
  late final dispatch = SpatialPointerDispatch(fence);
  Gate() { tx.attachOwner(1, 1, 1); }

  void reopen(SpatialInputLease lease) {
    final tag = tx.rollback(now)!;
    expect(tx.acknowledgePrepared(tag, now), isTrue);
    expect(tx.presented((
      tag: tag, latchOrdinal: tag.generation, captureNs: now, uiPoseNs: now,
      swapSucceeded: true, poseValid: true, cameraVisible: true, worldUiVisible: true,
    ), now), isTrue);
    scene = tag;
    fence.acknowledgeFlutterDrain(lease);
    fence.acknowledgeWebDrain(lease);
    fence.acknowledgeExternalDrain(lease);
    fence.acknowledgeWebThaw(lease, tag);
    fence.acknowledgeExternalThaw(lease, tag);
    expect(fence.openExact(lease, tag), isTrue);
  }
}

void main() {
  testWidgets('real GestureDetector held contact cancels, old up dropped, fresh tap works', (tester) async {
    final g = Gate();
    addTearDown(g.fence.dispose);
    int taps = 0, cancels = 0, downs = 0;
    await tester.pumpWidget(MaterialApp(home: Center(child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => downs++, onTap: () => taps++, onTapCancel: () => cancels++,
      child: const SizedBox(width: 200, height: 200),
    ))));
    final send = GestureBinding.instance.handlePointerEvent;
    const pos = Offset(400, 300);
    g.dispatch.route(const PointerDownEvent(pointer: 123, device: 9, position: pos), send);
    expect(g.dispatch.activeContacts, 1);
    await tester.pump(const Duration(milliseconds: 150));
    // Verify the initial test target was actually hit before cancelling it.
    expect(downs, 1);
    final lease = g.fence.beginFreeze()!;
    g.dispatch.cancelAll();
    expect(g.dispatch.activeContacts, 0);
    expect(cancels, 1);
    g.dispatch.route(const PointerUpEvent(pointer: 123, device: 9, position: pos), send);
    expect(taps, 0);
    g.reopen(lease);
    g.dispatch.route(const PointerUpEvent(pointer: 123, device: 9, position: pos), send);
    expect(taps, 0);
    g.dispatch.route(const PointerDownEvent(pointer: 124, device: 9, position: pos), send);
    g.dispatch.route(const PointerUpEvent(pointer: 124, device: 9, position: pos), send);
    expect(taps, 1);
    g.fence.dispose();
  });

  test('reentrant right-eye cancellation only cancels each forwarded pointer once', () {
    final g = Gate();
    addTearDown(g.fence.dispose);
    final observed = <PointerEvent>[];
    void send(PointerEvent e) {
      observed.add(e);
      if (e is PointerDownEvent && e.pointer == 1) {
        g.dispatch.route(const PointerDownEvent(pointer: 1001, device: 9101), send);
      } else if (e is PointerCancelEvent && e.pointer == 1) {
        g.dispatch.route(const PointerCancelEvent(pointer: 1001, device: 9101), send);
      }
    }
    g.dispatch.route(const PointerDownEvent(pointer: 1, device: 1), send);
    expect(g.dispatch.activeContacts, 2);
    final lease = g.fence.beginFreeze()!;
    g.dispatch.cancelAll();
    g.dispatch.cancelAll();
    expect(observed.whereType<PointerCancelEvent>().map((e) => e.pointer), [1, 1001]);
    g.reopen(lease);
    g.dispatch.route(const PointerUpEvent(pointer: 1, device: 1), send);
    g.dispatch.route(const PointerUpEvent(pointer: 1001, device: 9101), send);
    expect(observed.whereType<PointerUpEvent>(), isEmpty);
  });

  testWidgets('real TouchRemap pointer-only cancel keeps synthetic device identity', (tester) async {
    final g = Gate();
    addTearDown(g.fence.dispose);
    final observed = <PointerEvent>[];
    final send = GestureBinding.instance.handlePointerEvent;
    final lease = g.fence.beginFreeze()!;
    g.reopen(lease);
    await tester.pumpWidget(MaterialApp(home: TouchRemap(
      eyeWidth: 400, dispatch: (event) => g.dispatch.route(event, send),
      child: Row(children: [
        Expanded(child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: observed.add, onPointerCancel: observed.add, onPointerUp: observed.add,
          child: const SizedBox.expand(),
        )),
        const Expanded(child: SizedBox.expand()),
      ]),
    )));
    g.dispatch.route(const PointerDownEvent(pointer: 4, device: 7, position: Offset(450, 200)), send);
    expect(observed.whereType<PointerDownEvent>().single.device, 9107);
    expect(g.dispatch.activeContacts, 2);
    g.dispatch.route(const PointerCancelEvent(pointer: 4), send);
    expect(observed.whereType<PointerCancelEvent>().single.device, 9107);
    expect(g.dispatch.activeContacts, 0);
    expect(observed.whereType<PointerUpEvent>(), isEmpty);
    g.fence.dispose();
  });

  test('real mouse pointer-only cancellation releases router owner', () {
    final g = Gate();
    final hub = InputHub();
    final scene = SceneGeometry(
      eyeSize: const Size(400, 300), viewer: ViewerProfile.g10,
      screen: ScreenGeometry.s22Ultra, stereo: true,
      cameraAspect: 16/9, cameraHfovDeg: 75, fillPassthrough: false,
      lensCorrection: false,
    );
    final router = MouseInputRouter(hub: hub, registry: RegionRegistry(),
      scene: () => scene, nativeLayout: () => false);
    addTearDown(() { router.dispose(); hub.dispose(); g.fence.dispose(); });
    g.reopen(g.fence.beginFreeze()!);
    final observed = <PointerEvent>[];
    void route(PointerEvent e) => g.dispatch.route(e, observed.add, mouse: router.route);
    route(const PointerDownEvent(pointer: 44, device: 7, kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton, position: Offset(200, 100)));
    expect(hub.mouseActive.value, isTrue);
    route(const PointerCancelEvent(pointer: 44));
    expect(hub.mouseActive.value, isFalse);
    expect(g.dispatch.activeContacts, 0);
    expect(observed.whereType<PointerCancelEvent>(), hasLength(1));
    route(const PointerDownEvent(pointer: 45, device: 7, kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton, position: Offset(200, 100)));
    route(const PointerUpEvent(pointer: 45, device: 7, kind: PointerDeviceKind.mouse,
      position: Offset(200, 100)));
    expect(observed.whereType<PointerUpEvent>().single.pointer, 45);
  });

  test('drain is deferred and cannot acknowledge a superseded lease', () async {
    final g = Gate();
    addTearDown(g.fence.dispose);
    final seen = <PointerEvent>[];
    g.dispatch.route(const PointerDownEvent(pointer: 2, device: 4), seen.add);
    final first = g.fence.beginFreeze()!;
    final done = g.dispatch.drain(first, cancelMouse: () {});
    expect(seen.whereType<PointerCancelEvent>(), isEmpty);
    final second = g.fence.beginFreeze()!;
    expect(await done, isFalse);
    expect(await g.dispatch.drain(second, cancelMouse: () {}), isTrue);
    expect(seen.whereType<PointerCancelEvent>(), hasLength(1));
  });

  test('reentrant supersession does not let the old drain cancel replacement contacts', () async {
    final g = Gate();
    addTearDown(g.fence.dispose);
    final observed = <PointerEvent>[];
    final first = g.fence.beginFreeze()!;
    g.reopen(first);
    void send(PointerEvent e) {
      observed.add(e);
      if (e is PointerCancelEvent && e.pointer == 1) {
        final later = g.fence.beginFreeze()!;
        // Complete the new drain before reopening in this synthetic case.
        g.dispatch.cancelAll(owner: later);
        g.reopen(later);
        g.dispatch.route(const PointerDownEvent(pointer: 2, device: 7), observed.add);
      }
    }
    g.dispatch.route(const PointerDownEvent(pointer: 1, device: 7), send);
    g.dispatch.route(const PointerDownEvent(pointer: 2, device: 7), observed.add);
    final old = g.fence.beginFreeze()!;
    expect(await g.dispatch.drain(old, cancelMouse: () {}), isFalse);
    expect(g.dispatch.activeContacts, 1);
    expect(observed.whereType<PointerCancelEvent>().where((e) => e.pointer == 2), hasLength(1));
    g.dispatch.route(const PointerUpEvent(pointer: 2, device: 7), observed.add);
    expect(observed.whereType<PointerUpEvent>().single.pointer, 2);
  });

  test('mouse router bypass cannot forward while closed; old continuation rejected before routing', () {
    final g = Gate();
    addTearDown(g.fence.dispose);
    final observed = <PointerEvent>[];
    int routed = 0;
    bool mouse(PointerEvent e, PointerSink send) {
      routed++;
      send(e);
      return true;
    }
    g.dispatch.route(const PointerDownEvent(pointer: 1, device: 2, kind: PointerDeviceKind.mouse), observed.add, mouse: mouse);
    final lease = g.fence.beginFreeze()!;
    g.dispatch.route(const PointerScrollEvent(device: 2), observed.add, mouse: mouse);
    expect(routed, 1);
    g.dispatch.cancelAll();
    g.reopen(lease);
    g.dispatch.route(const PointerUpEvent(pointer: 1, device: 2, kind: PointerDeviceKind.mouse), observed.add, mouse: mouse);
    expect(routed, 1);
    g.dispatch.route(const PointerDownEvent(pointer: 1, device: 2, kind: PointerDeviceKind.mouse, timeStamp: Duration(seconds: 2)), observed.add, mouse: mouse);
    g.dispatch.route(const PointerUpEvent(pointer: 1, device: 2, kind: PointerDeviceKind.mouse, timeStamp: Duration(seconds: 1)), observed.add, mouse: mouse);
    expect(routed, 2);
    g.dispatch.route(const PointerUpEvent(pointer: 1, device: 2, kind: PointerDeviceKind.mouse, timeStamp: Duration(seconds: 3)), observed.add, mouse: mouse);
    expect(routed, 3);
    expect(observed.whereType<PointerUpEvent>(), hasLength(1));
  });
}
