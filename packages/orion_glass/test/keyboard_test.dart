import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';

Widget host(GlassKeyboardController c, {int copies = 1}) => GlassApp(
      child: GlassKeyboardScope(
        controller: c,
        child: Column(
          children: <Widget>[
            for (var i = 0; i < copies; i++)
              SizedBox(width: 760, height: GlassKeyboard.heightFor(5, 56), child: GlassKeyboard(controller: c, width: 760, sound: false)),
          ],
        ),
      ),
    );

Offset keyCenter(WidgetTester tester, KeyboardPage page, bool Function(KeyDef k) match, {int copy = 0}) {
  final slots = GlassKeyboard.layoutSlots(page, 760, 56);
  final slot = slots.firstWhere((s) => match(s.def));
  final origin = tester.getTopLeft(find.byType(GlassKeyboard).at(copy));
  return origin + slot.rect.center;
}

void main() {
  late GlassKeyboardController c;
  late List<GlassKeyEvent> events;

  setUp(() {
    c = GlassKeyboardController();
    events = <GlassKeyEvent>[];
  });

  Future<void> show(WidgetTester tester, {bool secure = false, int copies = 1}) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    c.show(CallbackKeyTarget(id: 'f', secure: secure, onKeyEvent: events.add));
    await tester.pumpWidget(host(c, copies: copies));
    // Springs need real frames; one long pump does not tick them.
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('letters, shift once, caps lock, backspace', (tester) async {
    await show(tester);
    final en = englishLayout.letters;
    await tester.tapAt(keyCenter(tester, en, (k) => k.base == 'a'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.last.text, 'a');

    await tester.tapAt(keyCenter(tester, en, (k) => k.role == KeyRole.shift));
    await tester.pump(const Duration(milliseconds: 100));
    expect(c.visual.shift, KeyboardShift.once);
    await tester.tapAt(keyCenter(tester, en, (k) => k.base == 'a'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.last.text, 'A');
    expect(c.visual.shift, KeyboardShift.off, reason: 'shift once releases after one letter');

    // Double tap locks.
    await tester.tapAt(keyCenter(tester, en, (k) => k.role == KeyRole.shift));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tapAt(keyCenter(tester, en, (k) => k.role == KeyRole.shift));
    await tester.pump(const Duration(milliseconds: 100));
    expect(c.visual.shift, KeyboardShift.locked);
    await tester.tapAt(keyCenter(tester, en, (k) => k.base == 'b'));
    await tester.tapAt(keyCenter(tester, en, (k) => k.base == 'c'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.map((e) => e.text).whereType<String>().join(), 'aABC');
    expect(c.visual.shift, KeyboardShift.locked);

    await tester.tapAt(keyCenter(tester, en, (k) => k.role == KeyRole.backspace));
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.last.control, GlassControlKey.backspace);

    // Backspace repeats while held.
    final before = events.where((e) => e.control == GlassControlKey.backspace).length;
    final g = await tester.startGesture(keyCenter(tester, en, (k) => k.role == KeyRole.backspace));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await g.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.where((e) => e.control == GlassControlKey.backspace).length, greaterThan(before + 3));
  });

  testWidgets('symbols page and language switch to Arabic', (tester) async {
    await show(tester);
    final en = englishLayout.letters;
    await tester.tapAt(keyCenter(tester, en, (k) => k.role == KeyRole.symbols));
    await tester.pump(const Duration(milliseconds: 100));
    expect(c.visual.symbols, isTrue);
    await tester.tapAt(keyCenter(tester, englishLayout.symbols, (k) => k.base == '@'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.last.text, '@');
    await tester.tapAt(keyCenter(tester, englishLayout.symbols, (k) => k.role == KeyRole.letters));
    await tester.pump(const Duration(milliseconds: 100));
    expect(c.visual.symbols, isFalse);

    await tester.tapAt(keyCenter(tester, en, (k) => k.role == KeyRole.language));
    await tester.pump(const Duration(milliseconds: 100));
    expect(c.language, 'ar');
    final ar = arabicLayout.letters;
    // Standard positions: dad at Q, sheen at A, hamza-on-ya at Z.
    final slots = GlassKeyboard.layoutSlots(ar, 760, 56);
    expect(slots.firstWhere((s) => s.row == 1).def.base, 'ض');
    expect(slots.firstWhere((s) => s.row == 2).def.base, 'ش');
    expect(slots.where((s) => s.row == 3).elementAt(1).def.base, 'ئ');
    await tester.tapAt(keyCenter(tester, ar, (k) => k.base == 'ض'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.last.text, 'ض');
    // Shifted digits are Arabic-Indic.
    await tester.tapAt(keyCenter(tester, ar, (k) => k.role == KeyRole.shift));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(keyCenter(tester, ar, (k) => k.base == '3'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.last.text, '٣');
    // No key is narrower than the theme's minimum target.
    for (final s in slots) {
      expect(s.rect.width, greaterThanOrEqualTo(GlassThemeData.dark().minTargetPx), reason: s.def.base);
    }
  });

  testWidgets('secure target: no preview, no event stream, keys still delivered', (tester) async {
    await show(tester, secure: true);
    final streamed = <GlassKeyEvent>[];
    c.events.listen(streamed.add);
    final en = englishLayout.letters;
    final g = await tester.startGesture(keyCenter(tester, en, (k) => k.base == 'p'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(c.visual.pressed, isNotNull);
    expect(c.visual.previewKey, isNull);
    await g.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.last.text, 'p');
    expect(streamed, isEmpty);
  });

  testWidgets('two eye copies share the visual state', (tester) async {
    await show(tester, copies: 2);
    final en = englishLayout.letters;
    await tester.tapAt(keyCenter(tester, en, (k) => k.role == KeyRole.shift, copy: 0));
    await tester.pump(const Duration(milliseconds: 100));
    expect(c.visual.shift, KeyboardShift.once);
    final g = await tester.startGesture(keyCenter(tester, en, (k) => k.base == 'q', copy: 0));
    await tester.pump(const Duration(milliseconds: 50));
    // Both copies paint from the same controller: q pressed, preview Q.
    expect(c.visual.pressed, isNotNull);
    expect(c.visual.previewText, 'Q');
    expect(find.byType(GlassKeyboard), findsNWidgets(2));
    await g.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(events.single.text, 'Q');
  });

  test('theme instances are shared and compare by value', () {
    expect(identical(GlassThemeData.dark(), GlassThemeData.dark()), isTrue);
    expect(identical(GlassThemeData.adaptive(0), GlassThemeData.dark()), isTrue);
    expect(GlassThemeData.adaptive(0.3), equals(GlassThemeData.adaptive(0.31)));
    expect(GlassThemeData.adaptive(0.3), isNot(equals(GlassThemeData.adaptive(0.5))));
  });
}
