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
import 'package:orion_vision/app/perf_sweep.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/window_snapshot.dart';
import 'package:orion_vision/shell/glass_adapter.dart';
import 'package:orion_vision/shell/hand_grid_panel.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/presentation.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/shell/settings_panel.dart';
import 'package:orion_vision/shell/shell_windows.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

/// The build, layout and paint cost of both eyes with Settings, Notes and a
/// web window while the head turns (the pose changes every frame): each
/// window's content built every frame (before 2026-11-17) against kept
/// (EyeView.contentOf). Laptop CPU in the test binding: the ratio is the
/// point, not the milliseconds.
Future<void> _loadFonts() async {
  final loader = FontLoader('packages/orion_glass/Inter');
  loader.addFont(Future<ByteData>.value(ByteData.view(File('packages/orion_glass/fonts/Inter-Variable.ttf').readAsBytesSync().buffer)));
  await loader.load();
}

const _s22 = ScreenGeometry(sizeLogical: Size(3088 / 3.5, 1440 / 3.5), pixelRatio: 3.5, xdpi: 500);
const _deg = math.pi / 180;

void main() {
  setUpAll(_loadFonts);

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('orion/web'),
      (call) async => call.method == 'create' ? {'textureId': 9} : null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  testWidgets('every system window kept content is drawn in both eyes and a third view without a key clash', (tester) async {
    final eye = Size(_s22.sizeLogical.width / 2, _s22.sizeLogical.height);
    tester.view.physicalSize = Size(eye.width * 3, eye.height) * 3.5;
    tester.view.devicePixelRatio = 3.5;
    addTearDown(tester.view.reset);
    final tmp = Directory('${Directory.systemTemp.path}/orion_frame_cost_all');
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    tmp.createSync();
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
    Widget eyeOf(bool left) => EyeView(
          isLeft: left,
          scene: scene,
          windows: wm,
          hub: hub,
          registry: RegionRegistry(),
          interaction: interaction,
          pose: HeadPose.zero,
          cameraTextureId: null,
          showSkeleton: false,
          hud: null,
          background: const Color(0x00000000),
          drawHands: false,
        );
    await tester.pumpWidget(MaterialApp(
      home: OrionScope(
        windows: wm,
        input: hub,
        child: GlassApp(
          theme: ComfortSettings.themeFor(brightness: ComfortSettings.defaultBrightness, legibleText: true),
          child: AnimatedBuilder(
            animation: wm,
            builder: (context, _) => Stack(children: [
              Positioned(left: 0, top: 0, width: eye.width, height: eye.height, child: eyeOf(true)),
              Positioned(left: eye.width, top: 0, width: eye.width, height: eye.height, child: IgnorePointer(child: eyeOf(false))),
              // A third copy, as the recording's centre eye draws one.
              Positioned(left: eye.width * 2, top: 0, width: eye.width, height: eye.height, child: IgnorePointer(child: eyeOf(false))),
            ]),
          ),
        ),
      ),
    ));
    final environmentSettings = ShellSettings(tmp);
    addTearDown(environmentSettings.dispose);
    var yaw = -60.0;
    for (final (id, content) in <(String, Widget)>[
      ('photos', GalleryPanel(dir: tmp)),
      ('files', FilesPanel(dir: tmp)),
      ('keyboard', const KeyboardTestPanel()),
      ('environments', EnvironmentsPanel(settings: environmentSettings)),
      ('handgrid', const HandGridPanel()),
    ]) {
      await wm.open(WindowSpec(
        id: id,
        title: id,
        kind: WindowKind.widget,
        texturePx: const Size(900, 700),
        widthM: ShellScale.systemWindowM(0.5),
        anchor: WindowAnchor(yaw: (yaw += 24) * _deg, pitch: 0, distanceM: 1.6),
        content: (_) => content,
      ));
    }
    await wm.open(specForApp(AppCatalog.notes));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.takeException(), isNull);
    expect(wm.windows, hasLength(6));
    wm.dispose();
    await tester.pumpWidget(const SizedBox());
    tmp.deleteSync(recursive: true);
  });

  testWidgets('frame cost: window content kept against built every frame', (tester) async {
    final eye = Size(_s22.sizeLogical.width / 2, _s22.sizeLogical.height);
    tester.view.physicalSize = Size(eye.width * 2, eye.height) * 3.5;
    tester.view.devicePixelRatio = 3.5;
    addTearDown(tester.view.reset);
    final tmp = Directory('${Directory.systemTemp.path}/orion_frame_cost');
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    tmp.createSync();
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
    final pose = ValueNotifier<HeadPose>(HeadPose.zero);
    Widget eyeOf(bool left) => EyeView(
          isLeft: left,
          scene: scene,
          windows: wm,
          hub: hub,
          registry: registry,
          interaction: interaction,
          pose: pose.value,
          cameraTextureId: null,
          showSkeleton: false,
          hud: null,
          background: const Color(0x00000000),
          drawHands: false,
        );
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: OrionScope(
          windows: wm,
          input: hub,
          child: GlassApp(
            theme: ComfortSettings.themeFor(brightness: ComfortSettings.defaultBrightness, legibleText: true),
            child: AnimatedBuilder(
              animation: Listenable.merge([wm, pose]),
              builder: (context, _) => Stack(children: [
                Positioned(left: 0, top: 0, width: eye.width, height: eye.height, child: eyeOf(true)),
                Positioned(left: eye.width, top: 0, width: eye.width, height: eye.height, child: IgnorePointer(child: eyeOf(false))),
              ]),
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
      content: (_) => SettingsPanel(settings: settings, display: const {'model': 'SM-S908E', 'sdkInt': 35}),
    ));
    await wm.open(specForApp(AppCatalog.notes));
    await wm.open(WindowSpec(
      id: 'instagram',
      title: 'Instagram',
      kind: WindowKind.web,
      url: 'https://instagram.com',
      texturePx: const Size(810, 1440),
      widthM: ShellScale.windowM(0.5),
      anchor: const WindowAnchor(yaw: 31 * _deg, pitch: 0, distanceM: 1.2),
    ));
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    Future<double> run(bool memo) async {
      EyeView.memoContent = memo;
      for (var i = 0; i < 20; i++) {
        pose.value = HeadPose(yaw: i * 0.002, pitch: 0, roll: 0, timestampUs: i);
        await tester.pump(const Duration(milliseconds: 16));
      }
      final sw = Stopwatch()..start();
      const n = 150;
      for (var i = 0; i < n; i++) {
        pose.value = HeadPose(yaw: 0.05 * math.sin(i / 10), pitch: 0.02 * math.cos(i / 13), roll: 0, timestampUs: 1000 + i);
        await tester.pump(const Duration(milliseconds: 16));
      }
      return sw.elapsedMicroseconds / n / 1000;
    }

    final before = await run(false);
    final after = await run(true);
    final before2 = await run(false);
    final after2 = await run(true);
    EyeView.memoContent = true;
    // ignore: avoid_print
    print('frame cost (build, layout, paint; laptop test binding), both eyes, Settings + Notes + a web window, head turning: '
        'content built every frame ${before.toStringAsFixed(2)} / ${before2.toStringAsFixed(2)} ms, kept ${after.toStringAsFixed(2)} / ${after2.toStringAsFixed(2)} ms');
    expect(math.min(after, after2), lessThan(math.min(before, before2)));
    // The windows drawn once into an image for both eyes (WindowSnapshot):
    // turning the head makes no new images (only a size step on screen
    // would), and every frame still draws both eyes.
    PerfOverrides.snapshotWindows = true;
    pose.value = const HeadPose(yaw: 0.001, pitch: 0, roll: 0, timestampUs: 0);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    final snaps0 = WindowSnapshot.snapshots;
    final snap = await run(true);
    final made = WindowSnapshot.snapshots - snaps0;
    PerfOverrides.snapshotWindows = false;
    // ignore: avoid_print
    print('frame cost with windows as images: ${snap.toStringAsFixed(2)} ms per frame (UI thread), $made new images over the 170 turning frames for 2 system windows');
    expect(made, lessThanOrEqualTo(2));
    wm.dispose();
    tmp.deleteSync(recursive: true);
  });
}
