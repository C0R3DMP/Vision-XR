import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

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

/// Windows are planes in the world. The maths tests check the projection
/// numbers; the renders show the same scene with the head turned 0, 25 and
/// 45 degrees and moved 20 cm to the side, so you can see a window
/// turn and shift like a panel on a wall (test/shell/goldens/perspective_*.png,
/// copied beside the visionOS pairs as 21_perspective_*.png).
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

/// A mono eye of [eye] size with its axis in the middle (the mono placement
/// takes the axis from the screen, so the screen is the eye here).
SceneGeometry _scene(Size eye, {bool stereo = false}) => SceneGeometry(
      eyeSize: eye,
      viewer: ViewerProfile.g10,
      screen: stereo ? ScreenGeometry.s22Ultra : ScreenGeometry(sizeLogical: eye, pixelRatio: 3.5, xdpi: 500),
      stereo: stereo,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 75,
      fillPassthrough: true,
    );

WindowState _window({double yaw = 0, double pitch = 0, double distance = 1.2, double widthM = 0.5}) => WindowState(
      spec: const WindowSpec(id: 'w', title: 'w', kind: WindowKind.widget, texturePx: Size(800, 500)),
      anchor: WindowAnchor(yaw: yaw, pitch: pitch, distanceM: distance),
      widthM: widthM,
      focused: true,
      zOrder: 0,
      ready: true,
    );

void main() {
  // These goldens are the windows drawn as widgets; the snapshot path (on by
  // default) has its own tests (window_snapshot_test, frame_cost_test).
  setUp(() => PerfOverrides.snapshotWindows = false);
  tearDown(PerfOverrides.reset);

  TestWidgetsFlutterBinding.ensureInitialized();

  group('projection maths', () {
    const eye = Size(1280, 800);
    final scene = _scene(eye);

    test('a window straight ahead is a rectangle on the axis whose width is widthM / distance x focal', () {
      final q = scene.windowQuad(true, _window(), HeadPose.zero)!;
      final b = q.bounds;
      expect(b.center.dx, closeTo(scene.left.axis.dx, 0.01));
      expect(b.center.dy, closeTo(scene.left.axis.dy, 0.01));
      expect(b.width, closeTo(0.5 / 1.2 * scene.focalPx, 0.01));
      expect(q.topLeft.dy, closeTo(q.topRight.dy, 1e-6), reason: 'a facing window has no convergence');
    });

    test('turning the head: the window stays where it is in the world and is drawn off axis in true perspective', () {
      final w = _window();
      final facing = scene.windowQuad(true, w, HeadPose.zero)!;
      for (final deg in <double>[25, 45]) {
        final yaw = deg * math.pi / 180;
        final q = scene.windowQuad(true, w, HeadPose(yaw: yaw, pitch: 0, roll: 0, timestampUs: 0))!;
        // The window's centre moves to the left of the axis by tan(yaw) x focal.
        final centre = scene.projectWorld(true, SceneGeometry.directionOf3(0, 0)..scale(1.2), HeadPose(yaw: yaw, pitch: 0, roll: 0, timestampUs: 0))!;
        expect(centre.dx - scene.left.axis.dx, closeTo(-math.tan(yaw) * scene.focalPx, 0.01));
        expect(q.bounds.center.dx, lessThan(scene.left.axis.dx - 100));
        // A pinhole image plane stretches things off axis by 1 / cos^2: the
        // panel is wider on the flat image (the lens undoes this) and the
        // edge further from the axis (the left one) is taller, so the quad
        // is a trapezoid, not a rectangle.
        final ratio = q.bounds.width / facing.bounds.width;
        expect(ratio, greaterThan(1));
        expect(ratio, closeTo(1 / math.pow(math.cos(yaw), 2), 0.25 * ratio));
        final leftH = (q.bottomLeft - q.topLeft).distance;
        final rightH = (q.bottomRight - q.topRight).distance;
        expect(leftH, greaterThan(rightH + 1), reason: 'at yaw $deg the edge further from the axis is taller');
      }
    });

    test('moving the head sideways slides the window the other way (parallax) and keeps it parallel', () {
      final w = _window();
      final still = scene.windowQuad(true, w, HeadPose.zero)!;
      final moved = scene.windowQuad(true, w, HeadPose.zero, headM: (x: 0.2, y: 0, z: 0))!;
      // Parallax: 0.2 m at 1.2 m depth shifts the centre by 0.2 / 1.2 x focal to the left.
      final expected = -0.2 / 1.2 * scene.focalPx;
      expect(moved.bounds.center.dx - still.bounds.center.dx, closeTo(expected, 0.5));
      // The panel is parallel to the image plane, so its edges keep their
      // height: depth, not distance, sets the size in a pinhole projection.
      final leftH = (moved.bottomLeft - moved.topLeft).distance;
      final rightH = (moved.bottomRight - moved.topRight).distance;
      expect(leftH, closeTo(rightH, 1e-6));
      expect(leftH, closeTo((still.bottomLeft - still.topLeft).distance, 1e-6));
    });

    test('a window placed to the side and then looked at straight is seen edge-on by the right amount', () {
      // Placed at yaw 40 degrees (it faces the origin from there); the head
      // then turns to look straight at it: it is face-on again.
      final w = _window(yaw: 40 * math.pi / 180);
      final q = scene.windowQuad(true, w, HeadPose(yaw: 40 * math.pi / 180, pitch: 0, roll: 0, timestampUs: 0))!;
      expect(q.bounds.center.dx, closeTo(scene.left.axis.dx, 0.01));
      expect((q.bottomLeft - q.topLeft).distance, closeTo((q.bottomRight - q.topRight).distance, 1e-6));
      // Looked at from straight ahead instead (head at yaw 0), the panel at
      // 40 degrees stands at an angle to the line of sight through the axis.
      final side = scene.windowQuad(true, w, HeadPose.zero)!;
      expect(side.bounds.center.dx, greaterThan(scene.left.axis.dx + 0.5 * scene.focalPx));
    });

    test('the two eyes see the window with parallax', () {
      final s = _scene(const Size(441, 411), stereo: true);
      final w = _window();
      final l = s.windowQuad(true, w, HeadPose.zero)!;
      final r = s.windowQuad(false, w, HeadPose.zero)!;
      // Relative to each eye's axis the near window sits toward the nose.
      final lOff = l.bounds.center.dx - s.left.axis.dx;
      final rOff = r.bounds.center.dx - s.right.axis.dx;
      expect(lOff, greaterThan(0));
      expect(rOff, lessThan(0));
      expect(lOff, closeTo(-rOff, 0.5));
    });

    test('the homography maps the local rectangle onto the quad', () {
      final q = scene.windowQuad(true, _window(yaw: 0.6, pitch: 0.1), HeadPose(yaw: 0.2, pitch: -0.1, roll: 0.05, timestampUs: 0))!;
      const local = Rect.fromLTWH(80, 0, 400, 250);
      final h = q.homographyFrom(local);
      Offset map(Offset p) => MatrixUtils.transformPoint(h, p);
      for (final (src, dst) in <(Offset, Offset)>[
        (local.topLeft, q.topLeft),
        (local.topRight, q.topRight),
        (local.bottomRight, q.bottomRight),
        (local.bottomLeft, q.bottomLeft),
      ]) {
        expect((map(src) - dst).distance, lessThan(0.01));
      }
      // The centre of the rectangle lands inside the quad, not at its bounds centre.
      final c = map(local.center);
      expect(q.bounds.contains(c), isTrue);
    });

    test('a window behind the head is not drawn', () {
      expect(scene.windowQuad(true, _window(yaw: math.pi), HeadPose.zero), isNull);
    });
  });

  group('renders', () {
    setUpAll(_loadFonts);
    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('orion/web'),
        (call) async => call.method == 'create' ? {'textureId': 7} : null,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel('orion/web/events'),
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
    });

    Future<void> render(WidgetTester tester, String name, HeadPose pose, HeadPositionM headM) async {
      const eye = Size(1280, 800);
      tester.view.physicalSize = eye;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final hub = InputHub();
      final registry = RegionRegistry();
      final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0))..start();
      final scene = _scene(eye);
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
                  // The room is a wall in the world too (3 m ahead, 6 m wide),
                  // so the pictures show the windows staying with the room
                  // while the head turns or moves.
                  Positioned.fill(child: _WorldRoom(scene: scene, pose: pose, headM: headM)),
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
                        pose: pose,
                        headPositionM: headM,
                        cameraTextureId: null,
                        showSkeleton: false,
                        hud: null,
                        keyboard: keyboard,
                        background: const Color(0x00000000),
                      ),
                    ),
                  ),
                  // The control bar is the one head-locked element: same place
                  // on the screen whatever the pose.
                  Positioned(
                    left: eye.width / 2 - 150,
                    top: 10,
                    child: SizedBox(width: 300, child: Center(child: ControlBar(compact: true, expanded: true, now: DateTime(2026, 11, 16, 14, 30)))),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      // The same scene every time: the Home View left, a tall "YouTube"
      // window in front, Notes to the right, all placed while the head
      // looked straight ahead, then the head moves.
      await wm.open(
        WindowSpec(
          id: 'home',
          title: 'Home',
          kind: WindowKind.widget,
          texturePx: const Size(1100, 760),
          widthM: 0.5,
          anchor: const WindowAnchor(yaw: -0.36, pitch: 0.02, distanceM: 1.3),
          content: (context) => Center(child: HomeView(tabBarExpanded: false, onOpen: (_) {})),
        ),
      );
      await wm.open(
        WindowSpec(
          id: 'youtube',
          title: 'YouTube',
          kind: WindowKind.widget,
          texturePx: const Size(810, 1440),
          widthM: 0.3,
          anchor: const WindowAnchor(yaw: 0.0, pitch: -0.03, distanceM: 1.3),
          content: (context) => const _FakeVideoPage(),
        ),
      );
      await wm.open(
        WindowSpec(
          id: 'notes',
          title: 'Notes',
          kind: WindowKind.widget,
          texturePx: const Size(900, 700),
          widthM: 0.4,
          anchor: const WindowAnchor(yaw: 0.34, pitch: -0.04, distanceM: 1.5),
          content: (_) => const NotesPanel(),
        ),
      );
      for (var i = 0; i < 130; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      wm.nudge('notes');
      await tester.pump();
      await tester.pump();
      await expectLater(find.byType(Stack).first, matchesGoldenFile('goldens/perspective_$name.png'));
    }

    testWidgets('yaw 0', (tester) => render(tester, 'yaw0', HeadPose.zero, headAtOrigin));
    testWidgets('yaw 25', (tester) => render(tester, 'yaw25', HeadPose(yaw: 25 * math.pi / 180, pitch: 0, roll: 0, timestampUs: 0), headAtOrigin));
    testWidgets('yaw 45', (tester) => render(tester, 'yaw45', HeadPose(yaw: 45 * math.pi / 180, pitch: 0, roll: 0, timestampUs: 0), headAtOrigin));
    testWidgets('lateral 20 cm', (tester) => render(tester, 'lateral20cm', HeadPose.zero, (x: 0.2, y: 0, z: 0)));
  });
}

/// A stand-in for a web page: a dark page with a video frame and rows, so
/// the perspective shows on content too.
class _FakeVideoPage extends StatelessWidget {
  const _FakeVideoPage();

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: const Color(0xFF0F0F0F),
        child: Column(
          children: [
            Container(height: 228, color: const Color(0xFF2A2A2A), child: const Center(child: CustomPaint(size: Size(56, 56), painter: _PlayPainter()))),
            for (var i = 0; i < 4; i++)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                child: Row(
                  children: [
                    Container(width: 150, height: 84, decoration: BoxDecoration(color: const Color(0xFF3A3A3A), borderRadius: BorderRadius.circular(8))),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(height: 12, width: 180, color: const Color(0xFF555555)),
                          const SizedBox(height: 8),
                          Container(height: 10, width: 120, color: const Color(0xFF444444)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
}

class _PlayPainter extends CustomPainter {
  const _PlayPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width * 0.28, size.height * 0.18)
      ..lineTo(size.width * 0.84, size.height * 0.5)
      ..lineTo(size.width * 0.28, size.height * 0.82)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xB3FFFFFF));
  }

  @override
  bool shouldRepaint(_PlayPainter old) => false;
}

/// The demo room in the world: the front wall 3 m ahead (the demo room
/// picture, 5.6 m by 4.4 m, its right edge at x = 3 m) and a plain side wall
/// at x = 3 m running from the corner back to 0.3 m ahead of the head,
/// both drawn through the same projection as the windows.
class _WorldRoom extends StatelessWidget {
  const _WorldRoom({required this.scene, required this.pose, required this.headM});
  final SceneGeometry scene;
  final HeadPose pose;
  final HeadPositionM headM;

  Widget _plane(WindowQuad? quad, Size layout, Widget child) {
    if (quad == null) return const SizedBox.shrink();
    return Positioned.fill(
      child: Transform(
        transform: quad.homographyFrom(Offset.zero & layout),
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: 0,
          maxWidth: double.infinity,
          minHeight: 0,
          maxHeight: double.infinity,
          child: SizedBox(width: layout.width, height: layout.height, child: child),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const front = WindowAnchor(yaw: 0, pitch: 0, distanceM: 3);
    const side = WindowAnchor(yaw: math.pi / 2, pitch: 0, distanceM: 3);
    return ColoredBox(
      color: const Color(0xFF2B2420),
      child: ClipRect(
        child: Stack(
          children: [
            _plane(
              scene.planeQuad(true, side, 2.7, 4.4, pose, rightM: -1.65, headM: headM),
              const Size(1080, 1760),
              const CustomPaint(painter: _SideWallPainter(), size: Size.infinite),
            ),
            _plane(
              scene.planeQuad(true, front, 5.6, 4.4, pose, rightM: 0.2, headM: headM),
              const Size(2240, 1760),
              const DemoRoom(),
            ),
          ],
        ),
      ),
    );
  }
}

class _SideWallPainter extends CustomPainter {
  const _SideWallPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, const [Color(0xFF625D57), Color(0xFF38342F)]),
    );
    final floorY = size.height * 0.7;
    canvas.drawRect(
      Rect.fromLTRB(0, floorY, size.width, size.height),
      Paint()..shader = ui.Gradient.linear(Offset(0, floorY), Offset(0, size.height), const [Color(0xFF4A3F36), Color(0xFF2B2420)]),
    );
  }

  @override
  bool shouldRepaint(_SideWallPainter old) => false;
}
