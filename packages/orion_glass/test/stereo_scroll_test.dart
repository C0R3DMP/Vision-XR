import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';

void main() {
  testWidgets('the follower eye scrolls with the leader', (tester) async {
    Widget eye(bool leader) => SizedBox(
          width: 200,
          height: 300,
          child: StereoScrollScope(
            id: 'w1',
            leader: leader,
            child: StereoScroll(
              slot: 'list',
              builder: (context, c) => ListView(
                controller: c,
                children: [for (var i = 0; i < 40; i++) SizedBox(height: 50, child: Text('row $i', key: ValueKey('$leader/$i')))],
              ),
            ),
          ),
        );
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Row(children: [eye(true), eye(false)]),
    ));
    // A drag reaches only the left (leading) copy, as the hands' pointer does.
    await tester.drag(find.byKey(const ValueKey('true/2')), const Offset(0, -400));
    await tester.pumpAndSettle();
    final left = tester.getTopLeft(find.byKey(const ValueKey('true/10'))).dy;
    final right = tester.getTopLeft(find.byKey(const ValueKey('false/10'))).dy;
    expect(left, lessThan(400)); // row 10 started at 500
    expect(right, closeTo(left, 0.01));
  });

  testWidgets('a list opened again starts at the top in both eyes', (tester) async {
    StereoScroll.offsets['w2/list'] = ValueNotifier<double>(400);
    Widget eye(bool leader) => SizedBox(
          width: 200,
          height: 300,
          child: StereoScrollScope(
            id: 'w2',
            leader: leader,
            child: StereoScroll(
              slot: 'list',
              builder: (context, c) => ListView(
                controller: c,
                children: [for (var i = 0; i < 40; i++) SizedBox(height: 50, child: Text('row $i', key: ValueKey('$leader/$i')))],
              ),
            ),
          ),
        );
    await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: Row(children: [eye(true), eye(false)])));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(const ValueKey('false/0'))).dy, tester.getTopLeft(find.byKey(const ValueKey('true/0'))).dy);
    await tester.pumpWidget(const SizedBox());
    expect(StereoScroll.offsets.containsKey('w2/list'), isFalse);
  });
}
