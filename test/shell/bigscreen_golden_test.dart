import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/input.dart';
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
import 'package:orion_vision/shell/shell_windows.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

/// The big screen in the left eye of the S22 Ultra in the G05, at the
/// phone's own px (goldens/bigscreen_eye.png): YouTube's 16:9 window 1.9 m
/// wide at 2.6 m (40 degrees), its glass pane, bar and pin, the playback
/// ornament under it (back, YouTube home, dim the room), and the
/// head-locked controls. The page itself is a texture from the phone's
/// WebView, so here the pane shows through where the page would be.
///
/// Run `flutter test --update-goldens test/shell/bigscreen_golden_test.dart`.
Future<void> _loadFonts() async {
  final loader = FontLoader('packages/orion_glass/Inter');
  loader.addFont(Future<ByteData>.value(ByteData.view(File('packages/orion_glass/fonts/Inter-Variable.ttf').readAsBytesSync().buffer)));
  await loader.load();
}

const _s22 = ScreenGeometry(sizeLogical: Size(3088 / 3.5, 1440 / 3.5), pixelRatio: 3.5, xdpi: 500);

MockStreamHandlerEventSink? webSink;

void main() {
  setUpAll(_loadFonts);
  final web = <MethodCall>[];

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('orion/web'),
      (call) async {
        web.add(call);
        if (call.method == 'create') {
          // The page's first pixels follow (onPageCommitVisible).
          final id = (call.arguments as Map)['id'];
          scheduleMicrotask(() => webSink?.success({'id': id, 'generation': (call.arguments as Map)['generation'], 'event': 'visible'}));
          return {'textureId': 9};
        }
        if (call.method == 'key') return 'ok';
        return null;
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, sink) {
        webSink = sink;
      }),
    );
  });

  testWidgets('the big screen in one eye; its ornament reaches the page', (tester) async {
    final eye = Size(_s22.sizeLogical.width / 2, _s22.sizeLogical.height);
    tester.view.physicalSize = eye * 3.5;
    tester.view.devicePixelRatio = 3.5;
    addTearDown(tester.view.reset);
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
                        now: DateTime(2026, 11, 16, 9, 41),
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
    await wm.open(youtubeWideSpec(query: 'lofi'));
    // The page's first-pixels event is a platform message: let it arrive.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    // 1.9 m at 2.6 m from the eye 31 mm left of the head's centre: about 40
    // degrees across.
    final r = registry.frames[kYouTubeWideId]!;
    final deg = (math.atan((r.right - scene.left.axis.dx) / scene.focalPx) - math.atan((r.left - scene.left.axis.dx) / scene.focalPx)) * 180 / math.pi;
    expect(deg, closeTo(40.2, 1.0));
    expect(find.byKey(const ValueKey('bigscreen-back')), findsOneWidget);
    expect(find.byKey(const ValueKey('bigscreen-dim')), findsOneWidget);
    await expectLater(find.byKey(boundary), matchesGoldenFile('goldens/bigscreen_eye.png'));

    // The ornament's buttons, pressed through the eye's own transform (the
    // hand's pointer takes the same path): back goes to the page, home
    // loads YouTube's home, dim toggles the room.
    web.clear();
    await tester.tap(find.byKey(const ValueKey('bigscreen-back')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(web.where((c) => c.method == 'key').map((c) => (c.arguments as Map)['key']), ['back']);
    await tester.tap(find.byKey(const ValueKey('bigscreen-home')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(web.where((c) => c.method == 'navigate').map((c) => (c.arguments as Map)['url']), [youtubeUrl()]);
    expect(EnvironmentsPanel.roomDim.value, 0);
    await tester.tap(find.byKey(const ValueKey('bigscreen-dim')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(EnvironmentsPanel.roomDim.value, greaterThan(0));
    await tester.tap(find.byKey(const ValueKey('bigscreen-dim')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(EnvironmentsPanel.roomDim.value, 0);
    // Dimmed from the ornament, the room comes back when the big screen closes.
    await tester.tap(find.byKey(const ValueKey('bigscreen-dim')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(EnvironmentsPanel.roomDim.value, greaterThan(0));
    GlassAdapter.liftBigScreenDim(const WindowClosed(kYouTubeWideId));
    expect(EnvironmentsPanel.roomDim.value, 0);
    wm.dispose();
  });
}
