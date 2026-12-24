import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/shell/comfort.dart';

/// The page fades up from black once per texture: built again (a window
/// opening before it, the right eye's copy without a global key, the window
/// behind the eye and back) it does not go black again (2026-11-19).
void main() {
  double cover(WidgetTester t) {
    final boxes = t.widgetList<ColoredBox>(find.byType(ColoredBox)).toList();
    return boxes.isEmpty ? 0 : boxes.last.color.a;
  }

  testWidgets('fades once, then a rebuilt page shows at once', (t) async {
    Widget page(Key k) => Directionality(
          textDirection: TextDirection.ltr,
          child: SoftPage(key: k, shown: true, fadeKey: 42, child: const SizedBox(width: 10, height: 10)),
        );
    await t.pumpWidget(page(const ValueKey('a')));
    expect(cover(t), greaterThan(0.9), reason: 'first build starts dark');
    await t.pumpAndSettle();
    expect(SoftPage.hasFaded(42), isTrue);
    // A new element for the same texture (another key: the state is new).
    await t.pumpWidget(page(const ValueKey('b')));
    expect(cover(t), lessThan(0.01), reason: 'no second fade from black');
  });
}
