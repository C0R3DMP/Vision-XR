import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/pointer_synth.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

/// The assistant's actions on a shell (widget) window: a tap through
/// `inject` presses a button inside the window, a screenshot comes back as
/// PNG, and a window that is off screen refuses the tap.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('inject taps a widget window, screenshot returns PNG, off screen is refused', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    const eye = Size(441, 411);
    final hub = InputHub();
    final registry = RegionRegistry();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0))..start();
    final scene = SceneGeometry(
      eyeSize: eye,
      viewer: ViewerProfile.g10,
      screen: ScreenGeometry.s22Ultra,
      stereo: true,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 75,
      fillPassthrough: true,
    );
    final interaction = WindowInteraction(windows: wm, hub: hub, scene: () => scene);
    final synth = PointerSynth(hub: hub, windows: wm, registry: registry, scene: () => scene);
    wm.registry = registry;
    wm.eyeSize = eye;
    wm.widgetTap = synth.tapAt;
    wm.widgetDrag = synth.dragFromTo;
    wm.widgetScreenshot = (id, maxSide) async {
      final boundary = registry.boundaries[id]?.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ImageByteFormat.png);
      return data?.buffer.asUint8List();
    };

    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: OrionScope(
          windows: wm,
          input: hub,
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                child: AnimatedBuilder(
                  animation: wm,
                  builder: (context, _) => EyeView(
                    isLeft: true,
                    scene: scene,
                    windows: wm,
                    hub: hub,
                    registry: registry,
                    interaction: interaction,
                    pose: HeadPose.zero,
                    cameraTextureId: null,
                    showSkeleton: false,
                    hud: null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await wm.open(WindowSpec(
      id: 'notes',
      title: 'Notes',
      kind: WindowKind.widget,
      texturePx: const Size(900, 1100),
      widthM: 0.5,
      content: (_) => Center(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => taps++,
          child: const SizedBox(width: 300, height: 300, child: ColoredBox(color: Colors.blue)),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(registry.frames['notes'], isNotNull);

    // A tap in the middle of the content lands on the button.
    final r = await wm.inject('notes', const InputAction.tap(0.5, 0.5));
    expect(r.ok, isTrue, reason: r.error);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(taps, 1);

    // A screenshot of the widget window is a PNG.
    // Image encoding needs the real event loop.
    final shot = await tester.runAsync(() => wm.screenshot('notes', maxSide: 256));
    expect(shot, isNotNull);
    expect(shot!.length, greaterThan(8));
    expect(shot.sublist(1, 4), [0x50, 0x4E, 0x47]);

    // Turned far to the side, the window is off screen and the tap is refused.
    wm.move('notes', const WindowAnchor(yaw: 2.5, pitch: 0));
    await tester.pump();
    await tester.pump();
    final off = await wm.inject('notes', const InputAction.tap(0.5, 0.5));
    expect(off.ok, isFalse);
    expect(off.error, contains('outside'));
    expect(taps, 1);
  });
}
