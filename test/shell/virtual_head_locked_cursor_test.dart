import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/ray_caster.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

// Captures the actual cursor draw locations without goldens or a GPU.
class _CanvasProbe implements Canvas {
  final centres = <Offset>[];

  @override
  void drawCircle(Offset c, double radius, Paint paint) => centres.add(c);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final scene = SceneGeometry(
    eyeSize: const Size(441, 411),
    viewer: ViewerProfile.g10,
    screen: ScreenGeometry.s22Ultra,
    stereo: true,
    cameraAspect: 16 / 9,
    cameraHfovDeg: 75,
    fillPassthrough: false,
  );
  final origin = Offset(0, scene.eyeSize.height);

  test('head-locked native cursor uses the real bottom-row hit in each eye', () {
    final point = Vector3(0.2, -0.2, 1.2);
    final px = scene.projectWorld(true, point.normalized() * 1.2, HeadPose.zero)!;
    final registry = RegionRegistry()..headLockedOrigin = origin;
    registry.headLocked['toolbar'] = () => Rect.fromCenter(
      center: px + origin, width: 8, height: 8,
    );
    final hit = RayCaster.cast(Vector3.zero(), point.normalized(), registry, scene);
    expect(hit.headLocked, 'toolbar');
    expect(hit.eyePx.dy - origin.dy, closeTo(px.dy, 0.001));
    // The fallback distance is not the HUD plane distance; derive expected
    // from the hit's left eye coordinates instead of reprojecting its world point.
    final cursor = HandPointer(handId: 1, eyePx: hit.eyePx,
      hitWorld: (x: hit.point.x, y: hit.point.y, z: hit.point.z));
    final left = hit.eyePx - origin;
    expect(HeadLockedHandCursorLayer.position(scene, true, cursor), left);
    final shift = scene.headLocked(false, 0, 0) - scene.headLocked(true, 0, 0);
    expect((HeadLockedHandCursorLayer.position(scene, false, cursor)! - left - shift).distance, lessThan(1e-8));

    final world = HandPointer(handId: 1, eyePx: hit.eyePx,
      hitWorld: cursor.hitWorld, windowId: 'window');
    expect(HeadLockedHandCursorLayer.position(scene, true, world), isNull);
    final noHit = HandPointer(handId: 1, eyePx: hit.eyePx);
    expect(HeadLockedHandCursorLayer.position(scene, true, noHit), isNull);
    final singleRow = HandPointer(handId: 1, eyePx: left, hitWorld: cursor.hitWorld);
    expect(HeadLockedHandCursorLayer.position(scene, true, singleRow), isNull);
  });

  testWidgets('native VR draws toolbar cursor only in the unwarped last layer', (tester) async {
    final hub = InputHub();
    addTearDown(hub.dispose);
    final worldPoint = Vector3(0, -0.1, 1.2);
    final leftHit = scene.projectWorld(true, worldPoint, HeadPose.zero)!;
    final pointer = HandPointer(
      handId: 1,
      eyePx: leftHit + origin,
      hitWorld: (x: worldPoint.x, y: worldPoint.y, z: worldPoint.z),
      pressing: true,
    );
    hub.hands.value = [
      HandState(
        hand: Handedness.right,
        landmarks: List.filled(21, const Offset(0.2, 0.2)),
        pinch: 0.8, pinching: true, timestampMs: 1, id: 1,
      ),
    ];
    hub.handPointers.value = [pointer];
    hub.pointerPosition.value = pointer.eyePx;

    // Native world row was rendered from a different pose; reproduces the
    // former world-warp mismatch instead of just comparing identical frames.
    final pose = HeadPose.zero.copyWith(yaw: 0.12);
    final formerWorldLocation = scene.projectWorld(true, worldPoint, pose)!;
    expect((formerWorldLocation - leftHit).distance, greaterThan(5));

    final widget = MaterialApp(home: SizedBox.fromSize(
      size: scene.eyeSize,
      child: Stack(children: [
        Positioned.fill(child: EyeHandsLayer(
          isLeft: true, scene: scene, hub: hub, pose: pose,
          cameraTextureId: null, showSkeleton: false,
          separateHeadLockedCursor: true,
        )),
        Positioned.fill(child: HeadLockedHandCursorLayer(
          scene: scene, isLeft: true, hub: hub,
        )),
      ]),
    ));
    await tester.pumpWidget(widget);

    CustomPainter painterOf(Type layer) => tester.widget<CustomPaint>(
      find.descendant(of: find.byType(layer), matching: find.byType(CustomPaint)),
    ).painter!;
    final worldCanvas = _CanvasProbe();
    painterOf(EyeHandsLayer).paint(worldCanvas, scene.eyeSize);
    // Two circles for the hand ring remain in the world layer, not the HUD
    // click cursor. No stale duplicate at the world-reprojected position.
    expect(worldCanvas.centres, hasLength(2));
    expect(worldCanvas.centres, isNot(contains(formerWorldLocation)));
    final hudCanvas = _CanvasProbe();
    painterOf(HeadLockedHandCursorLayer).paint(hudCanvas, scene.eyeSize);
    expect(hudCanvas.centres, hasLength(3));
    expect(hudCanvas.centres.every((p) => (p - leftHit).distance < 1e-8), isTrue);
    expect(find.descendant(of: find.byType(HeadLockedHandCursorLayer),
      matching: find.byType(Texture)), findsNothing);

    // A changed pressure state must repaint even if position never changes.
    hub.handPointers.value = [HandPointer(handId: 1, eyePx: pointer.eyePx,
      hitWorld: pointer.hitWorld)];
    await tester.pump();
    final hoverCanvas = _CanvasProbe();
    painterOf(HeadLockedHandCursorLayer).paint(hoverCanvas, scene.eyeSize);
    expect(hoverCanvas.centres, hasLength(2));
    expect(hoverCanvas.centres.every((p) => (p - leftHit).distance < 1e-8), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
