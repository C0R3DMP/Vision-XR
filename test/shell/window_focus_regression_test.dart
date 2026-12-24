import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const first = WindowSpec(id: 'first', title: 'First', kind: WindowKind.widget);
  const other = WindowSpec(id: 'other', title: 'Other', kind: WindowKind.widget);
  const panel = WindowSpec(id: 'panel', title: 'Panel', kind: WindowKind.widget, takesFocus: false);
  late WindowManagerImpl wm;

  setUp(() => wm = WindowManagerImpl(input: InputHub(), currentGaze: () => (0, 0)));
  tearDown(() => wm.dispose());

  test('reopening the assistant raises it without taking focus from its target', () async {
    await wm.open(panel);
    await wm.open(first);
    await wm.open(panel);
    expect(wm.windows.last.id, panel.id);
    expect(wm.focusedWindow?.id, first.id);
    expect(wm.windows.where((w) => w.focused), hasLength(1));
  });

  test('closing the target restores focus behind the assistant or leaves it empty', () async {
    await wm.open(first);
    await wm.open(other);
    await wm.open(panel);
    await wm.close(other.id);
    expect(wm.focusedWindow?.id, first.id);
    expect(wm.windows.last.id, panel.id);
    await wm.close(first.id);
    expect(wm.focusedWindow, isNull);
  });

  test('a delayed close preserves the target opened in the meantime', () async {
    const channel = MethodChannel('orion/web');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final destroyed = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async =>
        call.method == 'create' ? {'textureId': 17} : destroyed.future);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await wm.open(const WindowSpec(id: 'page', title: 'Page', kind: WindowKind.web));
    await wm.open(first);
    await wm.close(first.id);
    expect(wm.lastFocusedWebId, 'page');
    final closing = wm.close('page');
    await wm.open(other);
    await wm.open(panel);
    destroyed.complete(null);
    await closing;
    expect(wm.windows.where((w) => w.focused).map((w) => w.id), [other.id]);
  });
}
