import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/one_euro.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/ray_caster.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'synthetic_hand.dart';

const _deg = math.pi / 180;

SceneGeometry _scene({bool stereo = true}) => SceneGeometry(
      eyeSize: const Size(441, 411),
      viewer: ViewerProfile.g10,
      screen: ScreenGeometry.s22Ultra,
      stereo: stereo,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 75,
      fillPassthrough: true,
    );

WorldPlane _plane(double yawDeg, {double pitchDeg = 0, double d = 1.2}) =>
    WorldPlane.fromAnchor('w', (yaw: yawDeg * _deg, pitch: pitchDeg * _deg, distanceM: d), 0.5, 0.3);

void main() {
  group('rays and window planes', () {
    test('a ray from the head through a window point meets it there, at yaw 0, 25 and 45', () {
      for (final yaw in [0.0, 25.0, 45.0]) {
        final plane = _plane(yaw, pitchDeg: 5);
        for (final (u, v) in [(0.5, 0.5), (0.1, 0.2), (0.9, 0.85)]) {
          final p = plane.pointAt((u - 0.5) * plane.widthM, (0.5 - v) * plane.heightM);
          final hit = plane.intersect(Vector3.zero(), p.normalized())!;
          expect(hit.contentPoint.dx, closeTo(u, 1e-9), reason: 'yaw $yaw');
          expect(hit.contentPoint.dy, closeTo(v, 1e-9));
          expect(hit.distance, closeTo(p.length, 1e-9));
          expect(hit.inContent, isTrue);
        }
      }
    });

    test('a window point projected into the left eye and cast back from that px lands on the same point (yaw 0, 25, 45, head moved)', () {
      final scene = _scene();
      for (final (wYaw, hYaw, hPitch) in [(0.0, 0.0, 0.0), (25.0, 10.0, 3.0), (45.0, 30.0, -6.0), (-30.0, -25.0, 8.0)]) {
        final plane = _plane(wYaw, pitchDeg: 4);
        final pose = HeadPose(yaw: hYaw * _deg, pitch: hPitch * _deg, roll: 0.03, timestampUs: 0);
        final reg = RegionRegistry()..drawnPose = pose;
        for (final (u, v) in [(0.5, 0.5), (0.2, 0.3), (0.8, 0.7)]) {
          final p = plane.pointAt((u - 0.5) * plane.widthM, (0.5 - v) * plane.heightM);
          final px = RayCaster.toEye(scene, reg, p);
          final (o, d) = RayCaster.eyeRay(scene, px, pose);
          final back = plane.intersect(o, d)!;
          expect(back.contentPoint.dx, closeTo(u, 1e-6), reason: 'window $wYaw head $hYaw');
          expect(back.contentPoint.dy, closeTo(v, 1e-6));
        }
      }
    });

    test('a head moved 20 cm sideways sees the window point along a different ray that still meets it', () {
      final plane = _plane(25);
      final head = Vector3(0.2, 0, 0);
      final p = plane.pointAt(0.1, -0.05);
      final hit = plane.intersect(head, p - head)!;
      expect(hit.lx, closeTo(0.1, 1e-9));
      expect(hit.ly, closeTo(-0.05, 1e-9));
    });

    test('the cast picks the window drawn on top among those met, then the chrome box, then empty space', () {
      final scene = _scene();
      final reg = RegionRegistry();
      reg.planes['back'] = WorldPlane.fromAnchor('back', (yaw: 0, pitch: 0, distanceM: 1.6), 0.8, 0.5, order: 1);
      reg.planes['front'] = WorldPlane.fromAnchor('front', (yaw: 0, pitch: 0, distanceM: 1.2), 0.3, 0.2, order: 2, marginBottomM: 0.06);
      expect(RayCaster.cast(Vector3.zero(), Vector3(0, 0, 1), reg, scene).windowId, 'front');
      // Below the front window's content, in its bar room: the back window's
      // content is met there, and content beats a chrome box.
      final below = Vector3(0, -0.13, 1.2).normalized();
      expect(RayCaster.cast(Vector3.zero(), below, reg, scene).windowId, 'back');
      expect(RayCaster.cast(Vector3.zero(), Vector3(0, 1, 0.2), reg, scene).windowId, isNull);
    });

    test('a held window moved by the ray keeps its distance and puts the grabbed point on the ray', () {
      for (final (lx, ly) in [(0.0, 0.0), (0.1, -0.2), (-0.2, 0.1)]) {
        final target = directionOfAngles(40 * _deg, 12 * _deg);
        final (yaw, pitch) = anchorForGrab(target, lx, ly, 1.3);
        final plane = WorldPlane.fromAnchor('w', (yaw: yaw, pitch: pitch, distanceM: 1.3), 0.5, 0.3);
        final g = plane.pointAt(lx, ly);
        expect(angleBetween(g, target), lessThan(1e-9));
        expect(plane.centre.length, closeTo(1.3, 1e-9));
      }
    });

    test('rayAtRadius meets the sphere ahead of an origin inside it', () {
      final p = rayAtRadius(Vector3(-0.032, 0, 0), Vector3(0.3, 0.1, 1), 1.25)!;
      expect(p.length, closeTo(1.25, 1e-9));
    });
  });

  group('the head rotation', () {
    test('matches the scene drawing for any pose', () {
      final rng = math.Random(3);
      for (var i = 0; i < 20; i++) {
        final pose = HeadPose(yaw: rng.nextDouble() * 3 - 1.5, pitch: rng.nextDouble() - 0.5, roll: rng.nextDouble() * 0.6 - 0.3, timestampUs: 0);
        final a = headRotation3(pose);
        final b = SceneGeometry.headRotation(pose);
        final v = Vector3(rng.nextDouble(), rng.nextDouble(), rng.nextDouble());
        final ra = a.transformed(v), rb = b.transformed3(v.clone());
        expect((ra - rb).length, lessThan(1e-12));
      }
    });

    test('looking up at a window placed above draws it at the centre (the pitch sign)', () {
      final scene = _scene(stereo: false);
      final c = SceneGeometry.directionOf3(0, 0.3)..scale(1.2);
      final px = scene.projectWorld(true, c, const HeadPose(yaw: 0, pitch: 0.3, roll: 0, timestampUs: 0))!;
      expect(px.dx, closeTo(scene.left.axis.dx, 1e-6));
      expect(px.dy, closeTo(scene.left.axis.dy, 1e-6));
    });

    test('a clockwise roll lifts what is to the right (the roll sign)', () {
      final scene = _scene(stereo: false);
      final right = SceneGeometry.directionOf3(0.2, 0)..scale(1.2);
      final px = scene.projectWorld(true, right, const HeadPose(yaw: 0, pitch: 0, roll: 0.2, timestampUs: 0))!;
      expect(px.dy, lessThan(scene.left.axis.dy - 5));
    });
  });

  group('the camera and the hand in 3D', () {
    const k = CameraIntrinsics(fx: 417.0, fy: 417.0, cx: 320, cy: 180, width: 640, height: 360);

    test('intrinsics from a field of view, ray and projection round trip', () {
      final f = CameraIntrinsics.fromHfov(75, 640, 360);
      expect(f.hfovDeg, closeTo(75, 1e-9));
      final n = f.project(f.rayCam(const Offset(0.2, 0.7)) * 0.6);
      expect(n.dx, closeTo(0.2, 1e-12));
      expect(n.dy, closeTo(0.7, 1e-12));
      final s = f.scaledTo(1280, 720);
      expect(s.hfovDeg, closeTo(75, 1e-9));
    });

    test('hand depth from its landmarks within 10 percent at 0.3, 0.45 and 0.6 m, with noise', () {
      final b = TrackBuilder(k: k, imageNoisePx: 1.0, worldNoiseM: 0.002, seed: 11);
      final results = <String>[];
      for (final depth in [0.30, 0.45, 0.60]) {
        for (final yaw in [-15.0, 0.0, 20.0]) {
          final target = directionOfAngles(yaw * _deg, -8 * _deg) * 1.2;
          final pinchHead = b.aimPoint(target, depth, HeadPose.zero);
          final truth = b.handDepth(pinchHead: pinchHead, pinch: 0);
          final h = b.hand(pinchHead: pinchHead, pinch: 0);
          final t = HandSolve.translation(h.world!, h.image, k)!;
          final size = HandSolve.depthFromSize(h.image, k, world: h.world)!;
          final palm = b.palmDepth(pinchHead: pinchHead, pinch: 0);
          final eLs = (t.z - truth).abs() / truth;
          final eSize = (size - palm).abs() / palm;
          results.add('${depth}m yaw $yaw: least squares ${(eLs * 100).toStringAsFixed(1)}%, size ${(eSize * 100).toStringAsFixed(1)}%');
          expect(eLs, lessThan(0.10), reason: 'least squares at $depth m, yaw $yaw');
          expect(eSize, lessThan(0.10), reason: 'size at $depth m, yaw $yaw');
        }
      }
      // ignore: avoid_print
      print('hand depth error:\n  ${results.join('\n  ')}');
    });

    test('a hand 10 percent bigger than the average reads 10 percent nearer, and the hand scale corrects it', () {
      final b = TrackBuilder(k: k, handScale: 1.1);
      final pinchHead = b.aimPoint(Vector3(0, -0.1, 1.2), 0.45, HeadPose.zero);
      final truth = b.handDepth(pinchHead: pinchHead, pinch: 0);
      final h = b.hand(pinchHead: pinchHead, pinch: 0);
      final raw = HandSolve.translation(h.world!, h.image, k)!;
      expect(raw.z / truth, closeTo(1 / 1.1, 0.01));
      final scaled = HandSolve.translation(h.world!, h.image, k, scale: 1.1)!;
      expect(scaled.z / truth, closeTo(1, 0.01));
    });
  });

  group('filters and the replay format', () {
    test('the one euro filter steadies a still signal and follows a moving one', () {
      final rng = math.Random(5);
      final f = OneEuro(minCutoff: 1.4, beta: 0.035);
      var sumRaw = 0.0, sumOut = 0.0;
      for (var i = 0; i < 300; i++) {
        final noise = (rng.nextDouble() - 0.5) * 0.6;
        final out = f.filter(10 + noise, i * 33333);
        if (i > 30) {
          sumRaw += noise * noise;
          sumOut += (out - 10) * (out - 10);
        }
      }
      expect(math.sqrt(sumOut / 269), lessThan(math.sqrt(sumRaw / 269) * 0.5));
      // A 60 degree per second sweep: the lag stays under 2 degrees.
      final g = OneEuro(minCutoff: 1.4, beta: 0.035);
      var lag = 0.0;
      for (var i = 0; i < 60; i++) {
        final x = i * 2.0;
        lag = x - g.filter(x, i * 33333);
      }
      expect(lag, lessThan(2.0));
    });

    test('a frame written to the replay format reads back the same', () {
      const k = CameraIntrinsics(fx: 417, fy: 417, cx: 320, cy: 180, width: 640, height: 360);
      final b = TrackBuilder(k: k);
      b.hold(Vector3(0, 0, 1.2), 100);
      final f = b.frames.first;
      final line = '{"type":"header","format":"orion-hands-replay","version":1}\n${jsonEncode(f.toJson())}\n';
      final r = HandReplay.parse(line);
      expect(r.header['format'], 'orion-hands-replay');
      expect(r.frames, hasLength(1));
      final g = r.frames.single;
      expect(g.captureUs, f.captureUs);
      expect(g.hands.single.image[8].dx, closeTo(f.hands.single.image[8].dx, 1e-5));
      expect(g.hands.single.world![4].z, closeTo(f.hands.single.world![4].z, 1e-5));
      expect(g.intrinsics!.fx, 417);
      expect(g.head!.yaw, 0);
    });
  });
}

