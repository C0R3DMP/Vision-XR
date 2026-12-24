import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/shell/touch_remap.dart';

void main() {
  for (final cancel in [false, true]) {
    testWidgets('mapped right-eye pointer crossing seam finishes once (cancel=$cancel)', (tester) async {
      final events = <PointerEvent>[];
      await tester.pumpWidget(MaterialApp(home: TouchRemap(
        eyeWidth: 400, child: Row(children: [
          Expanded(child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: events.add, onPointerMove: events.add,
            onPointerUp: events.add, onPointerCancel: events.add,
            child: const SizedBox.expand(),
          )),
          const Expanded(child: SizedBox.expand()),
        ]),
      )));
      final g = await tester.startGesture(const Offset(450, 200));
      await g.moveTo(const Offset(390, 200));
      if (cancel) {
        await g.cancel();
      } else {
        await g.up();
      }
      expect(events.whereType<PointerDownEvent>(), hasLength(1));
      expect(events.whereType<PointerMoveEvent>(), hasLength(1));
      expect(events.first.position, const Offset(50, 200));
      expect(events[1].position, const Offset(-10, 200));
      expect(events.map((e) => e.pointer).toSet(), hasLength(1));
      expect(events.whereType<PointerCancelEvent>(), hasLength(cancel ? 1 : 0));
      expect(events.whereType<PointerUpEvent>(), hasLength(cancel ? 0 : 1));
    });
  }

  testWidgets('disposing TouchRemap cancels the synthetic pointer, not an up', (tester) async {
    final events = <PointerEvent>[];
    final binding = GestureBinding.instance;
    binding.pointerRouter.addGlobalRoute(events.add);
    addTearDown(() => binding.pointerRouter.removeGlobalRoute(events.add));
    await tester.pumpWidget(MaterialApp(home: TouchRemap(
      eyeWidth: 400,
      child: const SizedBox.expand(),
    )));
    final g = await tester.startGesture(const Offset(450, 200));
    final synthetic = events.whereType<PointerDownEvent>().singleWhere((e) => e.device >= 9000);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(events.whereType<PointerCancelEvent>().where((e) => e.pointer == synthetic.pointer), hasLength(1));
    expect(events.whereType<PointerUpEvent>().where((e) => e.pointer == synthetic.pointer), isEmpty);
    await g.cancel();
  });
}
