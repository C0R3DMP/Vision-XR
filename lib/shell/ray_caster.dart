import 'dart:math' as math;
import 'dart:ui';

import 'package:vector_math/vector_math_64.dart' show Vector3;

import '../core/hand_geometry.dart';
import '../core/input.dart';
import '../core/window_manager.dart';
import 'scene.dart';

/// Rays against the planes the left eye drew last frame.
///
/// A hand's ray is a line in the world; the window it points at is the
/// plane it meets, and the point it meets is projected into the left eye
/// with the pose and anchors that frame was drawn with, so the Flutter
/// pointer event lands exactly on that point of the drawn window (Flutter's
/// hit test goes back through the same perspective transform).
abstract final class RayCaster {
  /// The layout room the shell gives each window around its content (eye
  /// view: 80 px either side, 160 px below, nominal px).
  static const double sideRoomPx = 80;
  static const double bottomRoomPx = 160;

  /// A head-locked control is met this far outside its box, px.
  static const double headLockedSlopPx = 4;

  /// Records a window's plane as the left eye draws it.
  static void recordWindow(RegionRegistry r, WindowState w, int order) {
    final mPerPx = w.widthM / math.max(1, w.spec.nominalSize.width);
    final frame = SceneGeometry.windowFrame(w, r.drawnPose);
    r.planes[w.id] = WorldPlane.fromAnchor(
      w.id,
      (yaw: w.anchor.yaw, pitch: w.anchor.pitch, distanceM: w.anchor.distanceM),
      w.widthM,
      w.heightM,
      marginSideM: sideRoomPx * mPerPx,
      marginBottomM: bottomRoomPx * mPerPx,
      order: order,
      frame: frame,
    );
  }

  /// Records the floating keyboard's plane (drawn on top of the windows).
  static void recordKeyboard(RegionRegistry r, WindowAnchor a, double widthM, double heightM, double downM, {RigidFrame? frame}) {
    r.planes['keyboard'] = WorldPlane.fromAnchor(
      'keyboard',
      (yaw: a.yaw, pitch: a.pitch, distanceM: a.distanceM),
      widthM,
      heightM,
      downM: downM,
      order: 1 << 20,
      frame: frame,
    );
  }

  /// The ray against every drawn plane. The window drawn on top wins among
  /// those whose content the ray meets (that is the one the wearer sees
  /// there, and the one Flutter's hit test reaches first); then among those
  /// whose chrome box it meets. With no plane met, the point is the ray at
  /// [fallbackM], where the head-locked HUD and empty space are.
  static RayHit cast(Vector3 origin, Vector3 dir, RegionRegistry r, SceneGeometry scene, {double fallbackM = 1.2}) {
    // The head-locked controls first: they are drawn over every window, so
    // what the wearer sees under the fingers there is the control.
    if (r.headLocked.isNotEmpty) {
      final at = origin + dir.normalized() * fallbackM;
      final px = toEye(scene, r, at);
      final o = r.headLockedOrigin;
      for (final e in r.headLocked.entries) {
        final box = e.value();
        if (box != null && box.shift(-o).inflate(headLockedSlopPx).contains(px)) return RayHit(null, at, px + o, headLocked: e.key);
      }
    }
    PlaneHit? content, box;
    for (final p in r.planes.values) {
      final h = p.intersect(origin, dir);
      if (h == null) continue;
      if (h.inContent && (content == null || p.order > content.plane.order)) content = h;
      if (h.inBox && (box == null || p.order > box.plane.order)) box = h;
    }
    final best = content ?? box;
    final point = best?.point ?? origin + dir.normalized() * fallbackM;
    return RayHit(best, point, toEye(scene, r, point));
  }

  /// The ray against one plane, also outside its bounds (a held window's
  /// content keeps receiving the drag when the hand leaves it).
  static RayHit onPlane(Vector3 origin, Vector3 dir, WorldPlane plane, RegionRegistry r, SceneGeometry scene) {
    final h = plane.intersect(origin, dir);
    if (h == null) return cast(origin, dir, r, scene);
    return RayHit(h, h.point, toEye(scene, r, h.point));
  }

  /// The ray's point at [radius] from the head: where a held window's grab
  /// point goes.
  static RayHit onSphere(Vector3 origin, Vector3 dir, double radius, RegionRegistry r, SceneGeometry scene) {
    final head = Vector3(r.drawnPose.x, r.drawnPose.y, r.drawnPose.z);
    final rel = rayAtRadius(origin - head, dir, radius);
    final p = rel == null ? origin + dir.normalized() * radius : rel + head;
    return RayHit(null, p, toEye(scene, r, p));
  }

  /// A world point to the left eye, with the pose the left eye was drawn with.
  static Offset toEye(SceneGeometry scene, RegionRegistry r, Vector3 p) =>
      scene.projectWorld(true, p, r.drawnPose) ?? const Offset(-1e5, -1e5);

  /// The left eye's ray through a px of its view, in the world: the inverse
  /// of [SceneGeometry.projectWorld]. Origin at the left eye.
  static (Vector3, Vector3) eyeRay(SceneGeometry scene, Offset px, HeadPose pose) {
    final e = scene.left;
    final q = Vector3((px.dx - e.axis.dx) / scene.focalPx, -(px.dy - e.axis.dy) / scene.focalPx, 1);
    final rot = SceneGeometry.headRotation(pose);
    final eyeOffset = scene.stereo ? -scene.viewer.interLensM / 2 : 0.0;
    final origin = rot.transformed3(Vector3(eyeOffset, 0, 0))..add(Vector3(pose.x, pose.y, pose.z));
    final dir = rot.transformed3(q)..normalize();
    return (origin, dir);
  }
}

class RayHit {
  const RayHit(this.hit, this.point, this.eyePx, {this.headLocked});

  /// The head-locked control the ray met (its name in
  /// [RegionRegistry.headLocked]), or null.
  final String? headLocked;

  /// The plane met, or null.
  final PlaneHit? hit;
  final Vector3 point;

  /// Left eye px.
  final Offset eyePx;

  String? get windowId => hit?.plane.id;
}
