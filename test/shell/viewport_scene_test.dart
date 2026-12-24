import 'dart:ui';
import 'package:vector_math/vector_math_64.dart' show Vector3;
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/shell/ray_caster.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/native_compositor.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/camera_geometry.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/viewport_calibration.dart';
import 'package:orion_vision/shell/scene.dart';

void main() {
  final c = ViewportCalibration.decode({
    'source': 'arcore-rear-upright',
    'epoch': '1',
    'revision': '1',
    'rotation': '1',
    'width': '1280',
    'height': '720',
    'xSlope': 1.1,
    'ySlope': 1.4,
    'xCenter': .62,
    'yCenter': .43,
  })!;
  SceneGeometry scene({bool stereo = true, ViewportCalibration? calibration}) =>
      SceneGeometry(
        eyeSize: const Size(1024, 945),
        viewer: ViewerProfile.g05,
        screen: const ScreenGeometry(
          sizeLogical: Size(2048, 945),
          pixelRatio: 1,
          xdpi: 347.406,
        ),
        stereo: stereo,
        cameraAspect: 16 / 9,
        cameraHfovDeg: 67.14,
        fillPassthrough: true,
        cameraCalibration: calibration,
      );

  test('camera focal covers both asymmetric extents or rejects cap', () {
    const bounds = <EyeRayBounds>[
      (left: -500, top: -400, right: 600, bottom: 400),
      (left: -700, top: -420, right: 400, bottom: 390),
    ];
    final f = c.coveringFocal(bounds, maximum: 3000, uvInset: 0)!;
    expect(f, closeTo(600 * 1.1 / (1 - .62), 1e-8));
    expect(c.coveringFocal(bounds, maximum: f - 1, uvInset: 0), isNull);
    expect(c.coveringFocal([], maximum: 3000), isNull);
    expect(c.coveringFocal([(left: -1, top: 1, right: 1, bottom: 2)], maximum: 3000), isNull);
    expect(c.coveringFocal(bounds, maximum: double.infinity), isNull);
    for (final b in bounds) {
      for (final x in [b.left, b.right]) {
        for (final y in [b.top, b.bottom]) {
          expect(c.xCenter + c.xSlope*x/f, inInclusiveRange(-1e-9, 1+1e-9));
          expect(c.yCenter + c.ySlope*y/f, inInclusiveRange(-1e-9, 1+1e-9));
        }
      }
    }
  });

  test('inactive MR candidate covers optical band and aligns camera, scene and rays', () {
    final natural = scene(calibration: c);
    expect(natural.tryCameraFrustum(maxScale: 1), isNull);
    expect(scene().tryCameraFrustum(maxScale: 10), isNull);
    expect(scene(stereo: false, calibration: c).tryCameraFrustum(maxScale: 10), isNull);
    final full = natural.tryCameraFrustum(maxScale: 10)!;
    expect(full.cameraFrustum, isTrue);
    expect(natural.cameraFrustum, isFalse);
    expect(full.tryCameraFrustum(maxScale: 10), isNull);
    expect(() => NativeCompositorClient.paramsFor(full, dpr: 1,
      nativeCamera: true, rollSign: 1, camLatencyMs: 0), throwsStateError);
    const pose = HeadPose(yaw: .3, pitch: -.2, roll: .1, timestampUs: 123,
      x: .1, y: .2, z: .3, positional: true);
    final head = Vector3(pose.x, pose.y, pose.z);
    const uv = Offset(.48, .57);
    final (tx, ty) = c.tangent(uv.dx, uv.dy)!;
    final world = SceneGeometry.headRotation(pose).transformed3(Vector3(tx*2, ty*2, 2))..add(head);
    for (final l in [true, false]) {
      expect(identical(full.warp(l), natural.warp(l)), isTrue);
      expect(full.viewEyeOffsetM(l), 0);
      expect(natural.viewEyeOffsetM(l), isNot(0));
      expect(full.gazeCursor(l), full.eye(l).axis);
      final b = full.band(l);
      for (var y = 0; y <= 8; y++) {
        for (var x = 0; x <= 8; x++) {
          final p = Offset(b.left + b.width*x/8, b.top + b.height*y/8);
          final src = full.warp(l)?.sourceFor(p) ?? p;
          final u = full.toCameraPoint(l, src);
          expect(u.dx, inInclusiveRange(0.0, 1.0));
          expect(u.dy, inInclusiveRange(0.0, 1.0));
        }
      }
      final camera = full.cameraPoint(l, uv);
      final hit = full.projectWorld(l, world, pose)!;
      expect((camera-hit).distance, lessThan(1e-7));
      expect((full.toCameraPoint(l, hit)-uv).distance, lessThan(1e-7));
    }
    final (origin, direction) = RayCaster.eyeRay(full, full.cameraPoint(true, uv), pose);
    expect((origin-head).length, lessThan(1e-9));
    expect((direction-(world-head).normalized()).length, lessThan(1e-8));
  });

  test(
    'two-eye camera mapping uses real off-center UV without changing placements',
    () {
      final old = scene();
      final s = scene(calibration: c);
      expect(s.focalPx, old.focalPx);
      final wire = NativeCompositorClient.paramsFor(
        s,
        dpr: 1,
        nativeCamera: true,
        rollSign: 1,
        camLatencyMs: 0,
      );
      for (final left in [true, false]) {
        final rect = s.cameraRect(left);
        final center = s
            .eye(left)
            .project(
              0,
              0,
              distanceM: SceneGeometry.roomDepthM,
              viewer: s.viewer,
            );
        final projected = s.cameraPoint(left, Offset(c.xCenter, c.yCenter));
        expect(projected.dx, closeTo(center.dx, 1e-8));
        expect(projected.dy, closeTo(center.dy, 1e-8));
        const marker = Offset(.22, .74);
        final round = s.toCameraPoint(left, s.cameraPoint(left, marker));
        expect(round.dx, closeTo(marker.dx, 1e-8));
        expect(round.dy, closeTo(marker.dy, 1e-8));
        expect(rect, isNot(old.cameraRect(left)));
        expect(s.headLocked(left, 8, -12), old.headLocked(left, 8, -12));
        expect(
          s.warp(left)!.uniforms(s.eyeSize),
          old.warp(left)!.uniforms(old.eyeSize),
        );
        final legacyRect = old.cameraRect(left);
        final map = (wire['eyes'] as List)[left ? 0 : 1] as Map;
        expect(map['camRect'][0], closeTo(legacyRect.left, .001));
        expect(map['camRect'][1], closeTo(legacyRect.top, .001));
        expect(map['camRect'][2], closeTo(legacyRect.width, .001));
        expect(map['camRect'][3], closeTo(legacyRect.height, .001));
      }
    },
  );

  test('only the accepted calibrated stereo scene acknowledges the epoch', () {
    Map<String, Object?> wire(SceneGeometry s, {int request = 1, int retiring = 0, bool native = true}) =>
        NativeCompositorClient.paramsFor(s, dpr: 1, nativeCamera: native,
          rollSign: 1, camLatencyMs: 0,
          requestedProjectionEpoch: request, retiringProjectionEpoch: retiring);
    expect(wire(scene())['projectionEpoch'], '1');
    expect(wire(scene()).containsKey('acceptedProjectionEpoch'), isFalse);
    expect(wire(scene(calibration: c))['acceptedProjectionEpoch'], '1');
    expect(wire(scene(calibration: c))['acceptedProjectionRevision'], c.revision.toString());
    expect(wire(scene()).containsKey('acceptedProjectionRevision'), isFalse);
    expect(wire(scene(calibration: c), retiring: 1).containsKey('acceptedProjectionRevision'), isFalse);
    expect(wire(scene(calibration: c), request: 2).containsKey('acceptedProjectionEpoch'), isFalse);
    expect(wire(scene(calibration: c), retiring: 1).containsKey('acceptedProjectionEpoch'), isFalse);
    expect(wire(scene(calibration: c), native: false).containsKey('acceptedProjectionEpoch'), isFalse);
    expect(wire(scene(stereo: false, calibration: c)).containsKey('acceptedProjectionEpoch'), isFalse);
  });

  test('calibration remains opt-in; flat preview is unaffected', () {
    final a = scene(stereo: false);
    final b = scene(stereo: false, calibration: c);
    expect(a.cameraRect(true), b.cameraRect(true));
    expect(a.focalPx, b.focalPx);
  });
  test(
    'CPU hand transform and rendered off-axis marker share one camera ray',
    () {
      final k = c.imageK;
      final viewK = CameraIntrinsics(
        fx: k.fx,
        fy: k.fy,
        cx: k.cx,
        cy: k.cy,
        width: c.width.toDouble(),
        height: c.height.toDouble(),
      );
      const cpuK = CameraIntrinsics(
        fx: 483,
        fy: 481,
        cx: 312,
        cy: 243,
        width: 640,
        height: 480,
      );
      const handImage = HandInputGeometry(
        modelW: 480,
        modelH: 480,
        padL: 16,
        padT: 51,
        scale: .7,
      );
      final sv = scene(calibration: c);
      for (final direction in <(double, double)>[
        (-.24, .17),
        (.0, .0),
        (.14, -.19),
      ]) {
        final (x, y) = direction;
        final mx =
            ((x * cpuK.fx + cpuK.cx) * handImage.scale + handImage.padL) /
            handImage.modelW;
        final my =
            ((y * cpuK.fy + cpuK.cy) * handImage.scale + handImage.padT) /
            handImage.modelH;
        final (u, v, _) = modelToView(mx, my, 0, handImage, cpuK, viewK);
        final point = Offset(u, v);
        final recoveredRay = viewK.rayCam(point);
        expect(recoveredRay.x, closeTo(x, 1e-9));
        expect(recoveredRay.y, closeTo(y, 1e-9));
        for (final left in [true, false]) {
          final fromCamera = sv.cameraPoint(left, point);
          final projected = sv
              .eye(left)
              .project(
                x,
                -y,
                distanceM: SceneGeometry.roomDepthM,
                viewer: sv.viewer,
              );
          expect(fromCamera.dx, closeTo(projected.dx, 1e-8));
          expect(fromCamera.dy, closeTo(projected.dy, 1e-8));
        }
      }
    },
  );
}
