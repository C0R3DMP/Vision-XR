import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/viewer_settings.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

/// The headset geometry on my numbers: a Galaxy S22 Ultra (3088 x
/// 1440 px, the long edge at 500 dpi) in the VR Shinecon G05, of whose screen
/// the central 121.9 mm shows through the lenses.
const _deg = math.pi / 180;

/// The S22 Ultra as the display reports it at WQHD+ (3088 px, density 3.5).
const _s22 = ScreenGeometry(sizeLogical: Size(3088 / 3.5, 1440 / 3.5), pixelRatio: 3.5, xdpi: 500);
final _eye = Size(_s22.sizeLogical.width / 2, _s22.sizeLogical.height);

SceneGeometry _scene({ViewerProfile viewer = ViewerProfile.g05, bool lens = true, double hfov = 72.3, bool fill = true}) => SceneGeometry(
      eyeSize: _eye,
      viewer: viewer,
      screen: _s22,
      stereo: true,
      cameraAspect: 640 / 360,
      cameraHfovDeg: hfov,
      fillPassthrough: fill,
      lensCorrection: lens,
    );

/// Where on the screen (eye px) the lens pass puts the drawing's px [render]
/// along the line from the axis: the inverse of [LensWarp.sourceFor].
Offset _screenOf(LensWarp w, Offset render) {
  final d = render - w.axis;
  final len = d.distance;
  if (len == 0) return w.axis;
  var lo = 0.0, hi = len * 4;
  for (var i = 0; i < 80; i++) {
    final mid = (lo + hi) / 2;
    final s = w.sourceFor(w.axis + d / len * mid);
    if ((s - w.axis).distance < len) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return w.axis + d / len * lo;
}

/// The angle (degrees, from the axis) at which the lens shows the screen px
/// [screenPx] of an eye.
double _seenDeg(SceneGeometry s, bool left, Offset screenPx) {
  final e = s.eye(left);
  final dM = (screenPx - e.axis).distance / s.screen.logicalPxPerM;
  return math.atan(s.viewer.seenTan(dM)) / _deg;
}

void main() {
  final pxPerMm = _s22.logicalPxPerM / 1000;

  test('the S22 Ultra in the G05: the eyes sit on the lens centres, each with half of the 121.9 mm band', () {
    final s = _scene();
    expect(_s22.widthM * 1000, closeTo(156.87, 0.05));
    final centre = _s22.sizeLogical.width / 2;
    // The lens axes are 62 mm apart around the screen's centre.
    expect(s.left.axis.dx, closeTo(centre - 31 * pxPerMm, 1e-6));
    expect(s.right.axis.dx + _eye.width, closeTo(centre + 31 * pxPerMm, 1e-6));
    expect(s.left.axis.dy, closeTo(_eye.height / 2, 1e-9));
    // The visible band: 60.95 mm per eye, meeting at the centre.
    final l = s.band(true), r = s.band(false);
    expect(l.right, closeTo(_eye.width, 1e-6));
    expect(r.left, closeTo(0, 1e-6));
    expect(l.width / pxPerMm, closeTo(60.95, 1e-6));
    expect(r.width / pxPerMm, closeTo(60.95, 1e-6));
    expect(l.left / pxPerMm, closeTo((156.87 - 121.9) / 2, 0.05));
    // The two eyes mirror each other.
    expect(s.left.axis.dx - l.left, closeTo(r.right - s.right.axis.dx, 1e-6));
    // ignore: avoid_print
    print('S22 Ultra ${(_s22.widthM * 1000).toStringAsFixed(2)} mm, ${pxPerMm.toStringAsFixed(3)} logical px/mm (${(pxPerMm * 3.5).toStringAsFixed(2)} px/mm); '
        'left eye band ${l.left.toStringAsFixed(1)} to ${l.right.toStringAsFixed(1)} px (${(l.left / pxPerMm).toStringAsFixed(2)} to ${(l.right / pxPerMm).toStringAsFixed(2)} mm), '
        'axis ${s.left.axis.dx.toStringAsFixed(1)} px (${(s.left.axis.dx / pxPerMm).toStringAsFixed(2)} mm); '
        'right eye band ${(r.left + _eye.width).toStringAsFixed(1)} to ${(r.right + _eye.width).toStringAsFixed(1)} px, axis ${(s.right.axis.dx + _eye.width).toStringAsFixed(1)} px '
        '(${((s.right.axis.dx + _eye.width) / pxPerMm).toStringAsFixed(2)} mm); focal ${s.focalPx.toStringAsFixed(1)} logical px per tan, gain ${s.viewer.gain.toStringAsFixed(4)}, '
        'warp scale ${s.warp(true)!.scale.toStringAsFixed(4)}');
  });

  test('the band edge is seen at the field of view, inner and outer edges at their own angles', () {
    final s = _scene();
    final w = s.warp(true)!;
    final l = s.band(true);
    // Half the band from the axis is the field of view's half angle.
    final half = Offset(w.axis.dx + 30.475 * pxPerMm, w.axis.dy);
    expect(_seenDeg(s, true, half), closeTo(40, 1e-6));
    final outer = _seenDeg(s, true, Offset(l.left, w.axis.dy));
    final inner = _seenDeg(s, true, Offset(l.right, w.axis.dy));
    expect(outer, lessThan(40));
    expect(inner, greaterThan(40));
    // The warp's drawing for both edges lies inside the eye's half.
    expect(w.sourceFor(Offset(l.left, w.axis.dy)).dx, greaterThanOrEqualTo(-1e-6));
    expect(w.sourceFor(Offset(l.right, w.axis.dy)).dx, lessThanOrEqualTo(_eye.width + 1e-6));
    // ignore: avoid_print
    print('left eye sees ${outer.toStringAsFixed(1)} deg outward and ${inner.toStringAsFixed(1)} deg toward the nose');
  });

  test('a 0.8 m window at 1.2 m covers 2 atan(0.4 / 1.2) through the lens, as in the room', () {
    final s = _scene();
    final win = WindowState(
      spec: const WindowSpec(id: 'w', title: 'w', kind: WindowKind.widget, texturePx: Size(800, 500)),
      anchor: const WindowAnchor(yaw: 0, pitch: 0, distanceM: 1.2),
      widthM: 0.8,
      focused: true,
      zOrder: 0,
      ready: true,
    );
    for (final left in [true, false]) {
      final q = s.windowQuad(left, win, HeadPose.zero)!;
      final w = s.warp(left)!;
      final eyeX = left ? -0.031 : 0.031;
      // Through the lens: the drawing's corners go to the screen, and the
      // lens shows those screen points at these angles.
      final a = _screenOf(w, Offset(q.topLeft.dx, w.axis.dy));
      final b = _screenOf(w, Offset(q.topRight.dx, w.axis.dy));
      final seenA = _seenDeg(s, left, a) * (a.dx < w.axis.dx ? -1 : 1);
      final seenB = _seenDeg(s, left, b) * (b.dx < w.axis.dx ? -1 : 1);
      final realA = math.atan((-0.4 - eyeX) / 1.2) / _deg;
      final realB = math.atan((0.4 - eyeX) / 1.2) / _deg;
      expect(seenA, closeTo(realA, 1e-3));
      expect(seenB, closeTo(realB, 1e-3));
      expect(seenB - seenA, closeTo(realB - realA, 2e-3));
    }
    // ignore: avoid_print
    print('0.8 m at 1.2 m: ${(2 * math.atan(0.4 / 1.2) / _deg).toStringAsFixed(2)} deg seen from the head centre');
  });

  test('a point anywhere in the view is seen at its true direction (any yaw and pitch)', () {
    final s = _scene();
    final w = s.warp(true)!;
    final rng = math.Random(5);
    for (var i = 0; i < 50; i++) {
      final yaw = (rng.nextDouble() * 70 - 35) * _deg, pitch = (rng.nextDouble() * 50 - 25) * _deg;
      final p = SceneGeometry.directionOf3(yaw, pitch)..scale(3.0);
      final render = s.projectWorld(true, p, HeadPose.zero)!;
      final screen = _screenOf(w, render);
      // The eye's own direction to the point.
      final q = Vector3(p.x + 0.031, p.y, p.z);
      final trueTan = math.sqrt(q.x * q.x + q.y * q.y) / q.z;
      final seenTan = s.viewer.seenTan((screen - w.axis).distance / s.screen.logicalPxPerM);
      expect(seenTan, closeTo(trueTan, 1e-6));
    }
  });

  test('the passthrough is drawn at its true angle: 72.3 deg of camera over 72.3 deg of view, fill or not', () {
    for (final fill in [true, false]) {
      final s = _scene(fill: fill);
      for (final left in [true, false]) {
        final r = s.cameraRect(left);
        final w = s.warp(left)!;
        final c = r.center;
        expect(2 * math.atan(r.width / 2 / s.focalPx) / _deg, closeTo(72.3, 1e-9));
        // Through the lens, from its left edge to its right edge.
        final a = _screenOf(w, Offset(r.left, w.axis.dy));
        final b = _screenOf(w, Offset(r.right, w.axis.dy));
        final seen = _seenDeg(s, left, a) * (a.dx < w.axis.dx ? -1 : 1);
        final seenB = _seenDeg(s, left, b) * (b.dx < w.axis.dx ? -1 : 1);
        // The room image is centred 31 mm toward the nose at 2 m: the eye
        // sees its two edges at atan(tan(36.15) +- 0.031 / 2).
        final nose = (left ? 1 : -1) * 0.031 / 2;
        expect(seen, closeTo(math.atan(-math.tan(36.15 * _deg) + nose) / _deg, 1e-3));
        expect(seenB, closeTo(math.atan(math.tan(36.15 * _deg) + nose) / _deg, 1e-3));
        expect(c.dy, closeTo(w.axis.dy, 1e-9));
      }
    }
  });

  test('barrel: k1 > 0 draws a direction nearer the axis than a plain magnifier would', () {
    const v = ViewerProfile.g05;
    for (final t in [0.2, 0.5, 0.8]) {
      final linear = t / v.gain * v.screenToLensM;
      expect(v.screenM(t), lessThan(linear));
      expect(v.seenTan(v.screenM(t)), closeTo(t, 1e-12));
    }
    final flat = v.copyWith(k1: 0, k2: 0);
    expect(flat.screenM(0.5), closeTo(0.5 / flat.gain * flat.screenToLensM, 1e-12));
    // The warp samples further out than the screen px it fills.
    final w = _scene().warp(true)!;
    final p = w.axis + const Offset(100, 0);
    final near = w.axis + const Offset(10, 0);
    expect((w.sourceFor(p) - w.axis).dx / 100, greaterThan((w.sourceFor(near) - w.axis).dx / 10));
  });

  test('without the lens pass the drawing is linear at the axis scale, cut to the same band', () {
    final on = _scene(), off = _scene(lens: false);
    expect(off.warp(true), isNull);
    expect(off.band(true), on.band(true));
    // At the axis the screen scale is the same either way.
    final lensPx = ViewerProfile.g05.screenToLensM * _s22.logicalPxPerM;
    expect(off.focalPx, closeTo(lensPx / ViewerProfile.g05.gain, 1e-9));
    expect(on.focalPx / on.warp(true)!.scale, closeTo(off.focalPx, 1e-9));
  });

  test('head-locked controls are sized in angles: 0.04 deg per point', () {
    final s = _scene();
    final px = 340 * s.uiPxPerPt;
    expect(2 * math.atan(px / 2 / s.focalPx) / _deg, closeTo(13.6, 0.1));
    final top = s.headLocked(true, 0, 18);
    final (yaw, pitch) = s.headLockedAngle(top);
    expect(yaw, closeTo(0, 1e-9));
    expect(pitch, closeTo(18, 1e-9));
    // Both eyes converge on the HUD plane: each sits toward its nose.
    final r = s.headLocked(false, 0, 0);
    expect(top.dx - s.left.axis.dx, greaterThan(0));
    expect(r.dx - s.right.axis.dx, lessThan(0));
  });

  test('the shader uniforms after u_size, in lens.frag order', () {
    final s = _scene();
    final w = s.warp(false)!;
    final b = s.band(false);
    expect(w.uniforms(_eye), [_eye.width, _eye.height, w.axis.dx, w.axis.dy, w.lensPx, w.scale, w.k1, w.k2, b.left, b.top, b.right, b.bottom]);
    final frag = File('shaders/lens.frag').readAsStringSync();
    final names = RegExp(r'^uniform (?:float|vec2|vec4) (\w+);', multiLine: true).allMatches(frag).map((m) => m[1]).toList();
    expect(names, ['u_size', 'u_eye', 'u_axis', 'u_lensPx', 'u_scale', 'u_k1', 'u_k2', 'u_band', 'u_originPx']);
  });

  test('the eyes follow the laid-out surface when the display reports a slightly different width', () {
    final s = SceneGeometry(
      eyeSize: const Size(440, 411.4),
      viewer: ViewerProfile.g05,
      screen: _s22,
      stereo: true,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 72.3,
      fillPassthrough: false,
    );
    expect(s.band(true).right, closeTo(440, 1e-9));
    expect(s.band(false).left, closeTo(0, 1e-9));
    expect(440 - s.left.axis.dx, closeTo(s.right.axis.dx, 1e-9));
  });

  test('the fit settings: adb keys, ranges, the file', () async {
    final dir = Directory.systemTemp.createTempSync('viewer');
    final v = ViewerSettings(dir);
    expect(v.profile, ViewerProfile.g05);
    expect(v.set('fovDeg', '86'), isTrue);
    expect(v.profile.fovHalfDeg, 43);
    expect(v.set('ipdMm', '64'), isTrue);
    expect(v.profile.interLensM, closeTo(0.064, 1e-12));
    expect(v.set('interLensM', '0.2'), isTrue);
    expect(v.profile.interLensM, 0.075);
    expect(v.set('lens', 'off'), isTrue);
    expect(v.lensCorrection, isFalse);
    expect(v.set('nonsense', '1'), isFalse);
    expect(v.set('preset', 'g10'), isTrue);
    expect(v.profile.name, ViewerProfile.g10.name);
    expect(v.set('visibleMm', '118'), isTrue);
    await v.save();
    final w = ViewerSettings(dir);
    await w.load();
    expect(w.profile, v.profile);
    expect(w.lensCorrection, isFalse);
    w.reset();
    expect(w.profile, ViewerProfile.g10);
    dir.deleteSync(recursive: true);
  });
}
