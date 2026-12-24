import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';

void main() {
  testWidgets('two copies with one hoverKey show the same hover and press', (tester) async {
    final registry = HoverRegistry();
    final states = <int, HoverState>{};
    var taps = 0;
    final presses = <bool>[];
    final hovers = <bool>[];
    Widget copy(int i) => HoverTarget(
          hoverKey: 'btn',
          registry: registry,
          onTap: () => taps++,
          onPressChanged: presses.add,
          onHoverChanged: hovers.add,
          builder: (context, s, _) {
            states[i] = s;
            return const SizedBox(width: 100, height: 40);
          },
        );
    await tester.pumpWidget(GlassApp(child: Column(children: <Widget>[copy(0), copy(1)])));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(HoverTarget).first));
    await tester.pump();
    expect(states[0]!.hovered, isTrue);
    expect(states[1]!.hovered, isTrue, reason: 'the right eye mirrors the left');

    await mouse.down(tester.getCenter(find.byType(HoverTarget).first));
    await tester.pump();
    expect(states[1]!.pressed, isTrue);
    await mouse.up();
    await tester.pump();
    expect(taps, 1, reason: 'only the copy that received the event fires');
    expect(states[1]!.pressed, isFalse);
    expect(presses, <bool>[true, false], reason: 'the release is reported with a shared key');
    await mouse.moveTo(const Offset(400, 400));
    await tester.pump();
    expect(hovers, <bool>[true, false]);
    expect(states[0]!.hovered, isFalse);
    expect(states[1]!.hovered, isFalse);
  });

  testWidgets('two tab bar copies expand together when one is hovered', (tester) async {
    HoverRegistry.shared.clear();
    const tabs = <GlassTab>[GlassTab(icon: GlassIcons.apps, label: 'Apps'), GlassTab(icon: GlassIcons.people, label: 'People')];
    await tester.pumpWidget(
      const GlassApp(
        child: Row(
          children: <Widget>[
            GlassTabBar(tabs: tabs, hoverKeyPrefix: 'home/tabs'),
            SizedBox(width: 300),
            IgnorePointer(child: GlassTabBar(tabs: tabs, hoverKeyPrefix: 'home/tabs')),
          ],
        ),
      ),
    );
    expect(tester.getSize(find.byType(GlassTabBar).last).width, GlassTabBar.collapsedWidth);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(GlassTabBar).first));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getSize(find.byType(GlassTabBar).first).width, GlassTabBar.expandedWidth);
    expect(tester.getSize(find.byType(GlassTabBar).last).width, GlassTabBar.expandedWidth, reason: 'the right eye mirrors the left');
    await mouse.moveTo(const Offset(5, 500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getSize(find.byType(GlassTabBar).last).width, GlassTabBar.collapsedWidth);
    HoverRegistry.shared.clear();
  });

  testWidgets('a pinch already held does not press a target it slides onto', (tester) async {
    final gaze = GazeController();
    var taps = 0;
    await tester.pumpWidget(
      GlassApp(
        child: GazeScope(
          controller: gaze,
          child: Center(child: HoverTarget(onTap: () => taps++, child: const SizedBox(width: 100, height: 40))),
        ),
      ),
    );
    final c = tester.getCenter(find.byType(HoverTarget));
    gaze.update(position: const Offset(1, 1), pinched: true);
    await tester.pump();
    gaze.update(position: c);
    await tester.pump();
    gaze.update(pinched: false);
    await tester.pump();
    expect(taps, 0);

    // A pinch that starts on the target taps it.
    gaze.update(position: c, pinched: true);
    await tester.pump();
    gaze.update(pinched: false);
    await tester.pump();
    expect(taps, 1);
  });
}
