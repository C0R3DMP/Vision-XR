import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

void main() {
  testWidgets('native loss in virtual mode cannot reveal the tracking texture', (tester) async {
    final hub = InputHub();
    final registry = RegionRegistry();
    final windows = WindowManagerImpl(input: hub, currentGaze: () => (0, 0));
    final scene = SceneGeometry(
      eyeSize: const Size(441, 411),
      viewer: ViewerProfile.g10,
      screen: ScreenGeometry.s22Ultra,
      stereo: true,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 75,
      fillPassthrough: true,
    );
    final interaction = WindowInteraction(windows: windows, hub: hub, scene: () => scene);

    // Even a caller accidentally handing EyeView a live texture must not
    // show it in the room or the real-hand occlusion layer.
    Future<void> render(String mode, Color background) => tester.pumpWidget(
      MaterialApp(
        home: OrionScope(
          windows: windows,
          input: hub,
          child: Align(
            alignment: Alignment.topLeft,
            child: EyeView(
              isLeft: true,
              scene: scene,
              windows: windows,
              hub: hub,
              registry: registry,
              interaction: interaction,
              pose: HeadPose.zero,
              cameraTextureId: 123,
              showSkeleton: true,
              hud: null,
              occlusion: true,
              environmentMode: mode,
              background: background,
            ),
          ),
        ),
      ),
    );

    try {
      for (final mode in ['home', 'beach']) {
        await render(mode, Colors.black);
        expect(find.byType(Texture), findsNothing);
        expect(find.text('Virtual environment requires native stereo'), findsOneWidget);
        final hands = tester.widget<EyeHandsLayer>(find.byType(EyeHandsLayer));
        expect(hands.cameraTextureId, isNull);
        expect(hands.occlusion, isFalse);
        expect(hands.showSkeleton, isTrue);
        await render(mode, Colors.transparent);
        expect(find.text('Virtual environment requires native stereo'), findsNothing);
        expect(find.byType(Texture), findsNothing);
      }
      await render('camera', Colors.black);
      expect(find.byType(Texture), findsOneWidget);
      expect(tester.widget<EyeHandsLayer>(find.byType(EyeHandsLayer)).cameraTextureId, 123);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      windows.dispose();
      hub.dispose();
    }
  });
}
