import 'dart:async';
import 'dart:io';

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
import 'package:orion_vision/shell/notes_panel.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';
import 'package:orion_vision/app/perf_sweep.dart' show PerfOverrides;

/// Renders one eye of the real shell composition (the adapter's chrome at
/// the windows' nominal sizes, the Home View window, a 405 x 720 web
/// window, the Notes window, the control bar and the bottom toolbar) into
/// test/shell/goldens/shell_eye.png, for the visionOS side-by-side pictures.
///
/// Run `flutter test --update-goldens test/shell/shell_look_test.dart`.
Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader('packages/orion_glass/$family');
    for (final f in files) {
      final bytes = File('packages/orion_glass/fonts/$f').readAsBytesSync();
      loader.addFont(Future<ByteData>.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }

  await load('Inter', <String>['Inter-Variable.ttf']);
  await load('Playfair Display', <String>['PlayfairDisplay-Variable.ttf']);
  await load('Noto Sans Arabic', <String>['NotoSansArabic-Variable.ttf']);
}

MockStreamHandlerEventSink? webSink;

void main() {
  // These goldens are the windows drawn as widgets; the snapshot path (on by
  // default) has its own tests (window_snapshot_test, frame_cost_test).
  setUp(() => PerfOverrides.snapshotWindows = false);
  tearDown(PerfOverrides.reset);

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('orion/web'),
      (call) async {
        if (call.method != 'create') return null;
        // The page's first pixels follow (onPageCommitVisible).
        final id = (call.arguments as Map)['id'];
        scheduleMicrotask(() => webSink?.success({'id': id, 'generation': (call.arguments as Map)['generation'], 'event': 'visible'}));
        return {'textureId': 7};
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, sink) {
        webSink = sink;
      }),
    );
  });

  testWidgets('one eye of the shell with the glass chrome', (tester) async {
    const eye = Size(1280, 800);
    tester.view.physicalSize = eye;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final hub = InputHub();
    final registry = RegionRegistry();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0))..start();
    final scene = SceneGeometry(
      eyeSize: eye,
      viewer: ViewerProfile.g10,
      // Mono: the axis comes from the screen, so the screen is the eye.
      screen: const ScreenGeometry(sizeLogical: eye, pixelRatio: 3.5, xdpi: 500),
      stereo: false,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 75,
      fillPassthrough: true,
    );
    final interaction = WindowInteraction(windows: wm, hub: hub, scene: () => scene);
    wm.registry = registry;
    wm.chromeBuilder = (context, state, content) => GlassAdapter.chromeFor(wm, context, state, content);
    final keyboard = GlassKeyboardController();

    await tester.pumpWidget(
      MaterialApp(
        home: OrionScope(
          windows: wm,
          input: hub,
          child: GlassApp(
            child: Stack(
              children: [
                const Positioned.fill(child: DemoRoom()),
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
                      keyboard: keyboard,
                      background: const Color(0x00000000),
                    ),
                  ),
                ),
                // The shell's head-locked chrome, as ShellScreen places it.
                Positioned(
                  left: eye.width / 2 - 150,
                  top: 10,
                  child: SizedBox(
                    width: 300,
                    child: Center(child: ControlBar(orionState: OrionState.idle, compact: true, expanded: true, now: DateTime(2026, 11, 16, 9, 41), onOrionTap: () {})),
                  ),
                ),
                Positioned(
                  left: eye.width / 2 - 170,
                  bottom: 14,
                  child: SizedBox(
                    width: 340,
                    child: Center(
                      child: GlassSurface(
                        shape: const GlassShape.capsule(),
                        elevation: 0.35,
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            GlassIconButton(icon: GlassIcons.home, style: GlassButtonStyle.plain, onPressed: () {}),
                            const SizedBox(width: 16),
                            GlassIconButton(icon: GlassIcons.micOff, style: GlassButtonStyle.plain, onPressed: () {}),
                            const SizedBox(width: 16),
                            GlassIconButton(icon: GlassIcons.eye, style: GlassButtonStyle.plain, onPressed: () {}),
                            const SizedBox(width: 16),
                            GlassIconButton(icon: GlassIcons.more, style: GlassButtonStyle.plain, onPressed: () {}),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await wm.open(
      WindowSpec(
        id: 'home',
        title: 'Home',
        kind: WindowKind.widget,
        texturePx: const Size(1100, 760),
        widthM: 0.7,
        anchor: const WindowAnchor(yaw: -0.2, pitch: 0.04, distanceM: 1.2),
        content: (context) => Center(child: HomeView(tabBarExpanded: false, onOpen: (_) {})),
      ),
    );
    await wm.open(
      const WindowSpec(
        id: 'instagram',
        title: 'Instagram',
        kind: WindowKind.web,
        url: 'https://x',
        widthM: 0.3,
        anchor: WindowAnchor(yaw: 0.3, pitch: -0.02, distanceM: 1.3),
      ),
    );
    await wm.open(
      WindowSpec(
        id: 'notes',
        title: 'Notes',
        kind: WindowKind.widget,
        texturePx: const Size(900, 700),
        widthM: 0.42,
        anchor: const WindowAnchor(yaw: 0.0, pitch: -0.2, distanceM: 1.6),
        content: (_) => const NotesPanel(),
      ),
    );
    // The open springs settle in about a second; give them two. The region
    // registry records on a rebuild (the head pose rebuilds every frame in
    // the app), so nudge the windows once the springs are still.
    // The page's first-pixels event is a platform message: let it arrive.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    for (var i = 0; i < 130; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    wm.nudge('notes');
    wm.nudge('instagram');
    await tester.pump();
    await tester.pump();
    await expectLater(find.byType(Stack).first, matchesGoldenFile('goldens/shell_eye.png'));
    expect(registry.frames['instagram']!.width, greaterThan(50));
    // The Notes window's content sits under the 76 pt title row: the content
    // rect the actions map over is shorter than the frame by that row, and
    // the web window (no title row) keeps its whole frame.
    final notesFrame = registry.frames['notes']!;
    final notesContent = wm.contentRectOf('notes')!;
    final scale = notesFrame.width / wm.byId('notes')!.spec.nominalSize.width;
    expect(notesContent.top - notesFrame.top, closeTo(GlassWindow.headerHeight * scale, 1.5));
    expect(notesContent.height, closeTo(notesFrame.height - GlassWindow.headerHeight * scale, 1.5));
    final webContent = wm.contentRectOf('instagram')!;
    expect(webContent.top, closeTo(registry.frames['instagram']!.top, 1.5));
  });
}
