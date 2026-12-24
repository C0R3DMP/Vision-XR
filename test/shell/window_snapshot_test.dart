import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/shell/window_snapshot.dart';

/// A window drawn once into an image for both eyes.
class _Counter extends StatefulWidget {
  const _Counter({super.key});
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int n = 0;
  void bump() => setState(() => n++);
  @override
  Widget build(BuildContext context) => SizedBox(
        width: 200,
        height: 100,
        // Its own repaint boundary, as glass surfaces and list items have.
        child: RepaintBoundary(child: ColoredBox(color: Color(0xFF000000 + n * 40), child: Text('count $n', textDirection: TextDirection.ltr))),
      );
}

Widget _eyes(GlobalKey<_CounterState> key, {double ratio = 2, bool enabled = true}) => Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          WindowSnapshot(id: 'w', producer: true, pixelRatio: ratio, enabled: enabled, child: _Counter(key: key)),
          WindowSnapshot(id: 'w', producer: false, pixelRatio: ratio, enabled: enabled, child: const _Counter()),
        ],
      ),
    );

void main() {
  testWidgets('rendered once, reused while nothing changes, again when the content or the ratio changes', (tester) async {
    final key = GlobalKey<_CounterState>();
    final start = WindowSnapshot.snapshots;
    await tester.pumpWidget(_eyes(key));
    await tester.pump();
    await tester.pump();
    final first = WindowSnapshot.snapshots - start;
    expect(first, 1, reason: 'one image for both eyes');
    // Frames with nothing changed: no new image (no loop on its own repaint).
    for (var i = 0; i < 10; i++) {
      await tester.pumpWidget(_eyes(key));
      await tester.pump();
    }
    expect(WindowSnapshot.snapshots - start, 1);
    // The content changes inside a nested repaint boundary: a new image.
    key.currentState!.bump();
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(WindowSnapshot.snapshots - start, 2);
    // A new pixel ratio (walking toward the window): a new image.
    await tester.pumpWidget(_eyes(key, ratio: 3));
    await tester.pump();
    await tester.pump();
    expect(WindowSnapshot.snapshots - start, 3);
    // Hit testing still reaches the widgets.
    expect(find.text('count 1'), findsOneWidget);
  });

  testWidgets('off: drawn as before, no image', (tester) async {
    final key = GlobalKey<_CounterState>();
    final start = WindowSnapshot.snapshots;
    await tester.pumpWidget(_eyes(key, enabled: false));
    await tester.pump();
    expect(WindowSnapshot.snapshots - start, 0);
  });

  test('the pixel ratio follows the size on screen in quarter octaves', () {
    expect(WindowSnapshot.ratioFor(2.625, 1.0), closeTo(2.83, 0.01));
    expect(WindowSnapshot.ratioFor(2.625, 1.0) * 2.625 / 2.625, greaterThan(2.6));
    expect(WindowSnapshot.ratioFor(2.625, 0.5), closeTo(1.41, 0.01));
    expect(WindowSnapshot.ratioFor(2.625, 0.52), WindowSnapshot.ratioFor(2.625, 0.5));
    expect(WindowSnapshot.ratioFor(2.625, 10), lessThanOrEqualTo(4.0));
    expect(WindowSnapshot.ratioFor(2.625, 1, sideLogical: 3000), lessThanOrEqualTo(4096 / 3000 + 1e-9));
  });
}
