import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/native_compositor.dart';
import 'package:orion_vision/core/head_tracker.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

/// The native compositor's math against the shell's own projection.
/// The compositor turns the picture Flutter
/// drew at rotation T to the rotation now: for a screen px now it samples
/// the px where the same world direction was at T. This test computes that
/// px with the shell's projection (HeadTracker.poseFromSensor,
/// SceneGeometry.projectWorld) and writes the cases to
/// android/app/src/test/resources/compositor_fixture.json; the JVM test
/// PoseMathTest runs the Kotlin port (PoseMath) on the same cases.

/// SensorManager.getRotationMatrixFromVector for the unit quaternion (x, y, z, w).
List<double> sensorMatrix(double q1, double q2, double q3, double q0) {
  final sq1 = 2 * q1 * q1, sq2 = 2 * q2 * q2, sq3 = 2 * q3 * q3;
  final q1q2 = 2 * q1 * q2, q3q0 = 2 * q3 * q0, q1q3 = 2 * q1 * q3, q2q0 = 2 * q2 * q0, q2q3 = 2 * q2 * q3, q1q0 = 2 * q1 * q0;
  return [1 - sq2 - sq3, q1q2 - q3q0, q1q3 + q2q0, q1q2 + q3q0, 1 - sq1 - sq3, q2q3 - q1q0, q1q3 - q2q0, q2q3 + q1q0, 1 - sq1 - sq2];
}

/// A quaternion for a phone in landscape (ROTATION_90) in a headset,
/// looking [yaw] around, [pitch] up, [roll] tilted: built from the sensor's
/// device axes, then perturbed.
List<double> headsetQuat(math.Random r) {
  double rnd(double a) => (r.nextDouble() * 2 - 1) * a;
  return headsetQuatAt(rnd(math.pi), rnd(0.9), rnd(0.4));
}

List<double> headsetQuatAt(double yaw, double pitch, double roll) {
  // Device in the headset: screen faces the wearer, device +X up, -Z forward.
  // World: x east, y north, z up. Head forward f = (sin yaw cos p, cos yaw cos p, sin p).
  final f = Vector3(math.sin(yaw) * math.cos(pitch), math.cos(yaw) * math.cos(pitch), math.sin(pitch));
  final upW = Vector3(0, 0, 1);
  var right = f.cross(upW)..normalize();
  var up = right.cross(f)..normalize();
  // Roll about forward.
  final c = math.cos(roll), s = math.sin(roll);
  final r2 = right * c - up * s;
  final u2 = right * s + up * c;
  right = r2;
  up = u2;
  // Device axes in world: X = up, Y = -right (landscape, ROTATION_90), Z = -forward.
  final x = up, y = -right, z = -f;
  // Rotation matrix with columns X, Y, Z (device to world), to a quaternion.
  final m00 = x.x, m01 = y.x, m02 = z.x, m10 = x.y, m11 = y.y, m12 = z.y, m20 = x.z, m21 = y.z, m22 = z.z;
  final tr = m00 + m11 + m22;
  double qw, qx, qy, qz;
  if (tr > 0) {
    final S = math.sqrt(tr + 1.0) * 2;
    qw = 0.25 * S;
    qx = (m21 - m12) / S;
    qy = (m02 - m20) / S;
    qz = (m10 - m01) / S;
  } else if (m00 > m11 && m00 > m22) {
    final S = math.sqrt(1.0 + m00 - m11 - m22) * 2;
    qw = (m21 - m12) / S;
    qx = 0.25 * S;
    qy = (m01 + m10) / S;
    qz = (m02 + m20) / S;
  } else if (m11 > m22) {
    final S = math.sqrt(1.0 + m11 - m00 - m22) * 2;
    qw = (m02 - m20) / S;
    qx = (m01 + m10) / S;
    qy = 0.25 * S;
    qz = (m12 + m21) / S;
  } else {
    final S = math.sqrt(1.0 + m22 - m00 - m11) * 2;
    qw = (m10 - m01) / S;
    qx = (m02 + m20) / S;
    qy = (m12 + m21) / S;
    qz = 0.25 * S;
  }
  return [qx, qy, qz, qw];
}

HeadPose poseOf(List<double> m, int rot, double rollSign) {
  final (y, p, r) = HeadTracker.poseFromSensor(m, displayRotation: rot, rollSign: rollSign);
  return HeadPose(yaw: y, pitch: p, roll: r, timestampUs: 0);
}

void main() {
  final scene = SceneGeometry(
    eyeSize: const Size(441, 411),
    viewer: ViewerProfile.g05,
    screen: ScreenGeometry.s22Ultra,
    stereo: true,
    cameraAspect: 16 / 9,
    cameraHfovDeg: 72.3,
    fillPassthrough: false,
  );

  test('the compositor samples where the shell drew the same world direction', () {
    final r = math.Random(7);
    final cases = <Map<String, Object?>>[];
    for (var k = 0; k < 24; k++) {
      final rot = k % 4 == 3 ? 3 : 1;
      final rollSign = k % 5 == 4 ? -1.0 : 1.0;
      final qT = headsetQuat(r);
      // Now: a turn of up to about 10 degrees from T.
      final qN = [for (var i = 0; i < 4; i++) qT[i] + (r.nextDouble() * 2 - 1) * 0.08];
      final n = math.sqrt(qN.fold<double>(0, (a, v) => a + v * v));
      for (var i = 0; i < 4; i++) {
        qN[i] /= n;
      }
      final mT = sensorMatrix(qT[0], qT[1], qT[2], qT[3]);
      final mN = sensorMatrix(qN[0], qN[1], qN[2], qN[3]);
      final poseT = poseOf(mT, rot, rollSign);
      final poseN = poseOf(mN, rot, rollSign);
      final isLeft = k.isEven;
      final e = scene.eye(isLeft);
      final f = scene.focalPx;
      final hN = SceneGeometry.headRotation(poseN);
      final points = <List<double>>[];
      for (final p in [const Offset(220, 205), const Offset(60, 80), const Offset(400, 360), Offset(e.axis.dx, e.axis.dy)]) {
        // The world direction seen at p now, far away (the eye offset vanishes).
        final dir = Vector3((p.dx - e.axis.dx) / f, -(p.dy - e.axis.dy) / f, 1)..normalize();
        final world = hN.transformed3(dir)..scale(1e5);
        final at = scene.projectWorld(isLeft, world, poseT);
        if (at == null) continue;
        points.add([p.dx, p.dy, at.dx, at.dy]);
      }
      expect(points, isNotEmpty);
      cases.add({
        'quatT': qT,
        'quatNow': qN,
        'mT': mT,
        'mNow': mN,
        'displayRotation': rot,
        'rollSign': rollSign,
        'axis': [e.axis.dx, e.axis.dy],
        'focal': f,
        'points': points,
      });
    }
    // The fixture for the Kotlin port.
    final out = File('android/app/src/test/resources/compositor_fixture.json');
    out.parent.createSync(recursive: true);
    out.writeAsStringSync(const JsonEncoder.withIndent(' ').convert({'about': 'written by test/spatial/compositor_math_test.dart', 'cases': cases}));
    expect(cases.length, 24);
  });

  test('a turn of the head between T and now moves the sample by that angle', () {
    // Yaw only: the sample moves sideways by focal * tan(turn) at the axis.
    final q0 = headsetQuatAt(0.3, 0.1, 0);
    final m0 = sensorMatrix(q0[0], q0[1], q0[2], q0[3]);
    final pose0 = poseOf(m0, 1, 1);
    expect(pose0.pitch, closeTo(0.1, 1e-6));
    expect(pose0.roll, closeTo(0, 1e-6));
    final turned = HeadPose(yaw: pose0.yaw + 0.05, pitch: pose0.pitch, roll: pose0.roll, timestampUs: 0);
    final e = scene.eye(true);
    final hN = SceneGeometry.headRotation(turned);
    final world = hN.transformed3(Vector3(0, 0, 1))..scale(1e5);
    final at = scene.projectWorld(true, world, pose0)!;
    // A world direction that is straight ahead after a turn to the right
    // was to the right of the axis before it.
    expect(at.dx - e.axis.dx, greaterThan(scene.focalPx * math.tan(0.05) * 0.9));
    expect(at.dx - e.axis.dx, lessThan(scene.focalPx * math.tan(0.05) * 1.1));
  });

  test('the pose strip carries the sensor time and is refused without its magic', () {
    const us = 1794873471804123 % (1 << 48);
    final marked = PoseStrip.frameSeq(0x80004D, virtualEnvironment: true);
    final ordinary = PoseStrip.frameSeq(0x80004D, virtualEnvironment: false);
    expect(marked, 0x80004D);
    expect(ordinary, 77);
    expect(PoseStrip.codes(us, marked).last, marked);
    final codes = PoseStrip.codes(us, 77);
    expect(codes[0], PoseStrip.magic);
    expect(PoseStrip.decode(codes), us);
    expect(PoseStrip.decode([0x123456, codes[1], codes[2]]), isNull);
    for (final c in codes) {
      expect(c, inInclusiveRange(0, 0xFFFFFF));
    }
  });

  test('the compositor parameters: both eyes, the lens, the camera rect', () {
    final p = NativeCompositorClient.paramsFor(scene, dpr: 2.625, nativeCamera: true, rollSign: 1, camLatencyMs: 60);
    expect(p['environmentMode'], 'camera');
    for (final mode in ['camera', 'home', 'beach', 'invalid']) {
      final sent = NativeCompositorClient.paramsFor(
        scene, dpr: 2.625, nativeCamera: true, rollSign: 1, camLatencyMs: 60,
        environmentMode: mode,
      );
      expect(sent['environmentMode'], mode == 'invalid' ? 'camera' : mode);
      expect(sent['nativeCamera'], isTrue, reason: 'Tracking camera remains active');
      expect(sent['eyes'], p['eyes'], reason: 'Environment must not alter optical geometry');
    }
    final eyes = p['eyes'] as List;
    expect(eyes, hasLength(2));
    final left = eyes[0] as Map;
    expect((left['camRect'] as List), hasLength(4));
    expect(left['lens'], anyOf(isNull, hasLength(10)));
    expect(p['eyeW'], 441);
    expect(p['eyeH'], 411);
  });
}
