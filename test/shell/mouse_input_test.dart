import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/mouse_input.dart';
import 'package:orion_vision/shell/scene.dart';

void main() {
  testWidgets('native lens black pixels never press or scroll invisible targets', (tester) async {
    final hub = InputHub();
    final scene = SceneGeometry(
      eyeSize: const Size(400, 300),
      viewer: ViewerProfile.g10.copyWith(visibleWidthM: .08),
      screen: ScreenGeometry.s22Ultra, stereo: true,
      cameraAspect: 16 / 9, cameraHfovDeg: 75, fillPassthrough: false,
    );
    final router = MouseInputRouter(hub: hub, registry: RegionRegistry(),
      scene: () => scene, nativeLayout: () => true);
    final warp = scene.warp(true)!;
    final eye = Offset.zero & scene.eyeSize;
    final band = scene.band(true);
    final visible = band.center;
    expect(eye.contains(warp.sourceFor(visible)), isTrue);
    final black = [
      for (var y = 1.0; y < 300; y += 5)
        for (var x = 1.0; x < 400; x += 5)
          if (!band.contains(Offset(x, y))) Offset(x, y),
    ].first;
    final missingSource = [
      for (var y = 1.0; y < 300; y += 5)
        for (var x = 1.0; x < 400; x += 5)
          if (band.contains(Offset(x, y)) && !eye.contains(warp.sourceFor(Offset(x, y)))) Offset(x, y),
    ].first;
    Offset physical(Offset p) => Offset(p.dx * 2, p.dy);
    const kind = PointerDeviceKind.mouse;
    const device = 7;
    final events = <PointerEvent>[];
    void route(PointerEvent e) => expect(router.route(e, events.add), isTrue);
    void down(Offset p, int id) => route(PointerDownEvent(kind: kind,
      device: device, pointer: id, buttons: kPrimaryMouseButton, position: physical(p)));
    void up(Offset p, int id) => route(PointerUpEvent(kind: kind,
      device: device, pointer: id, position: physical(p)));
    try {
      down(black, 1);
      up(black, 1);
      down(missingSource, 4);
      up(missingSource, 4);
      route(PointerScrollEvent(kind: kind, device: device,
          position: physical(black), scrollDelta: const Offset(0, 30)));
      expect(events.whereType<PointerDownEvent>(), isEmpty);
      expect(events.whereType<PointerUpEvent>(), isEmpty);
      expect(events.whereType<PointerScrollEvent>(), isEmpty);
      expect(router.cursor.value, isNull);
      expect(hub.mouseActive.value, isTrue, reason: 'moving over black keeps mouse ownership');

      down(visible, 2);
      up(visible, 2);
      expect(events.whereType<PointerDownEvent>(), hasLength(1));
      expect(events.whereType<PointerUpEvent>(), hasLength(1));
      expect(router.cursor.value, isNotNull);

      down(visible, 3);
      route(PointerMoveEvent(kind: kind, device: device, pointer: 3,
        position: physical(black), buttons: kPrimaryMouseButton));
      up(black, 3);
      expect(events.whereType<PointerCancelEvent>(), hasLength(1));
      expect(events.whereType<PointerUpEvent>(), hasLength(1),
        reason: 'an invisible release may not finish the prior tap');
      expect(router.cursor.value, isNull);
    } finally {
      router.dispose();
      hub.dispose();
    }
  });

  for (final native in [false, true]) {
    testWidgets('physical mouse routes only one tap, drag and scroll ($native native)', (tester) async {
      final hub = InputHub();
      final registry = RegionRegistry();
      final scene = SceneGeometry(
        eyeSize: const Size(400, 300), viewer: ViewerProfile.g10,
        screen: ScreenGeometry.s22Ultra, stereo: true,
        cameraAspect: 16 / 9, cameraHfovDeg: 75, fillPassthrough: false,
        lensCorrection: false,
      );
      final router = MouseInputRouter(hub: hub, registry: registry,
        scene: () => scene, nativeLayout: () => native);
      final origin = native ? 300.0 : 0.0;
      registry.headLocked['toolbar'] = () => Rect.fromLTWH(75, origin + 50, 50, 50);
      int clicks = 0, behindClicks = 0, rightClicks = 0;
      final moves = <Offset>[];
      final listController = ScrollController();
      await tester.pumpWidget(MaterialApp(home: Stack(children: [
        Positioned(left: 75, top: 50, width: 50, height: 50,
          child: GestureDetector(onTap: () => behindClicks++, child: const ColoredBox(color: Colors.blue))),
        Positioned(left: 475, top: 50, width: 50, height: 50,
          child: GestureDetector(onTap: () => rightClicks++, child: const ColoredBox(color: Colors.blue))),
        Positioned(left: 75, top: origin + 50, width: 50, height: 50,
          child: ElevatedButton(onPressed: () => clicks++, child: const Text('A'))),
        Positioned(left: 160, top: 110, width: 75, height: 50,
          child: Listener(onPointerMove: (e) => moves.add(e.position),
            child: const ColoredBox(color: Colors.green))),
        Positioned(left: 20, top: 180, width: 100, height: 100,
          child: ListView(controller: listController, children: List.generate(20,
              (i) => SizedBox(height: 30, child: Text('$i'))))),
      ])));
      void route(PointerEvent e) {
        expect(router.route(e, GestureBinding.instance.handlePointerEvent), isTrue);
      }
      const kind = PointerDeviceKind.mouse;
      const device = 7;
      void tap(Offset pos, int pointer, {int buttons = kPrimaryMouseButton}) {
        route(PointerDownEvent(kind: kind, device: device, pointer: pointer,
          buttons: buttons, position: pos));
        route(PointerUpEvent(kind: kind, device: device, pointer: pointer, position: pos));
      }
      tap(const Offset(200, 75), 1); // compressed whole screen -> x100
      await tester.pump();
      expect(clicks, 1);
      expect(behindClicks, 0);
      expect(rightClicks, 0);
      expect(hub.mouseActive.value, isTrue);
      tap(const Offset(200, 75), 2, buttons: kSecondaryMouseButton);
      await tester.pump();
      expect(clicks, 1, reason: 'secondary button is not a phantom primary tap');

      route(const PointerDownEvent(kind: kind, device: device, pointer: 3,
        buttons: kPrimaryMouseButton, position: Offset(360, 135)));
      route(const PointerMoveEvent(kind: kind, device: device, pointer: 3,
        buttons: kPrimaryMouseButton, position: Offset(430, 135)));
      route(const PointerUpEvent(kind: kind, device: device, pointer: 3,
        position: Offset(450, 135)));
      expect(moves.single, const Offset(215, 135), reason: 'drag across physical eye boundary is continuous');
      route(const PointerScrollEvent(kind: kind, device: device, position: Offset(100, 205),
        scrollDelta: Offset(0, 75)));
      await tester.pumpAndSettle();
      expect(listController.offset, greaterThan(0), reason: 'real Flutter list consumes wheel');

      route(const PointerDownEvent(kind: kind, device: device, pointer: 4,
        buttons: kPrimaryMouseButton, position: Offset(200, 75)));
      router.cancel();
      route(const PointerUpEvent(kind: kind, device: device, pointer: 4,
        position: Offset(200, 75)));
      await tester.pump();
      expect(clicks, 1, reason: 'lost/focus-cancelled contact must not click');
      expect(hub.mouseActive.value, isFalse);
      expect(router.cursor.value, isNull);
      expect(router.route(const PointerHoverEvent(kind: kind, device: 9002,
        position: Offset(10, 10)), GestureBinding.instance.handlePointerEvent), isFalse);
      router.dispose();
      await tester.pumpWidget(const SizedBox());
      listController.dispose();
      hub.dispose();
    });
  }
}
