import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/comfort.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/glass_adapter.dart';
import 'package:orion_vision/shell/head_locked.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/notes_panel.dart';
import 'package:orion_vision/shell/presentation.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';
import 'package:orion_vision/app/perf_sweep.dart' show PerfOverrides;

/// The left eye of the S22 Ultra in the G05 as the headset draws it: first
/// undistorted (goldens/lens_eye_linear.png: the room at the camera's true
/// 72.3 degrees, the Home window 0.7 m wide at 1.2 m, Notes below, the
/// head-locked bars in angles, a 10 degree grid), then through the lens
/// pass's mesh (goldens/lens_eye_warped.png: what the screen shows; the band
/// edges black, the barrel pre-distortion that the G05's pincushion undoes).
///
/// Run `flutter test --update-goldens test/shell/lens_golden_test.dart`.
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

const _s22 = ScreenGeometry(sizeLogical: Size(3088 / 3.5, 1440 / 3.5), pixelRatio: 3.5, xdpi: 500);
/// The phone's own density: the goldens are the eye's real px (1544 x 1440).
const _ratio = 3.5;

/// Lines every 10 degrees of yaw and pitch at the HUD plane, drawn straight
/// (the undistorted pinhole view).
class _GridPainter extends CustomPainter {
  _GridPainter(this.scene);
  final SceneGeometry scene;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0x55FFFFFF)
      ..strokeWidth = 0.6;
    for (var d = -60; d <= 60; d += 10) {
      final x = scene.headLocked(true, d.toDouble(), 0).dx;
      final y = scene.headLocked(true, 0, d.toDouble()).dy;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// The lens pass as Cardboard's distortion mesh: the band's grid at its
/// screen px, each vertex sampling the undistorted eye at LensWarp.sourceFor.
class _MeshPainter extends CustomPainter {
  _MeshPainter(this.image, this.warp);
  final ui.Image image;
  final LensWarp warp;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF000000));
    final (pos, tex, idx) = warp.mesh(cols: 64, rows: 64);
    final vertices = ui.Vertices(
      ui.VertexMode.triangles,
      pos,
      textureCoordinates: [for (final t in tex) t * _ratio],
      indices: idx,
    );
    final shader = ImageShader(image, TileMode.decal, TileMode.decal, Matrix4.identity().storage);
    canvas.drawVertices(vertices, BlendMode.srcOver, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

void main() {
  // These goldens are the windows drawn as widgets; the snapshot path (on by
  // default) has its own tests (window_snapshot_test, frame_cost_test).
  setUp(() => PerfOverrides.snapshotWindows = false);
  tearDown(PerfOverrides.reset);

  setUpAll(_loadFonts);

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  testWidgets('one eye through the lens mesh', (tester) async {
    final eye = Size(_s22.sizeLogical.width / 2, _s22.sizeLogical.height);
    tester.view.physicalSize = eye * _ratio;
    tester.view.devicePixelRatio = _ratio;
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
            // The app's comfort theme at its defaults (capped whites, legible text).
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
                    // The room stands in for the camera image, at its true angle.
                    Positioned.fromRect(rect: scene.cameraRect(true), child: const DemoRoom()),
                    Positioned.fill(child: CustomPaint(painter: _GridPainter(scene))),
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
                          hud: const SizedBox(
                            width: 150,
                            child: Text('ui 60 fps  hands 18 hz 35 ms\ncap>ptr 70 ms  presses 3', style: TextStyle(fontSize: 11, color: Color(0xFFFFFFFF))),
                          ),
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
    await wm.open(
      WindowSpec(
        id: 'home',
        title: 'Home',
        kind: WindowKind.widget,
        texturePx: const Size(1100, 760),
        widthM: ShellScale.systemWindowM(0.7),
        anchor: const WindowAnchor(yaw: 0, pitch: 0.05, distanceM: 1.2),
        content: (context) => Center(child: HomeView(tabBarExpanded: false, onOpen: (_) {})),
      ),
    );
    await wm.open(
      WindowSpec(
        id: 'notes',
        title: 'Notes',
        kind: WindowKind.widget,
        texturePx: const Size(900, 700),
        widthM: ShellScale.windowM(0.42),
        anchor: const WindowAnchor(yaw: 0.45, pitch: -0.15, distanceM: 1.4),
        content: (_) => const NotesPanel(),
      ),
    );
    for (var i = 0; i < 130; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await expectLater(find.byKey(boundary), matchesGoldenFile('goldens/lens_eye_linear.png'));

    // The Home window: 0.7875 m at 1.2 m is 2 atan(0.394 / 1.2) = 36.3
    // degrees wide (from the eye, 31 mm left of the head's centre), 12.5
    // percent more than the true-scale 0.7 m.
    final home = registry.frames['home']!;
    final a = math.atan((home.left - scene.left.axis.dx) / scene.focalPx);
    final b = math.atan((home.right - scene.left.axis.dx) / scene.focalPx);
    const half = 0.7 * ShellScale.factor * ShellScale.systemFactor / 2;
    expect((b - a) * 180 / math.pi, closeTo((math.atan((half + 0.031) / 1.2) + math.atan((half - 0.031) / 1.2)) * 180 / math.pi, 1.0));

    // The head-locked toolbar: 340 pt at 0.06075 degrees per point.
    final tool = find.byKey(const ValueKey('toolbar-home'));
    expect(tool, findsOneWidget);
    final btn = tester.getRect(tool);
    final btnDeg = (math.atan((btn.right - scene.left.axis.dx) / scene.focalPx) - math.atan((btn.left - scene.left.axis.dx) / scene.focalPx)) * 180 / math.pi;
    expect(btnDeg, closeTo(44 * ShellScale.uiDegPerPt, 0.05), reason: 'a 44 pt toolbar button spans 2.67 degrees');

    // Every pressable head-locked control inside the camera image (the hands
    // that press them are tracked there), at the 2026-11-17 size.
    final layout = HeadLockedBars.layoutReport(scene, eye);
    // ignore: avoid_print
    print('head-locked layout: $layout');
    expect(layout['inside_camera'], isTrue, reason: '$layout');

    final ro = tester.renderObject<RenderRepaintBoundary>(find.byKey(boundary));
    final image = (await tester.runAsync(() => ro.toImage(pixelRatio: _ratio)))!;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            child: SizedBox(width: eye.width, height: eye.height, child: CustomPaint(painter: _MeshPainter(image, scene.warp(true)!))),
          ),
        ),
      ),
    );
    await expectLater(find.byType(CustomPaint).first, matchesGoldenFile('goldens/lens_eye_warped.png'));
    wm.dispose();
  });
}
