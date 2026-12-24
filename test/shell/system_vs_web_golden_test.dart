import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/apps.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/settings.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/app_specs.dart';
import 'package:orion_vision/shell/comfort.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/glass_adapter.dart';
import 'package:orion_vision/shell/head_locked.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/presentation.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/shell/settings_panel.dart';
import 'package:orion_vision/shell/shell_windows.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';
import 'package:orion_vision/app/perf_sweep.dart' show PerfOverrides;

/// My sizes of 2026-11-17 in one eye of the S22 Ultra in the G05,
/// at the phone's own px (goldens/system_vs_web_eye.png): Settings (a
/// system window, 1.35 times its e9b9e51 width in metres) on the left and
/// Instagram (a web window, its e9b9e51 size, its bar 1.35 times larger) on
/// the right, both at 1.2 m, with the head-locked controls at 0.06075
/// degrees per point. The page is a WebView texture on the phone, so its
/// pane shows through here.
///
/// Run `flutter test --update-goldens test/shell/system_vs_web_golden_test.dart`.
Future<void> _loadFonts() async {
  final loader = FontLoader('packages/orion_glass/Inter');
  loader.addFont(Future<ByteData>.value(ByteData.view(File('packages/orion_glass/fonts/Inter-Variable.ttf').readAsBytesSync().buffer)));
  await loader.load();
}

const _s22 = ScreenGeometry(sizeLogical: Size(3088 / 3.5, 1440 / 3.5), pixelRatio: 3.5, xdpi: 500);
const _deg = math.pi / 180;

MockStreamHandlerEventSink? webSink;

void main() {
  // These goldens are the windows drawn as widgets; the snapshot path (on by
  // default) has its own tests (window_snapshot_test, frame_cost_test).
  setUp(() => PerfOverrides.snapshotWindows = false);
  tearDown(PerfOverrides.reset);

  setUpAll(_loadFonts);

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('orion/web'),
      (call) async {
        if (call.method != 'create') return null;
        // The page's first pixels follow (onPageCommitVisible).
        final id = (call.arguments as Map)['id'];
        scheduleMicrotask(() => webSink?.success({'id': id, 'generation': (call.arguments as Map)['generation'], 'event': 'visible'}));
        return {'textureId': 9};
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, sink) {
        webSink = sink;
      }),
    );
  });

  testWidgets('Settings and a web window side by side in one eye: system 1.35x, web as before', (tester) async {
    final eye = Size(_s22.sizeLogical.width / 2, _s22.sizeLogical.height);
    tester.view.physicalSize = eye * 3.5;
    tester.view.devicePixelRatio = 3.5;
    addTearDown(tester.view.reset);
    // A fixed folder: Settings prints the key file's path, so a random temp
    // name would change the golden.
    final tmp = Directory('${Directory.systemTemp.path}/orion_system_vs_web');
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    tmp.createSync();
    addTearDown(() => tmp.deleteSync(recursive: true));
    final hub = InputHub();
    final registry = RegionRegistry();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0))..start();
    final scene = SceneGeometry(
      eyeSize: eye,
      viewer: ViewerProfile.g05,
      screen: _s22,
      stereo: true,
      cameraAspect: 640 / 360,
      cameraHfovDeg: 72.3,
      fillPassthrough: true,
      uiDegPerPt: ShellScale.uiDegPerPt,
      hudDegPerPt: ShellScale.hudDegPerPt,
    );
    final interaction = WindowInteraction(windows: wm, hub: hub, scene: () => scene);
    wm.registry = registry;
    wm.eyeSize = eye;
    wm.chromeBuilder = (context, state, content) => GlassAdapter.chromeFor(wm, context, state, content);
    final boundary = GlobalKey();

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: OrionScope(
          windows: wm,
          input: hub,
          child: GlassApp(
            theme: ComfortSettings.themeFor(brightness: ComfortSettings.defaultBrightness, legibleText: true),
            child: RepaintBoundary(
              key: boundary,
              child: SizedBox(
                width: eye.width,
                height: eye.height,
                child: Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    const Positioned.fill(child: ColoredBox(color: Color(0xFF000000))),
                    Positioned.fromRect(rect: scene.cameraRect(true), child: const DemoRoom()),
                    Positioned.fill(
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
                          background: const Color(0x00000000),
                          drawHands: false,
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: HeadLockedBars(
                        isLeft: true,
                        eyeSize: eye,
                        scene: scene,
                        orionState: OrionState.idle,
                        now: DateTime(2026, 11, 17, 9, 41),
                        toolbarBottom: HeadLockedBars.toolbarBottomFor(eye, scene.cameraRect(true)),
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
    final settings = ShellSettings(tmp);
    await wm.open(WindowSpec(
      id: 'settings',
      title: 'Settings',
      kind: WindowKind.widget,
      texturePx: ShellWindows.settingsTexture,
      widthM: ShellScale.systemWindowM(0.75),
      anchor: const WindowAnchor(yaw: -25 * _deg, pitch: 0, distanceM: 1.2),
      content: (_) => SettingsPanel(
        settings: settings,
        display: const {'model': 'SM-S908E', 'sdkInt': 35},
      ),
    ));
    final ig = specForApp(AppCatalog.instagram);
    await wm.open(WindowSpec(
      id: ig.id,
      title: ig.title,
      kind: ig.kind,
      url: ig.url,
      texturePx: ig.texturePx,
      widthM: ig.widthM,
      dpi: ig.dpi,
      anchor: const WindowAnchor(yaw: 31 * _deg, pitch: 0, distanceM: 1.2),
    ));
    // The page's first-pixels event is a platform message: let it arrive.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    double widthDeg(String id) {
      final r = registry.frames[id]!;
      return (math.atan((r.right - scene.left.axis.dx) / scene.focalPx) - math.atan((r.left - scene.left.axis.dx) / scene.focalPx)) * 180 / math.pi;
    }

    // ignore: avoid_print
    print('settings ${widthDeg('settings').toStringAsFixed(1)} deg wide, instagram ${widthDeg(ig.id).toStringAsFixed(1)} deg wide');
    expect(wm.byId('settings')!.widthM, closeTo(0.75 * 1.125 * 1.35, 1e-9));
    expect(wm.byId(ig.id)!.widthM, closeTo(0.5 * 1.125, 1e-9), reason: 'web windows keep their size');
    await expectLater(find.byKey(boundary), matchesGoldenFile('goldens/system_vs_web_eye.png'));
    wm.dispose();
  });
}
