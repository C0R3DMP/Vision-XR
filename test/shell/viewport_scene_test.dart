import 'dart:ui';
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
