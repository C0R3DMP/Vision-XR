import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  WindowSpec spec(String id) => WindowSpec(id: id, title: id, kind: WindowKind.widget, content: (_) => const SizedBox());

  test('windows open in World mode and switch per window', () async {
    final wm = WindowManagerImpl(input: InputHub(), currentGaze: () => (0.0, 0.0));
    await wm.open(spec('a'));
    await wm.open(spec('b'));
    expect(wm.anchorModeOf('a'), AnchorMode.world);
    expect(wm.anchorModes.value, {'a': AnchorMode.world, 'b': AnchorMode.world});

    final events = <WindowEvent>[];
    wm.events.listen(events.add);
    var heard = 0;
    wm.anchorModes.addListener(() => heard++);
    wm.setAnchorMode('a', AnchorMode.screen);
    await Future<void>.delayed(Duration.zero);
    expect(wm.anchorModeOf('a'), AnchorMode.screen);
    expect(wm.anchorModeOf('b'), AnchorMode.world);
    expect(heard, 1);
    final e = events.whereType<WindowAnchorModeChanged>().single;
    expect((e.id, e.mode, e.from), ('a', AnchorMode.screen, AnchorMode.world));
  });

  test('the mode is remembered after close and saved', () async {
    final wm = WindowManagerImpl(input: InputHub(), currentGaze: () => (0.0, 0.0));
    Map<String, AnchorMode>? saved;
    wm.onModesChanged = (m) => saved = m;
    await wm.open(spec('a'));
    wm.setAnchorMode('a', AnchorMode.screen);
    expect(saved, {'a': AnchorMode.screen});
    await wm.close('a');
    expect(wm.anchorModes.value, isEmpty);
    await wm.open(spec('a'));
    expect(wm.anchorModeOf('a'), AnchorMode.screen);
  });

  test('mode names parse', () {
    expect(AnchorMode.parse('room'), AnchorMode.world);
    expect(AnchorMode.parse('Follow'), AnchorMode.follow);
    expect(AnchorMode.parse('pin'), AnchorMode.screen);
    expect(AnchorMode.parse('x'), isNull);
  });
}
