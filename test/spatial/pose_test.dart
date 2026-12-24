import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/widgets.dart' show MatrixUtils, SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart' show headRotation3;
import 'package:orion_vision/core/head_tracker.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/spatial.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/ray_caster.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';
import 'package:vector_math/vector_math_64.dart' show Matrix3, Vector3;

/// 6DoF: windows at real places in the room, drawn per eye from a head that
/// moves. My test: walk to a window and it grows,
/// walk around it and it is seen from the side, turn away and it stays.
SceneGeometry _stereo() => SceneGeometry(
      eyeSize: const Size(441, 411),
      viewer: ViewerProfile.g05,
      screen: ScreenGeometry.s22Ultra,
      stereo: true,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 72.3,
      fillPassthrough: false,
    );

WindowState _window({AnchorMode mode = AnchorMode.world, WindowAnchor? anchor, double widthM = 0.8}) => WindowState(
      spec: const WindowSpec(id: 'w', title: 'w', kind: WindowKind.widget, texturePx: Size(800, 500)),
      anchor: anchor ?? const WindowAnchor(yaw: 0, pitch: 0, distanceM: 2),
      widthM: widthM,
      focused: true,
      zOrder: 0,
      ready: true,
      anchorMode: mode,
    );

HeadPose _pose({double yaw = 0, double pitch = 0, double roll = 0, double x = 0, double y = 0, double z = 0}) =>
    HeadPose(yaw: yaw, pitch: pitch, roll: roll, timestampUs: 0, x: x, y: y, z: z, positional: true);

double _width(WindowQuad q) => (q.topRight - q.topLeft).distance;

void _sameQuad(WindowQuad? a, WindowQuad? b, {double tol = 1e-6}) {
  expect(a, isNotNull);
  expect(b, isNotNull);
  for (var i = 0; i < 4; i++) {
    expect((a!.corners[i] - b!.corners[i]).distance, lessThan(tol), reason: 'corner $i: ${a.corners[i]} vs ${b.corners[i]}');
  }
}

/// ARCore's display oriented pose, column major: the camera turned [yaw]
/// to the right (about ARCore's y) at [p] in ARCore's world (z backward).
List<double> _arPose({double yaw = 0, double pitch = 0, Vector3? p}) {
  // ARCore: camera looks along its -z. A turn to the right is a negative
  // rotation about +y; looking up a positive rotation about +x.
  final cy = math.cos(-yaw), sy = math.sin(-yaw);
  final ry = Matrix3(cy, 0, -sy, 0, 1, 0, sy, 0, cy);
  final cp = math.cos(pitch), sp = math.sin(pitch);
  final rx = Matrix3(1, 0, 0, 0, cp, sp, 0, -sp, cp);
  final r = ry * rx;
  final t = p ?? Vector3.zero();
  return [
    r.entry(0, 0), r.entry(1, 0), r.entry(2, 0), 0,
    r.entry(0, 1), r.entry(1, 1), r.entry(2, 1), 0,
    r.entry(0, 2), r.entry(1, 2), r.entry(2, 2), 0,
    t.x, t.y, t.z, 1,
  ];
}

ArFrame _ar(int tMs, {double yaw = 0, double pitch = 0, Vector3? p, bool tracking = true, String? failure}) => ArFrame(
      tracking: tracking ? 'tracking' : 'paused',
      timestampUs: tMs * 1000,
      pose: tracking ? _arPose(yaw: yaw, pitch: pitch, p: p) : null,
      failure: failure,
    );

void main() {
  group('frames and rotations', () {
    test('the three head rotations agree and angles come back', () {
      for (final (yaw, pitch, roll) in [(0.3, -0.2, 0.1), (-2.0, 0.6, -0.4), (3.0, 0.0, 0.25)]) {
        final p = _pose(yaw: yaw, pitch: pitch, roll: roll);
        final a = headRotation(p);
        final b = headRotation3(p);
        final c = SceneGeometry.headRotation(p).getRotation();
        for (var i = 0; i < 9; i++) {
          expect(a.storage[i], closeTo(b.storage[i], 1e-12));
          expect(a.storage[i], closeTo(c.storage[i], 1e-12));
        }
        final (y2, p2, r2) = anglesOfRotation(a);
        expect(y2, closeTo(yaw, 1e-9));
        expect(p2, closeTo(pitch, 1e-9));
        expect(r2, closeTo(roll, 1e-9));
      }
    });

    test('a frame and its inverse cancel', () {
      final f = RigidFrame.ofHead(_pose(yaw: 0.7, pitch: 0.2, roll: -0.1, x: 1, y: 0.2, z: -3));
      final p = Vector3(0.3, -1, 2);
      final back = f.inverse().apply(f.apply(p));
      expect((back - p).length, lessThan(1e-12));
      expect((f * f.inverse()).isIdentity, isTrue);
      expect(RigidFrame.fromList(f.toList())!.apply(p), f.apply(p));
    });
  });

  group('World windows stay at their place in the room', () {
    final scene = _stereo();
    final w = _window();

    test('walking toward the window makes it bigger, like a real thing', () {
      final widths = <double>[];
      for (final z in [0.0, 0.5, 1.0, 1.5]) {
        final q = scene.windowQuad(true, w, _pose(z: z))!;
        widths.add(_width(q));
      }
      // 2 m, 1.5 m, 1 m, 0.5 m away: the width goes as one over the distance.
      for (var i = 1; i < widths.length; i++) {
        expect(widths[i], greaterThan(widths[i - 1]));
      }
      expect(widths[3] / widths[0], closeTo(4, 0.25));
      // True scale: 0.8 m at 2 m is 2 atan(0.2) wide.
      final px = 2 * scene.focalPx * 0.2;
      expect(widths[0], closeTo(px, px * 0.05));
    });

    test('walking around it shows it from the side', () {
      // 1.5 m to the right, then turned back to look at it.
      final yaw = -math.atan2(1.5, 2);
      final q = scene.windowQuad(true, w, _pose(x: 1.5, yaw: yaw))!;
      final left = (q.bottomLeft - q.topLeft).distance;
      final right = (q.bottomRight - q.topRight).distance;
      // The near (right) edge is taller than the far (left) one.
      expect(right, greaterThan(left * 1.15));
      // And it is in view, near the middle.
      final c = q.bounds.center;
      expect((c.dx - scene.left.axis.dx).abs(), lessThan(80));
    });

    test('turning around leaves it behind; it does not follow', () {
      expect(scene.windowQuad(true, w, _pose(yaw: math.pi)), isNull);
      // Walked 1 m to the left: the window is where it was, so it is now to the right.
      final q = scene.windowQuad(true, w, _pose(x: -1))!;
      expect(q.bounds.center.dx, greaterThan(scene.left.axis.dx + 50));
    });

    test('the two eyes see it with the parallax of its true distance', () {
      final near = _pose(z: 1.5);
      final l = scene.windowQuad(true, w, near)!.bounds.center.dx - scene.left.axis.dx;
      final r = scene.windowQuad(false, w, near)!.bounds.center.dx - scene.right.axis.dx;
      // Each eye is half the lens distance off centre: the disparity is
      // interLens / distance in tan units.
      expect(l - r, closeTo(scene.viewer.interLensM / 0.5 * scene.focalPx, 1));
    });
  });

  group('Follow and Screen', () {
    final scene = _stereo();

    test('Follow keeps its direction and distance as the wearer walks', () {
      final w = _window(mode: AnchorMode.follow);
      _sameQuad(scene.windowQuad(true, w, _pose()), scene.windowQuad(true, w, _pose(x: 2, y: 0.1, z: -1)));
      // Turning still leaves it behind (fixed in direction).
      expect(scene.windowQuad(true, w, _pose(yaw: math.pi)), isNull);
    });

    test('Screen stays in the view when the wearer turns and walks', () {
      final w = _window(mode: AnchorMode.screen, anchor: const WindowAnchor(yaw: 0.2, pitch: -0.1, distanceM: 1.2));
      final a = scene.windowQuad(true, w, _pose());
      _sameQuad(a, scene.windowQuad(true, w, _pose(yaw: 2.5, pitch: 0.4, roll: 0.2, x: 3, z: 1)), tol: 1e-6);
    });

    test('switching modes keeps the window where it is on screen', () {
      final pose = _pose(yaw: 0.6, pitch: -0.15, roll: 0.12, x: 0.7, y: -0.1, z: 1.3);
      final base = _window(anchor: WindowAnchor(yaw: 0.4, pitch: 0.1, distanceM: 1.6, frame: RigidFrame.translation(0.2, 0, 0.5)));
      final seen = scene.windowQuad(true, base, pose);
      for (final from in AnchorMode.values) {
        for (final to in AnchorMode.values) {
          // The window in [from], placed so it is where [base] is now.
          final f = storedFrameFor(from, worldFrameOf(AnchorMode.world, base.anchor.frame, pose), pose);
          final a = base.copyWith(anchorMode: from, anchor: base.anchor.copyWith(frame: f));
          _sameQuad(scene.windowQuad(true, a, pose), seen);
          final world = worldFrameOf(from, a.anchor.frame, pose);
          final b = a.copyWith(anchorMode: to, anchor: a.anchor.copyWith(frame: storedFrameFor(to, world, pose)));
          _sameQuad(scene.windowQuad(true, b, pose), seen);
          _sameQuad(scene.windowQuad(false, b, pose), scene.windowQuad(false, base, pose));
        }
      }
    });
  });

  group('the window manager places around the head', () {
    test('a window opened after walking is in front of the wearer and stays there', () async {
      final hub = InputHub();
      final wm = WindowManagerImpl(input: hub, currentGaze: () => (hub.head.value.yaw, hub.head.value.pitch));
      hub.head.value = _pose(x: 1, z: 2);
      await wm.open(WindowSpec(id: 'a', title: 'a', kind: WindowKind.widget, content: (_) => const SizedBox()));
      final scene = _stereo();
      final here = scene.windowQuad(true, wm.byId('a')!, hub.head.value)!;
      final there = scene.windowQuad(false, wm.byId('a')!, hub.head.value)!;
      // Straight ahead: the eyes' offsets from their axes are equal and opposite.
      expect((here.bounds.center.dx - scene.left.axis.dx) + (there.bounds.center.dx - scene.right.axis.dx), closeTo(0, 1e-6));
      // Walk 0.6 m toward it: bigger, and its distance from the head is 0.6 m less.
      hub.head.value = _pose(x: 1, z: 2.6);
      final nearer = scene.windowQuad(true, wm.byId('a')!, hub.head.value)!;
      expect(_width(nearer), greaterThan(_width(here) * 1.8));
      expect(wm.anchorFromHead('a')!.distanceM, closeTo(0.6, 1e-9));
    });

    test('switching mode through the manager does not move the window, and Screen then turns with the head', () async {
      final hub = InputHub();
      final wm = WindowManagerImpl(input: hub, currentGaze: () => (hub.head.value.yaw, hub.head.value.pitch));
      await wm.open(WindowSpec(id: 'a', title: 'a', kind: WindowKind.widget, content: (_) => const SizedBox()));
      final scene = _stereo();
      final pose = _pose(yaw: 0.3, x: 0.5, z: 0.4);
      hub.head.value = pose;
      final before = scene.windowQuad(true, wm.byId('a')!, pose);
      wm.setAnchorMode('a', AnchorMode.screen);
      _sameQuad(scene.windowQuad(true, wm.byId('a')!, pose), before);
      final turned = _pose(yaw: 2.0, x: -1, z: 3);
      _sameQuad(scene.windowQuad(true, wm.byId('a')!, turned), before);
      // Back to World where it is now: it stays at that place.
      hub.head.value = turned;
      wm.setAnchorMode('a', AnchorMode.world);
      _sameQuad(scene.windowQuad(true, wm.byId('a')!, turned), before);
      expect(scene.windowQuad(true, wm.byId('a')!, _pose(yaw: 2.0 + math.pi, x: -1, z: 3)), isNull);
    });
  });

  group('rays from a moved head', () {
    test('the sight ray from the head through the window centre meets it there', () {
      final scene = _stereo();
      final r = RegionRegistry()..drawnPose = _pose(x: 0.8, z: 1.0, yaw: -0.3);
      final w = _window();
      RayCaster.recordWindow(r, w, 1);
      final px = scene.projectWorld(true, Vector3(0, 0, 2), r.drawnPose)!;
      final (o, d) = RayCaster.eyeRay(scene, px, r.drawnPose);
      final hit = RayCaster.cast(o, d, r, scene);
      expect(hit.windowId, 'w');
      expect(hit.hit!.lx.abs(), lessThan(0.02));
      expect((hit.eyePx - px).distance, lessThan(0.5));
    });
  });

  group('ARCore poses', () {
    test('axes: a turn to the right is positive yaw, forward is +z', () {
      final (r, p) = arCameraToWorld(_arPose(yaw: math.pi / 2, p: Vector3(0, 0, -1)));
      final (yaw, pitch, roll) = anglesOfRotation(r);
      expect(yaw, closeTo(math.pi / 2, 1e-9));
      expect(pitch, closeTo(0, 1e-9));
      expect(roll, closeTo(0, 1e-9));
      expect(p.z, closeTo(1, 1e-12));
      final (r2, _) = arCameraToWorld(_arPose(pitch: 0.3));
      expect(anglesOfRotation(r2).$2, closeTo(0.3, 1e-9));
    });

    test('tracking starts where the rotation-only pose was, then walks in metres', () {
      final a = ArPoseAligner();
      final start = HeadPose(yaw: 0.5, pitch: 0, roll: 0, timestampUs: 0, x: 0.2, z: 0.1);
      final p0 = a.convert(_ar(0, yaw: 1.4, p: Vector3(3, 0, 4)), start)!;
      expect(p0.yaw, closeTo(0.5, 1e-9));
      expect(p0.x, closeTo(0.2, 1e-9));
      expect(p0.z, closeTo(0.1, 1e-9));
      // One metre forward in ARCore along the camera's view.
      final fwd = Vector3(math.sin(1.4), 0, -math.cos(1.4));
      final p1 = a.convert(_ar(33, yaw: 1.4, p: Vector3(3, 0, 4) + fwd), start)!;
      expect(p1.x - p0.x, closeTo(math.sin(0.5), 1e-9));
      expect(p1.z - p0.z, closeTo(math.cos(0.5), 1e-9));
      expect(p1.positional, isTrue);
    });

    test('the camera mount is taken off: turning in place keeps the head still', () {
      final mount = Vector3(-0.044, 0.02, 0.08);
      final a = ArPoseAligner(mount: mount);
      // The camera swings around the head centre as the wearer turns.
      HeadPose? first;
      for (final yaw in [0.0, 0.5, 1.0]) {
        final (rOurs, _) = arCameraToWorld(_arPose(yaw: yaw));
        final camOurs = rOurs.transformed(mount);
        final camAr = Vector3(camOurs.x, camOurs.y, -camOurs.z);
        final p = a.convert(_ar(0, yaw: yaw, p: camAr), HeadPose.zero)!;
        first ??= p;
        expect(p.x, closeTo(first.x, 1e-9));
        expect(p.z, closeTo(first.z, 1e-9));
      }
    });

    test('a loss keeps the world, also after a walk while lost', () {
      final a = ArPoseAligner();
      final p0 = a.convert(_ar(0, p: Vector3(0, 0, 0)), HeadPose.zero)!;
      a.convert(_ar(33, tracking: false), p0);
      final back = a.convert(_ar(66, p: Vector3(0, 0, -3)), p0)!;
      expect(back.z, closeTo(3, 1e-9));
      expect(a.rebases, 0);
    });

    test('with rebaseM set, a jump across a loss means a new ARCore world and re-anchors', () {
      final a = ArPoseAligner(resetJumpM: 0.6);
      final p0 = a.convert(_ar(0, p: Vector3(0, 0, 0)), HeadPose.zero)!;
      expect(a.convert(_ar(33, tracking: false), p0), isNull);
      final back = a.convert(_ar(66, p: Vector3(0, 0, -0.1)), p0)!;
      expect(back.z, closeTo(0.1, 1e-9));
      expect(a.rebases, 0);
      // Lost, and back in a world 5 m off: the pose carries on from the last good one.
      a.convert(_ar(99, tracking: false), back);
      final reset = a.convert(_ar(132, yaw: 0.7, p: Vector3(5, 0, 5)), back)!;
      expect(a.rebases, 1);
      expect(reset.z, closeTo(back.z, 1e-9));
      expect(reset.yaw, closeTo(back.yaw, 1e-9));
    });
  });

  group('the head tracker joins ARCore and the rotation sensor', () {
    HeadTracker tracker() => HeadTracker(InputHub())..aligner.mount = null;

    test('rotation only, then tracking, then a loss and the recovery', () {
      // The recovery without the 300 ms ease (tested in its own group).
      final h = tracker()..blendUs = 0;
      final changes = <String>[];
      h.onStateChange = (a, b, why) => changes.add('${a.name}>${b.name}');
      for (var t = 0; t < 100; t += 8) {
        h.addRotation(HeadPose(yaw: 0.2, pitch: 0, roll: 0, timestampUs: t * 1000));
      }
      expect(h.state.value, SpatialState.rotationOnly);
      h.onArFrame(_ar(100, tracking: false, failure: 'insufficient_features'));
      expect(h.state.value, SpatialState.searching);
      expect(h.failure, 'insufficient_features');
      h.onArFrame(_ar(133, yaw: 1.0, p: Vector3(0, 0, 0)));
      expect(h.aligner.alignment, isNotNull);
      expect(h.state.value, SpatialState.tracking);
      // The tracked pose carries on the sensor's heading.
      expect(h.hub.head.value.yaw, closeTo(0.2, 1e-6));
      // Half a metre along the wearer's own heading (ARCore's camera looks at yaw 1.0).
      h.onArFrame(_ar(166, yaw: 1.0, p: Vector3(math.sin(1.0), 0, -math.cos(1.0)) * 0.5));
      // In the app's world that is 0.5 m along yaw 0.2.
      expect(h.drawPose(50000).z, closeTo(0.5 * math.cos(0.2), 1e-9));
      expect(h.drawPose(50000).x, closeTo(0.5 * math.sin(0.2), 1e-9));
      expect(h.poseAt(150000)!.z, closeTo(0.5 * math.cos(0.2) * 17 / 33, 1e-9));
      // Lost: the sensor rules, from the last position and heading.
      h.onArFrame(_ar(200, tracking: false, failure: 'excessive_motion'));
      expect(h.state.value, SpatialState.searching);
      h.addRotation(HeadPose(yaw: 0.2, pitch: 0, roll: 0, timestampUs: 210000));
      expect(h.hub.head.value.z, closeTo(0.5 * math.cos(0.2), 1e-9));
      expect(h.hub.head.value.yaw, closeTo(0.2, 1e-6));
      expect(h.hub.head.value.positional, isFalse);
      h.onArFrame(_ar(233, yaw: 1.0, p: Vector3(math.sin(1.0), 0, -math.cos(1.0)) * 0.55));
      expect(h.state.value, SpatialState.tracking);
      // A returned pose never moves the head (2026-11-18): the world is
      // re-anchored on the held pose, 5 cm off ARCore's.
      expect(math.sqrt(math.pow(h.hub.head.value.x, 2) + math.pow(h.hub.head.value.z, 2)), closeTo(0.5, 1e-9));
      // Motion after the return moves it: 10 cm more along the wearer's heading.
      h.onArFrame(_ar(266, yaw: 1.0, p: Vector3(math.sin(1.0), 0, -math.cos(1.0)) * 0.65));
      expect(math.sqrt(math.pow(h.hub.head.value.x, 2) + math.pow(h.hub.head.value.z, 2)), closeTo(0.6, 1e-9));
      expect(changes, ['rotationOnly>searching', 'searching>tracking', 'tracking>searching', 'searching>tracking']);
      expect(h.losses, 1);
    });

    test('ARCore going quiet hands over to the sensor', () {
      final h = tracker();
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0));
      h.onArFrame(_ar(10, p: Vector3(0, 0, 0)), nowUs: 10000);
      h.onArFrame(_ar(43, p: Vector3(0, 0, -1)), nowUs: 43000);
      expect(h.state.value, SpatialState.tracking);
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 900000));
      expect(h.state.value, SpatialState.searching);
      expect(h.hub.head.value.z, closeTo(1, 1e-9));
    });

    test('recentre turns the room about the head while tracking', () {
      final h = tracker();
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0));
      h.onArFrame(_ar(10, p: Vector3.zero()));
      h.onArFrame(_ar(43, yaw: 0.8, p: Vector3(0.3, 0, -0.2)));
      final before = h.hub.head.value;
      h.recenter();
      final after = h.onArFrameAndRead(_ar(76, yaw: 0.8, p: Vector3(0.3, 0, -0.2)));
      expect(after.yaw, closeTo(0, 1e-9));
      expect(after.x, closeTo(before.x, 1e-9));
      expect(after.z, closeTo(before.z, 1e-9));
    });
  });

  group('the passthrough turned to the newest head pose (sync=warp, 2026-11-17)', () {
    test('a point of the room seen in the camera frame lands, after the warp, where the windows put that point now', () {
      final scene = _stereo();
      final captured = _pose(yaw: 0.10, pitch: 0.02, roll: 0.01);
      for (final drawn in [_pose(yaw: 0.14, pitch: 0.00, roll: 0.01), _pose(yaw: 0.05, pitch: 0.06, roll: -0.03), _pose(yaw: 0.10, pitch: 0.02, roll: 0.01)]) {
        for (final left in [true, false]) {
          final m = scene.passthroughWarp(left, drawn, captured);
          var worst = 0.0;
          // Room points at the passthrough's depth, around the view.
          for (final (ly, lp) in [(0.0, 0.0), (0.3, 0.1), (-0.25, -0.15), (0.1, 0.25)]) {
            final r = headRotation(captured);
            final local = Vector3(math.sin(ly) * math.cos(lp), math.sin(lp), math.cos(ly) * math.cos(lp))..scale(SceneGeometry.roomDepthM);
            final world = r.transformed(local);
            final inImage = scene.projectWorld(left, world, captured)!;
            final now = scene.projectWorld(left, world, drawn)!;
            final warped = MatrixUtils.transformPoint(m, inImage);
            worst = math.max(worst, (warped - now).distance);
          }
          // ignore: avoid_print
          print('warp ${left ? 'left' : 'right'} to yaw ${drawn.yaw}, pitch ${drawn.pitch}, roll ${drawn.roll}: worst ${worst.toStringAsFixed(3)} px');
          expect(worst, lessThan(1.0));
        }
      }
    });

    test('the tracker draws the newest sensor rotation at the tracked position and names the camera frame time', () {
      final h = HeadTracker(InputHub())
        ..aligner.mount = null
        ..warpPassthrough = true
        ..syncToFrame = false
        ..stableFrames = 1;
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0));
      h.onArFrame(_ar(10, p: Vector3(0, 0, 0)));
      h.onArFrame(_ar(43, p: Vector3(0, 0, -0.3)));
      // The head turns after the camera frame.
      h.addRotation(const HeadPose(yaw: 0.05, pitch: 0, roll: 0, timestampUs: 60000));
      final drawn = h.drawPose(0);
      final pt = h.passthroughPose(0)!;
      expect(drawn.yaw, closeTo(0.05, 1e-6));
      expect(drawn.z, closeTo(0.3, 1e-9));
      expect(pt.timestampUs, 43000);
      expect(pt.yaw, closeTo(0.05 * 43 / 60, 1e-3));
    });
  });

  group('the camera clock and the heading (review of session 54afcfc2)', () {
    HeadTracker warp() => HeadTracker(InputHub())
      ..aligner.mount = null
      ..warpPassthrough = true
      ..syncToFrame = false
      ..stableFrames = 1
      ..reanchorM = 0.15
      ..reanchorDeg = 5;

    test('a capture time ahead of the newest gyro sample: the warp still turns the room (a fixed age stands in)', () {
      final h = warp();
      for (var t = 0; t <= 60; t += 10) {
        h.addRotation(HeadPose(yaw: t / 1000, pitch: 0, roll: 0, timestampUs: t * 1000));
      }
      // ARCore stamps this frame 72 ms after the newest gyro sample.
      h.onArFrame(_ar(132, p: Vector3.zero()));
      final pt = h.passthroughPose(0)!;
      final drawn = h.drawPose(0);
      expect(h.clockFallbacks, greaterThan(0));
      expect(drawn.yaw - pt.yaw, closeTo(0.06, 0.005), reason: 'the gyro turned 60 ms worth since the stand-in capture time');
    });

    test('a map that comes back at the same place but turned 30 degrees re-anchors: the heading does not snap', () {
      final h = warp();
      final reanchors = <double>[];
      h.onReanchor = reanchors.add;
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0));
      h.onArFrame(_ar(10, p: Vector3.zero()));
      h.onArFrame(_ar(43, p: Vector3.zero()));
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 50000));
      final before = h.drawPose(0).yaw;
      h.onArFrame(_ar(76, tracking: false));
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 90000));
      // Same place, ARCore's heading now 30 degrees off.
      h.onArFrame(_ar(110, yaw: 30 * math.pi / 180, p: Vector3.zero()));
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 115000));
      expect(reanchors, hasLength(1));
      expect((h.drawPose(0).yaw - before).abs(), lessThan(0.01));
    });
  });

  group('ARCore poses are gated: the windows never jump (2026-11-17, session 54afcfc2)', () {
    HeadTracker gated() => HeadTracker(InputHub())
      ..aligner.mount = null
      ..stableFrames = 15
      ..maxStepM = 0.06
      ..reanchorM = 0.15;

    test('tracking is used only after 15 frames in a row; until then the position holds', () {
      final h = gated();
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0));
      for (var i = 0; i < 14; i++) {
        h.onArFrame(_ar(10 + 33 * i, p: Vector3(0, 0, -0.01 * i)));
        expect(h.state.value, isNot(SpatialState.tracking), reason: 'frame $i');
      }
      h.onArFrame(_ar(10 + 33 * 14, p: Vector3(0, 0, -0.14)));
      expect(h.state.value, SpatialState.tracking);
      expect(h.gatedFrames, 14);
    });

    test('a pose that jumps more than 6 cm in a frame is taken out: no teleport, no loss; motion after it moves the head', () {
      final h = gated()..stableFrames = 1;
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0));
      h.onArFrame(_ar(10, p: Vector3(0, 0, 0)));
      h.onArFrame(_ar(43, p: Vector3(0, 0, -0.02)));
      expect(h.hub.head.value.z, closeTo(0.02, 1e-9));
      h.onArFrame(_ar(76, p: Vector3(2.0, 0.5, -1.0)));
      expect(h.hub.head.value.z, closeTo(0.02, 1e-9), reason: 'the jump is not drawn');
      expect(h.state.value, SpatialState.tracking);
      for (var i = 0; i < 4; i++) {
        h.onArFrame(_ar(109 + 33 * i, p: Vector3(2.0, 0.5, -1.0)));
      }
      // ARCore stays in its jumped map: the head stays where it was, tracking.
      expect(h.state.value, SpatialState.tracking);
      expect(h.hub.head.value.z, closeTo(0.02, 1e-9));
      expect(h.hub.head.value.x, closeTo(0, 1e-9));
      expect(h.losses, 0);
      // A step of 3 cm in the jumped map moves the head 3 cm.
      h.onArFrame(_ar(274, p: Vector3(2.0, 0.5, -1.03)));
      expect(h.hub.head.value.z, closeTo(0.05, 1e-9));
    });

    test('seated, ARCore comes back in a shifted map again and again: re-anchored silently, the head stays within 2 cm', () {
      final h = gated();
      final reanchors = <double>[];
      h.onReanchor = reanchors.add;
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0));
      var t = 10;
      var origin = Vector3.zero();
      final rng = math.Random(3);
      for (var round = 0; round < 6; round++) {
        for (var i = 0; i < 40; i++) {
          // Seated: a few millimetres of sway in ARCore's (shifting) map.
          h.onArFrame(_ar(t += 33, p: origin + Vector3(0.002 * math.sin(i / 5), 0, 0)));
        }
        h.onArFrame(_ar(t += 33, tracking: false, failure: 'insufficient_features'));
        h.addRotation(HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: (t + 10) * 1000));
        // The map comes back shifted by up to 5 m (the session's drift).
        origin = Vector3(rng.nextDouble() * 10 - 5, rng.nextDouble() * 6 - 3, rng.nextDouble() * 10 - 5);
      }
      final p = h.hub.head.value;
      // ignore: avoid_print
      print('seated with 6 map shifts: head at ${p.x.toStringAsFixed(3)}, ${p.y.toStringAsFixed(3)}, ${p.z.toStringAsFixed(3)} m, re-anchors ${reanchors.length}');
      expect(math.sqrt(p.x * p.x + p.y * p.y + p.z * p.z), lessThan(0.02));
      expect(reanchors.length, 5);
    });
  });

  group('World windows hold their place (2026-11-17)', () {
    HeadTracker tracker() => HeadTracker(InputHub())..aligner.mount = null;

    test('a World window keeps its world position and orientation wherever the head goes (no turning to face the wearer)', () {
      final w = _window(anchor: const WindowAnchor(yaw: 0.3, pitch: 0.1, distanceM: 2.6));
      final poses = [_pose(), _pose(x: 1.2, z: 1.0, yaw: 0.8), _pose(x: -0.7, y: 0.2, z: 2.0, yaw: -1.2, pitch: 0.3)];
      final frames = [for (final p in poses) worldFrameOf(AnchorMode.world, w.anchor.frame, p)];
      for (final f in frames.skip(1)) {
        expect(f.translation.distanceTo(frames.first.translation), lessThan(1e-12));
        final a = f.rotation, b = frames.first.rotation;
        for (var i = 0; i < 9; i++) {
          expect(a.storage[i], closeTo(b.storage[i], 1e-12));
        }
      }
    });

    test('walking 1 m toward a window 2.6 m away makes it larger in the very next frame (the projection, no smoothing)', () {
      final scene = _stereo();
      final w = _window(anchor: const WindowAnchor(yaw: 0, pitch: 0, distanceM: 2.6), widthM: 1.9);
      final before = _width(scene.windowQuad(true, w, _pose())!);
      final after = _width(scene.windowQuad(true, w, _pose(z: 1.0))!);
      // ignore: avoid_print
      print('walk 1 m toward a 1.9 m window at 2.6 m: ${before.toStringAsFixed(0)} px -> ${after.toStringAsFixed(0)} px');
      // Angular width 2 atan(0.95 / d): 40.3 deg at 2.6 m, 61.4 deg at 1.6 m.
      final ratio = math.tan(math.atan(0.95 / 1.6)) / math.tan(math.atan(0.95 / 2.6));
      expect(after / before, closeTo(ratio, ratio * 0.06));
    });

    test('tracking lost while walking: the held pose eases back to ARCore over 300 ms, no jump (holdReturn off)', () {
      final h = tracker()..holdOnReturn = false;
      final drift = <double>[];
      h.onDrift = (m, yaw, why) => drift.add(m);
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0));
      h.onArFrame(_ar(10, p: Vector3(0, 0, 0)));
      h.onArFrame(_ar(43, p: Vector3(0, 0, -0.2)));
      expect(h.state.value, SpatialState.tracking);
      final held = h.hub.head.value;
      expect(held.z, closeTo(0.2, 1e-9));
      // Lost; the wearer walks 0.3 m further while the sensor carries the rotation.
      h.onArFrame(_ar(76, tracking: false, failure: 'insufficient_features'));
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 90000));
      expect(h.hub.head.value.z, closeTo(0.2, 1e-9), reason: 'held at the last tracked position');
      // Back: ARCore says 0.5 m. The first frame shows the held pose, then it eases.
      final first = h.onArFrameAndRead(_ar(120, p: Vector3(0, 0, -0.5)));
      expect(first.z, closeTo(0.2, 1e-6), reason: 'no jump on the frame tracking returns');
      expect(drift.single, closeTo(0.3, 1e-6));
      final mid = h.onArFrameAndRead(_ar(270, p: Vector3(0, 0, -0.5)));
      expect(mid.z, closeTo(0.35, 0.01), reason: 'half way at 150 ms');
      final end = h.onArFrameAndRead(_ar(430, p: Vector3(0, 0, -0.5)));
      expect(end.z, closeTo(0.5, 1e-9), reason: "ARCore's own pose after 300 ms");
      expect(h.drawPose(0).z, closeTo(0.5, 1e-9));
    });

    test('blendMs 0 jumps at once (the off switch, holdReturn off)', () {
      final h = tracker()
        ..blendUs = 0
        ..holdOnReturn = false;
      h.addRotation(const HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0));
      h.onArFrame(_ar(10, p: Vector3(0, 0, 0)));
      h.onArFrame(_ar(43, tracking: false));
      expect(h.onArFrameAndRead(_ar(76, p: Vector3(0, 0, -0.5))).z, closeTo(0.5, 1e-9));
    });
  });

}

extension on HeadTracker {
  HeadPose onArFrameAndRead(ArFrame f) {
    onArFrame(f);
    return hub.head.value;
  }
}
