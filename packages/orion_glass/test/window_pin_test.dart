import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';

/// The pin beside the close dot: its look in each anchor mode
/// (goldens/window_pin_modes.png: World, Follow and Screen at rest, each
/// hovered, and the line that shows after a change), and one tap moving to
/// the next mode.
///
/// Run `flutter test --update-goldens test/window_pin_test.dart`.
Future<void> _loadFonts() async {
  final loader = FontLoader('packages/orion_glass/Inter');
  loader.addFont(Future<ByteData>.value(ByteData.view(File('fonts/Inter-Variable.ttf').readAsBytesSync().buffer)));
  await loader.load();
}

/// A host that owns the mode, as the shell's window manager does.
class _Host extends StatefulWidget {
  const _Host({super.key, required this.id, this.initial = GlassAnchorMode.world, this.onChanged});
  final String id;
  final GlassAnchorMode initial;
  final ValueChanged<GlassAnchorMode>? onChanged;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late GlassAnchorMode mode = widget.initial;

  @override
  Widget build(BuildContext context) => GlassWindow(
        size: const Size(380, 120),
        hoverKeyPrefix: widget.id,
        onClose: () {},
        anchorMode: mode,
        onAnchorModeTap: () {
          setState(() => mode = mode.next);
          widget.onChanged?.call(mode);
        },
        child: Center(child: Text(widget.id, style: GlassTheme.of(context).typography.title3)),
      );
}

Widget _page(List<Widget> windows) => GlassApp(
      child: Stack(
        children: [
          const Positioned.fill(child: DemoRoom()),
          Padding(
            padding: const EdgeInsets.all(40),
            child: Wrap(spacing: 60, runSpacing: 70, children: windows),
          ),
        ],
      ),
    );

void main() {
  setUpAll(_loadFonts);
  tearDown(HoverRegistry.shared.clear);

  test('one tap moves World, Follow, Screen, World', () {
    expect(GlassAnchorMode.world.next, GlassAnchorMode.follow);
    expect(GlassAnchorMode.follow.next, GlassAnchorMode.screen);
    expect(GlassAnchorMode.screen.next, GlassAnchorMode.world);
    expect([for (final m in GlassAnchorMode.values) m.label], ['Stays here', 'Follows you', 'Fixed to view']);
  });

  testWidgets('the pin is beside the close dot and its target never overlaps the close target', (tester) async {
    tester.view.physicalSize = const Size(600, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_page([const _Host(id: 'a')]));
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final pin = tester.getRect(find.byKey(const ValueKey('window-pin')));
    expect(pin.width, 44);
    final pill = (380 - GlassWindow.pillWidth) / 2 + 40;
    final closeCentre = pill - GlassWindow.closeGap - GlassWindow.closeDot / 2;
    expect(pin.center.dx, closeTo(closeCentre - 44, 0.01));
    expect(pin.right, lessThanOrEqualTo(closeCentre - 22 + 0.01), reason: 'the 44 pt targets touch, never overlap');
  });

  testWidgets('a tap cycles the modes and shows the line for about 1.5 s', (tester) async {
    tester.view.physicalSize = const Size(600, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final seen = <GlassAnchorMode>[];
    await tester.pumpWidget(_page([_Host(id: 'b', onChanged: seen.add)]));
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('Follows you'), findsNothing);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('window-pin')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(seen, [GlassAnchorMode.follow, GlassAnchorMode.screen, GlassAnchorMode.world]);
    expect(find.text('Stays here'), findsOneWidget, reason: 'the last change shows its line');
    await tester.pump(const Duration(milliseconds: 1300));
    expect(find.text('Stays here'), findsNothing, reason: 'the line fades out');
  });

  testWidgets('the bar in each mode', (tester) async {
    tester.view.physicalSize = const Size(1440, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final keys = [GlobalKey(), GlobalKey(), GlobalKey()];
    await tester.pumpWidget(_page([
      _Host(id: 'World', key: keys[0]),
      _Host(id: 'Follow', key: keys[1], initial: GlassAnchorMode.follow),
      _Host(id: 'Screen', key: keys[2], initial: GlassAnchorMode.screen),
      const _Host(id: 'World hovered'),
      const _Host(id: 'Follow hovered', initial: GlassAnchorMode.follow),
      const _Host(id: 'Screen hovered', initial: GlassAnchorMode.screen),
    ]));
    for (final id in ['World hovered', 'Follow hovered', 'Screen hovered']) {
      HoverRegistry.shared.set('$id/pin', const HoverState(hovered: true, pressed: false, focused: false));
    }
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    // A change on the second row's first window: its line shows mid way.
    await tester.tap(find.descendant(of: find.byKey(keys[0]), matching: find.byKey(const ValueKey('window-pin'))));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await expectLater(find.byType(Stack).first, matchesGoldenFile('goldens/window_pin_modes.png'));
  });
}
