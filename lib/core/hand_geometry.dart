import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:vector_math/vector_math_64.dart' show Matrix3, Vector3;

import 'input.dart';
import 'spatial.dart';

/// The geometry the hands run on: the camera model, where the camera sits on
/// the head, the hand's 3D position from its landmarks, and rays against the
/// window planes in the room.
///
/// Frames, all metres and right handed:
/// - camera: x right, y down, z forward (the image's axes, and MediaPipe's
///   world landmarks' axes);
/// - head: x right, y up, z forward, origin between the eyes;
/// - world: the head frame at the start pose (yaw 0, pitch 0), origin where
///   the head was; with ARCore's 6DoF tracking the head moves in it
///   (HeadPose.x, y, z), with rotation only it stays at the last position.

/// Pinhole intrinsics of the upright analysis image, in its px.
class CameraIntrinsics {
  const CameraIntrinsics({
    required this.fx,
    required this.fy,
    required this.cx,
    required this.cy,
    required this.width,
    required this.height,
    this.source = 'fov',
  });

  /// A centred pinhole with square px and the horizontal field of view given.
  factory CameraIntrinsics.fromHfov(double hfovDeg, double width, double height, {String source = 'fov'}) {
    final f = width / 2 / math.tan(hfovDeg * math.pi / 360);
    return CameraIntrinsics(fx: f, fy: f, cx: width / 2, cy: height / 2, width: width, height: height, source: source);
  }

  /// From the camera module's map (CameraModule.updateIntrinsics), or null.
  static CameraIntrinsics? fromMap(Map<Object?, Object?>? m) {
    if (m == null) return null;
    double? d(String k) => (m[k] as num?)?.toDouble();
    final fx = d('fx'), fy = d('fy'), cx = d('cx'), cy = d('cy'), w = d('width'), h = d('height');
    if (fx == null || fy == null || cx == null || cy == null || w == null || h == null || fx <= 0 || fy <= 0) return null;
    return CameraIntrinsics(fx: fx, fy: fy, cx: cx, cy: cy, width: w, height: h, source: m['source'] as String? ?? 'device');
  }

  final double fx, fy, cx, cy, width, height;

  /// 'calibration' or 'focal' from the device, 'fov' from the settings.
  final String source;

  double get hfovDeg => 2 * math.atan(width / 2 / fx) * 180 / math.pi;
  double get vfovDeg => 2 * math.atan(height / 2 / fy) * 180 / math.pi;

  /// The same lens on an image of another size with the same field of view
  /// (MediaPipe normalises to the image it was given).
  CameraIntrinsics scaledTo(double w, double h) => CameraIntrinsics(
        fx: fx * w / width,
        fy: fy * h / height,
        cx: cx * w / width,
        cy: cy * h / height,
        width: w,
        height: h,
        source: source,
      );

  /// The camera-frame direction (z = 1) through a normalised image point.
  Vector3 rayCam(Offset n) => Vector3((n.dx * width - cx) / fx, (n.dy * height - cy) / fy, 1);

  /// A camera-frame point to the normalised image.
  Offset project(Vector3 p) => Offset((fx * p.x / p.z + cx) / width, (fy * p.y / p.z + cy) / height);

  Map<String, Object> toJson() => {'fx': fx, 'fy': fy, 'cx': cx, 'cy': cy, 'width': width, 'height': height, 'source': source};

  @override
  String toString() => 'CameraIntrinsics(fx ${fx.toStringAsFixed(1)}, fy ${fy.toStringAsFixed(1)}, '
      'c ${cx.toStringAsFixed(1)},${cy.toStringAsFixed(1)}, ${width.toInt()}x${height.toInt()}, '
      'hfov ${hfovDeg.toStringAsFixed(1)}, $source)';
}

/// Where the camera sits on the head, head frame, metres.
///
/// The Galaxy S22 Ultra's main camera (the middle lens of the left column
/// seen from the back) is about 38 mm from the phone's top edge and 19 mm
/// from its side; the phone is 163.3 x 77.9 mm. In the headset in landscape
/// with the display at ROTATION_90 the phone's top is at the wearer's left,
/// so the camera sits about 44 mm left of and 20 mm above the screen's
/// centre, and about 80 mm in front of the eyes (42 mm lens to screen, the
/// eye relief and the phone's thickness). Estimates from the published
/// drawings until a caliper replaces them; they move the 3D hand (poke,
/// depth), never the pointer, which follows the image (see [SightRay]).
class CameraMount {
  const CameraMount(this.x, this.y, this.z);

  final double x, y, z;

  static CameraMount s22UltraInG10({int displayRotation = 1}) =>
      displayRotation == 3 ? const CameraMount(0.044, -0.020, 0.080) : const CameraMount(-0.044, 0.020, 0.080);

  Vector3 get offset => Vector3(x, y, z);
}

/// Camera axes (y down) to head axes (y up), as a direction or an offset.
Vector3 camToHead(Vector3 c) => Vector3(c.x, -c.y, c.z);

/// The head's rotation in the world: yaw about up, then pitch, then roll
/// about the line of sight (the same as SceneGeometry.headRotation).
Matrix3 headRotation3(HeadPose pose) {
  final cy = math.cos(pose.yaw), sy = math.sin(pose.yaw);
  final cp = math.cos(pose.pitch), sp = math.sin(pose.pitch);
  final cr = math.cos(pose.roll), sr = math.sin(pose.roll);
  final ry = Matrix3(cy, 0, -sy, 0, 1, 0, sy, 0, cy);
  final rx = Matrix3(1, 0, 0, 0, cp, -sp, 0, sp, cp);
  final rz = Matrix3(cr, -sr, 0, sr, cr, 0, 0, 0, 1);
  return ry * rx * rz;
}

WorldPoint wp(Vector3 v) => (x: v.x, y: v.y, z: v.z);
Vector3 v3(WorldPoint p) => Vector3(p.x, p.y, p.z);

/// The unit direction for yaw and pitch (yaw right, pitch up).
Vector3 directionOfAngles(double yaw, double pitch) =>
    Vector3(math.sin(yaw) * math.cos(pitch), math.sin(pitch), math.cos(yaw) * math.cos(pitch));

/// Yaw and pitch of a direction.
(double, double) anglesOf(Vector3 d) {
  final n = d.normalized();
  return (math.atan2(n.x, n.z), math.asin(n.y.clamp(-1.0, 1.0)));
}

/// The angle between two directions, radians.
double angleBetween(Vector3 a, Vector3 b) {
  final c = (a.dot(b) / (a.length * b.length)).clamp(-1.0, 1.0);
  return math.acos(c);
}

// The hand in 3D --------------------------------------------------------------

/// MediaPipe's 21 landmarks.
abstract final class Lm {
  static const wrist = 0, thumbTip = 4, indexMcp = 5, indexTip = 8, middleMcp = 9, pinkyMcp = 17;
}

/// An adult hand's lengths (metres), for when the world landmarks are
/// missing: wrist to middle knuckle and the knuckle span from index to
/// little finger.
const double kPalmLengthM = 0.095;
const double kPalmWidthM = 0.065;

abstract final class HandSolve {
  /// The hand's position in the camera frame: the translation t that puts
  /// the world landmarks (hand-centred, camera axes, metres, times [scale])
  /// on their image landmarks through the pinhole. Each landmark gives two
  /// linear equations, (u - cx) / fx * (Z + tz) = X + tx and the same in y,
  /// so the 42 equations in 3 unknowns solve as one 3 x 3 least squares
  /// system. Returns null when the system is degenerate or the hand would
  /// be behind the camera.
  static Vector3? translation(List<Vector3> world, List<Offset> image, CameraIntrinsics k, {double scale = 1}) {
    final n = math.min(world.length, image.length);
    if (n < 4) return null;
    var sa = 0.0, sb = 0.0, saa = 0.0, r1 = 0.0, r2 = 0.0, r3 = 0.0;
    for (var i = 0; i < n; i++) {
      final a = (image[i].dx * k.width - k.cx) / k.fx;
      final b = (image[i].dy * k.height - k.cy) / k.fy;
      final w = world[i] * scale;
      final ra = a * w.z - w.x;
      final rb = b * w.z - w.y;
      sa += a;
      sb += b;
      saa += a * a + b * b;
      r1 += ra;
      r2 += rb;
      r3 += -(a * ra + b * rb);
    }
    final m = Matrix3(n.toDouble(), 0, -sa, 0, n.toDouble(), -sb, -sa, -sb, saa);
    if (m.determinant().abs() < 1e-9) return null;
    final t = Vector3(r1, r2, r3);
    m.invert();
    final out = m.transformed(t);
    if (out.z <= 0.05) return null;
    return out;
  }

  /// Depth (camera z, metres) of the palm's centre from the hand's size
  /// alone: the angle each palm bone subtends against its length in metres
  /// gives its range; the largest angle per metre wins, since foreshortening
  /// only ever shrinks a bone. Angles, not image px, so a hand near the edge
  /// of the view (where px per degree grow) is not read too near.
  static double? depthFromSize(List<Offset> image, CameraIntrinsics k, {List<Vector3>? world, double scale = 1}) {
    if (image.length < 21) return null;
    const pairs = [(Lm.wrist, Lm.middleMcp), (Lm.wrist, Lm.indexMcp), (Lm.wrist, Lm.pinkyMcp), (Lm.indexMcp, Lm.pinkyMcp)];
    const fallback = [kPalmLengthM, 0.092, 0.080, kPalmWidthM];
    var best = 0.0;
    for (var i = 0; i < pairs.length; i++) {
      final (a, b) = pairs[i];
      final angle = angleBetween(k.rayCam(image[a]), k.rayCam(image[b]));
      final metres = (world != null && world.length >= 21 ? (world[a] - world[b]).length : fallback[i]) * scale;
      if (metres <= 1e-4) continue;
      best = math.max(best, 2 * math.sin(angle / 2) / metres);
    }
    if (best <= 1e-6) return null;
    final range = 1 / best;
    final centre = (image[Lm.wrist] + image[Lm.indexMcp] + image[Lm.middleMcp] + image[Lm.pinkyMcp]) / 4;
    return range * k.rayCam(centre).normalized().z;
  }
}

// Rays and planes in the room -------------------------------------------------

/// A flat rectangle in the world: a window, its chrome box or the keyboard.
class WorldPlane {
  WorldPlane({
    required this.id,
    required this.centre,
    required this.right,
    required this.up,
    required this.widthM,
    required this.heightM,
    this.marginSideM = 0,
    this.marginBottomM = 0,
    this.order = 0,
  }) : normal = right.cross(up).normalized();

  /// A window's plane from its anchor, as SceneGeometry.planeCorners draws
  /// it: centred [distanceM] along the anchor's direction, facing the
  /// sphere's centre, shifted [downM] within its own plane.
  factory WorldPlane.fromAnchor(
    String id,
    WindowAnchorLike a,
    double widthM,
    double heightM, {
    double downM = 0,
    double marginSideM = 0,
    double marginBottomM = 0,
    int order = 0,
    RigidFrame? frame,
  }) {
    if (frame != null && !frame.isIdentity) {
      final p = WorldPlane.fromAnchor(id, a, widthM, heightM, downM: downM, marginSideM: marginSideM, marginBottomM: marginBottomM, order: order);
      return WorldPlane(
        id: id,
        centre: frame.apply(p.centre),
        right: frame.applyDir(p.right),
        up: frame.applyDir(p.up),
        widthM: widthM,
        heightM: heightM,
        marginSideM: marginSideM,
        marginBottomM: marginBottomM,
        order: order,
      );
    }
    final cy = math.cos(a.yaw), sy = math.sin(a.yaw);
    final cp = math.cos(a.pitch), sp = math.sin(a.pitch);
    final u = Vector3(cy, 0, -sy);
    final v = Vector3(-sy * sp, cp, -cy * sp);
    final c = directionOfAngles(a.yaw, a.pitch)..scale(a.distanceM);
    return WorldPlane(
      id: id,
      centre: c - v * downM,
      right: u,
      up: v,
      widthM: widthM,
      heightM: heightM,
      marginSideM: marginSideM,
      marginBottomM: marginBottomM,
      order: order,
    );
  }

  final String id;
  final Vector3 centre;
  final Vector3 right;
  final Vector3 up;

  /// right x up: points away from the wearer for a plane facing them.
  final Vector3 normal;
  final double widthM, heightM;

  /// Room around the content that the chrome may use (the bar below, the
  /// ornaments at the sides), in metres.
  final double marginSideM, marginBottomM;

  /// Paint order, higher is drawn on top.
  final int order;

  /// Where a ray meets the plane: the distance along the ray and the point
  /// in the plane's own metres (x right, y up, from the centre); null when
  /// the ray is parallel or the plane is behind the origin.
  PlaneHit? intersect(Vector3 origin, Vector3 dir) {
    final d = dir.normalized();
    final denom = d.dot(normal);
    if (denom.abs() < 1e-6) return null;
    final t = (centre - origin).dot(normal) / denom;
    if (t <= 0) return null;
    final p = origin + d * t;
    final rel = p - centre;
    return PlaneHit(this, t, rel.dot(right), rel.dot(up), p);
  }

  /// The signed distance of a point from the plane, positive on the
  /// wearer's side.
  double signedDistance(Vector3 p) => -(p - centre).dot(normal);

  Vector3 pointAt(double lx, double ly) => centre + right * lx + up * ly;
}

/// What a window anchor gives (yaw, pitch, distance), so core geometry does
/// not depend on the window manager.
typedef WindowAnchorLike = ({double yaw, double pitch, double distanceM});

class PlaneHit {
  const PlaneHit(this.plane, this.distance, this.lx, this.ly, this.point);
  final WorldPlane plane;
  final double distance;

  /// Metres from the plane's centre, x right, y up.
  final double lx, ly;
  final Vector3 point;

  bool get inContent => lx.abs() <= plane.widthM / 2 && ly.abs() <= plane.heightM / 2;

  bool get inBox =>
      lx.abs() <= plane.widthM / 2 + plane.marginSideM && ly <= plane.heightM / 2 && ly >= -plane.heightM / 2 - plane.marginBottomM;

  /// Normalised 0..1 across the content, top left origin.
  Offset get contentPoint => Offset(lx / plane.widthM + 0.5, 0.5 - ly / plane.heightM);
}

/// The anchor (yaw, pitch) that puts the window point ([lx], [ly]) of a
/// window at [distanceM] on the direction [d]: the move of a held window.
/// The window keeps its distance and faces the wearer.
(double, double) anchorForGrab(Vector3 d, double lx, double ly, double distanceM) {
  final g = Vector3(lx, ly, distanceM);
  final dd = d.normalized() * g.length;
  // Pitch: ly cos P + r sin P = D.y.
  final rho = math.sqrt(ly * ly + distanceM * distanceM);
  final pitch = math.asin((dd.y / rho).clamp(-1.0, 1.0)) - math.atan2(ly, distanceM);
  // Yaw: the pitched grab point (lx, _, zl) turned onto (D.x, D.z).
  final zl = -ly * math.sin(pitch) + distanceM * math.cos(pitch);
  final yaw = math.atan2(dd.x, dd.z) - math.atan2(lx, zl);
  return (yaw, pitch);
}

/// A ray's point at [radius] from the origin, for a ray starting inside
/// that sphere: where a held window's grab point goes.
Vector3? rayAtRadius(Vector3 origin, Vector3 dir, double radius) {
  final d = dir.normalized();
  final b = origin.dot(d);
  final c = origin.dot(origin) - radius * radius;
  final disc = b * b - c;
  if (disc < 0) return null;
  final t = -b + math.sqrt(disc);
  if (t <= 0) return null;
  return origin + d * t;
}
