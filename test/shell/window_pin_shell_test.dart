import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/glass_adapter.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

/// The pin on a window's bar through the shell's own path: the adapter's
/// chrome inside an eye, the region scope and the window interaction, the
/// window manager's anchor modes. One press is one step (the pin has one
/// owner, so a press never skips a mode), and the pin's region is a plain
/// control that neither moves nor closes the window.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a tap on the pin cycles World, Follow, Screen, World', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    const eye = Size(441, 411);
    tester.view.physicalSize = eye * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final hub = InputHub();
    final registry = RegionRegistry();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0))..start();
    final scene = SceneGeometry(
      eyeSize: eye,
      viewer: ViewerProfile.g05,
      screen: ScreenGeometry.s22Ultra,
      stereo: true,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 72.3,
      fillPassthrough: true,
    );
    final interaction = WindowInteraction(windows: wm, hub: hub, scene: () => scene);
    wm.registry = registry;
    wm.eyeSize = eye;
    wm.chromeBuilder = (context, state, content) => GlassAdapter.chromeFor(wm, context, state, content);
    final events = <WindowEvent>[];
    final sub = wm.events.listen(events.add);

    await tester.pumpWidget(
      MaterialApp(
        home: OrionScope(
          windows: wm,
          input: hub,
          child: GlassApp(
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
                drawHands: false,
              ),
            ),
          ),
        ),
      ),
    );
    await wm.open(WindowSpec(
      id: 'notes',
      title: 'Notes',
      kind: WindowKind.widget,
      texturePx: const Size(900, 700),
      widthM: 0.9,
      anchor: const WindowAnchor(yaw: 0, pitch: 0.12, distanceM: 1.2),
      content: (_) => const SizedBox(),
    ));
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final pin = find.byKey(const ValueKey('window-pin'));
    expect(pin, findsOneWidget);
    final anchorBefore = wm.byId('notes')!.anchor;

    final seen = <AnchorMode>[];
    for (var i = 0; i < 4; i++) {
      await tester.tap(pin);
      await tester.pump();
      seen.add(wm.anchorModeOf('notes'));
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(seen, [AnchorMode.follow, AnchorMode.screen, AnchorMode.world, AnchorMode.follow]);
    expect(events.whereType<WindowAnchorModeChanged>().length, 4, reason: 'one change per press, never two');
    expect(wm.byId('notes'), isNotNull, reason: 'the pin never closes the window');
    expect(wm.byId('notes')!.anchor.yaw, closeTo(anchorBefore.yaw, 1e-9), reason: 'and never moves it (no converter in the test)');
    expect(wm.anchorModes.value['notes'], AnchorMode.follow);
    expect(find.text('Follows you'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('Follows you'), findsNothing);
    unawaited(sub.cancel());
    wm.dispose();
  });
}
