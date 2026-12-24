import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

void main() {
  test('opening the Home View again brings it in front of where the wearer looks, at its distance', () async {
    var gaze = (0.0, 0.0);
    final wm = WindowManagerImpl(input: InputHub(), currentGaze: () => gaze);
    WindowSpec home() => WindowSpec(id: 'home', title: 'Home', kind: WindowKind.widget, texturePx: const Size(1100, 760), widthM: 0.7, content: (_) => const SizedBox());
    await wm.open(home());
    expect(wm.byId('home')!.anchor.yaw, 0);
    gaze = (1.1, -0.2);
    await wm.open(home());
    final a = wm.byId('home')!.anchor;
    expect(a.yaw, closeTo(1.1, 1e-9));
    expect(a.pitch, closeTo(-0.2, 1e-9));
    expect(a.distanceM, closeTo(1.2, 1e-9));
    expect(wm.windows.where((w) => w.id == 'home').length, 1);
    // Other windows opened again stay where they are.
    await wm.open(WindowSpec(id: 'notes', title: 'Notes', kind: WindowKind.widget, texturePx: const Size(600, 600), widthM: 0.4, content: (_) => const SizedBox()));
    gaze = (-0.5, 0);
    await wm.open(WindowSpec(id: 'notes', title: 'Notes', kind: WindowKind.widget, texturePx: const Size(600, 600), widthM: 0.4, content: (_) => const SizedBox()));
    expect(wm.byId('notes')!.anchor.yaw, closeTo(1.1, 1e-9));
  });
}
