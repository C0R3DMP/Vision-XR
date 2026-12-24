import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/settings.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/glass_adapter.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/shell/settings_panel.dart';
import 'package:orion_vision/shell/shell_windows.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

import 'settings_layout_test.dart' show expectTextFits;
import 'package:orion_vision/app/perf_sweep.dart' show PerfOverrides;

/// Every Settings section as one eye of the phone sees it: a 60 mm square
/// of the S22 Ultra's screen (1181 px at 500 dpi, 337.5 logical px at a
/// pixel ratio of 3.5), the Settings window 1.2 m ahead at its real width
/// (0.75 m), projected through the shell's own scene geometry. The render
/// is drawn 3.5x so the PNG has the phone's own pixels:
/// test/shell/goldens/settings_eye_<section>.png.
Future<void> _loadFonts() async {
  final loader = FontLoader('packages/orion_glass/Inter');
  loader.addFont(Future<ByteData>.value(ByteData.view(File('packages/orion_glass/fonts/Inter-Variable.ttf').readAsBytesSync().buffer)));
  await loader.load();
}

void main() {
  // These goldens are the windows drawn as widgets; the snapshot path (on by
  // default) has its own tests (window_snapshot_test, frame_cost_test).
  setUp(() => PerfOverrides.snapshotWindows = false);
  tearDown(() {
    PerfOverrides.reset();
    SettingsPanel.section.value = 0;
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);

  Future<void> withEye(WidgetTester tester, Future<void> Function() run) async {
    const events = EventChannel('orion/web/events');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const ratio = 3.5;
    const eye = Size(1181 / ratio, 1181 / ratio);
    tester.view.physicalSize = eye * ratio;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tmp = Directory('${Directory.systemTemp.path}/orion_settings_eye');
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    tmp.createSync();
    addTearDown(() => tmp.deleteSync(recursive: true));
    final settings = ShellSettings(tmp);

    final hub = InputHub();
    final registry = RegionRegistry();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0));
    final scopeKeyboard = GlassKeyboardController();
    final eyeKeyboard = GlassKeyboardController();
    try {
      messenger.setMockStreamHandler(events, MockStreamHandler.inline(onListen: (_, _) {}));
      wm.start();
      final scene = SceneGeometry(
        eyeSize: eye,
        viewer: ViewerProfile.g10,
        screen: const ScreenGeometry(sizeLogical: eye, pixelRatio: ratio, xdpi: 500),
        stereo: false,
        cameraAspect: 16 / 9,
        cameraHfovDeg: 75,
        fillPassthrough: true,
      );
      final interaction = WindowInteraction(windows: wm, hub: hub, scene: () => scene);
      wm.registry = registry;
      wm.chromeBuilder = (context, state, content) => GlassAdapter.chromeFor(wm, context, state, content);

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: OrionScope(
            windows: wm,
            input: hub,
            child: GlassApp(
              child: GlassKeyboardScope(
                controller: scopeKeyboard,
                child: Material(
                  type: MaterialType.transparency,
                  child: Stack(
                    children: [
                      const Positioned.fill(child: DemoRoom()),
                      Positioned(
                        left: 0,
                        top: 0,
                        child: Transform.scale(
                          scale: ratio,
                          alignment: Alignment.topLeft,
                          child: SizedBox.fromSize(
                            size: eye,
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
                                keyboard: eyeKeyboard,
                                background: const Color(0x00000000),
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
          ),
        ),
      );
      await wm.open(
        WindowSpec(
          id: 'settings',
          title: 'Settings',
          kind: WindowKind.widget,
          texturePx: ShellWindows.settingsTexture,
          widthM: 0.75,
          anchor: const WindowAnchor(yaw: 0, pitch: 0, distanceM: 1.2),
          content: (_) => SettingsPanel(
            settings: settings,
            display: const {'model': 'SM-S908E', 'sdkInt': 35},
          ),
        ),
      );
      await run();
    } finally {
      // The widget listeners must detach before their controllers are
      // disposed. Flush WindowManager's EventChannel cancellation before
      // removing the fake handler, including after a failed golden.
      try {
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        try {
          wm.dispose();
          hub.dispose();
          scopeKeyboard.dispose();
          eyeKeyboard.dispose();
          await tester.pump();
        } finally {
          messenger.setMockStreamHandler(events, null);
        }
      }
    }
  }

  Future<void> showSection(WidgetTester tester, int index) async {
    SettingsPanel.section.value = index;
    for (var f = 0; f < 80; f++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.takeException(), isNull);
  }

  testWidgets('each Settings section in one phone eye (60 mm) fits', (tester) async {
    await withEye(tester, () async {
      for (var i = 0; i < SettingsPanel.sections.length; i++) {
        await showSection(tester, i);
        expectTextFits(tester, 'eye, ${SettingsPanel.sections[i].$1}');
      }
    });
  });

  // Keep all applicable PNG references, independently from the fit check
  // and from each other, preserving the preceding visual states.
  for (final label in <String>['Display', 'Hands', 'Apps', 'About']) {
    testWidgets('Settings $label one phone eye golden', (tester) async {
      await withEye(tester, () async {
        final target = SettingsPanel.sections.indexWhere((section) => section.$1 == label);
        expect(target, greaterThanOrEqualTo(0), reason: 'Missing Settings section $label');
        for (var i = 0; i <= target; i++) {
          await showSection(tester, i);
        }
        await expectLater(find.byType(Stack).first, matchesGoldenFile('goldens/settings_eye_${label.toLowerCase()}.png'));
      });
    });
  }
}
