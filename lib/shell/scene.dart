import 'dart:math' as math;
import 'dart:ui';

import 'package:vector_math/vector_math_64.dart' show Matrix4, Vector3;

import '../core/input.dart';
import '../core/spatial.dart';
import '../core/viewer.dart';
import '../core/viewport_calibration.dart';
import '../core/window_manager.dart';

/// An extra shift of the head in the world, metres (x right, y up, z
/// forward), added to the pose's own position (ARCore's 6DoF position, or
/// zero with rotation only); the look tests move it to show the parallax.
typedef HeadPositionM = ({double x, double y, double z});

const HeadPositionM headAtOrigin = (x: 0, y: 0, z: 0);

/// A window as a plane in the world projected into one eye: its four
/// corners in eye px (top left, top right, bottom right, bottom left).
class WindowQuad {
  const WindowQuad(this.corners);

  final List<Offset> corners;

  Offset get topLeft => corners[0];
  Offset get topRight => corners[1];
  Offset get bottomRight => corners[2];
  Offset get bottomLeft => corners[3];

  /// The bounding rectangle, for hit registries and the HUD.
  Rect get bounds {
    var l = double.infinity, t = double.infinity, r = -double.infinity, b = -double.infinity;
    for (final c in corners) {
      l = math.min(l, c.dx);
      t = math.min(t, c.dy);
      r = math.max(r, c.dx);
      b = math.max(b, c.dy);
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  /// The transform that maps [local] (a rectangle in the window's own
  /// logical px) onto this quad: a planar homography, so the window and
  /// everything laid out in its plane (bar, ornaments) foreshortens and
  /// converges the way a real panel does.
  Matrix4 homographyFrom(Rect local) {
    final src = <Offset>[local.topLeft, local.topRight, local.bottomRight, local.bottomLeft];
    final h = solveHomography(src, corners);
    // Rows: [a b 0 c] [d e 0 f] [0 0 1 0] [g h 0 1]; Matrix4 is column major.
    return Matrix4(h[0], h[3], 0, h[6], h[1], h[4], 0, h[7], 0, 0, 1, 0, h[2], h[5], 0, 1);
  }

  /// Solves u = (a x + b y + c) / (g x + h y + 1), v = (d x + e y + f) /
  /// (g x + h y + 1) for the four correspondences; returns [a..h].
  static List<double> solveHomography(List<Offset> src, List<Offset> dst) {
    final m = List<List<double>>.generate(8, (_) => List<double>.filled(9, 0));
    for (var i = 0; i < 4; i++) {
      final x = src[i].dx, y = src[i].dy, u = dst[i].dx, v = dst[i].dy;
      m[2 * i] = [x, y, 1, 0, 0, 0, -x * u, -y * u, u];
      m[2 * i + 1] = [0, 0, 0, x, y, 1, -x * v, -y * v, v];
    }
    // Gauss-Jordan elimination with partial pivoting.
    for (var col = 0; col < 8; col++) {
      var pivot = col;
      for (var r = col + 1; r < 8; r++) {
        if (m[r][col].abs() > m[pivot][col].abs()) pivot = r;
      }
      final tmp = m[col];
      m[col] = m[pivot];
      m[pivot] = tmp;
      final p = m[col][col];
      if (p.abs() < 1e-12) continue;
      for (var r = 0; r < 8; r++) {
        if (r == col) continue;
        final f = m[r][col] / p;
        if (f == 0) continue;
        for (var c = col; c < 9; c++) {
          m[r][c] -= f * m[col][c];
        }
      }
    }
    return [for (var i = 0; i < 8; i++) m[i][8] / m[i][i]];
  }
}

/// Where things go in one eye: the camera image, a window at its anchor, a
/// hand landmark. Everything is logical px in the eye's half of the screen.
///
/// Windows are planes in the world: a window's anchor gives its centre on a
/// sphere of radius `distanceM` around the start pose, and the plane faces
/// the sphere's centre, which is where the wearer was when it was placed
/// or moved. From then on the plane stays put; every frame projects its
/// corners through the head pose for each eye (the eye offset gives the
/// parallax between the eyes), so a window seen from the side foreshortens
/// and converges like a panel on a wall. Nothing is billboarded.
class SceneGeometry {
  SceneGeometry({
    required this.eyeSize,
    required this.viewer,
    required this.screen,
    required this.stereo,
    required this.cameraAspect,
    required this.cameraHfovDeg,
    required this.fillPassthrough,
    this.cameraCalibration,
    this.lensCorrection = true,
    this.uiDegPerPt = kUiDegPerPt,
    this.hudDegPerPt = kHudDegPerPt,
  }) : cameraFrustum = false {
    if (stereo) {
      final (l, r) = EyePlacement.stereoPair(viewer, screen, lensCorrection: lensCorrection, eye: eyeSize);
      left = l;
      right = r;
    } else {
      left = right = EyePlacement.mono(viewer, screen);
    }
    final trueWidth = 2 * left.pxPerTan * math.tan(cameraHfovDeg * math.pi / 360);
    final coverWidth = math.max(eyeSize.width, eyeSize.height * cameraAspect);
    // In the headset the room is always at its true angular size (the
    // camera's field of view covers the same angle of the eye's view, so
    // everything placed in it is true to scale too); filling the eye is
    // only for the phone held in the hand.
    _cameraWidth = fillPassthrough && !stereo ? math.max(trueWidth, coverWidth) : trueWidth;
    focalPx = (_cameraWidth / 2) / math.tan(cameraHfovDeg * math.pi / 360);
  }

  /// Independent geometry mode. Not enabled by the app until both native
  /// presentation and input adopt its scene generation together.
  final bool cameraFrustum;

  SceneGeometry._fromCameraFrustum(SceneGeometry base, double focal)
      : eyeSize = base.eyeSize,
        viewer = base.viewer,
        screen = base.screen,
        stereo = base.stereo,
        cameraAspect = base.cameraAspect,
        cameraHfovDeg = base.cameraHfovDeg,
        fillPassthrough = base.fillPassthrough,
        cameraCalibration = base.cameraCalibration,
        lensCorrection = base.lensCorrection,
        uiDegPerPt = base.uiDegPerPt,
        hudDegPerPt = base.hudDegPerPt,
        cameraFrustum = true {
    EyePlacement monoView(EyePlacement e) => EyePlacement(
      axis: e.axis, pxPerTan: focal, towardNoseTan: 0, left: e.left,
      band: e.band, warp: e.warp,
    );
    left = monoView(base.left);
    right = monoView(base.right);
    focalPx = focal;
    _cameraWidth = 2 * focal * math.tan(cameraHfovDeg * math.pi / 360);
  }

  /// Build a camera-centred scene without changing the physical lens mask.
  /// Not a camera-only zoom. The changed focal applies to every world ray.
  /// The caller must obtain accepted calibration and use a renderer capable
  /// of evaluating the rays outside its finite UI buffer before activation.
  SceneGeometry? tryCameraFrustum({required double maxScale}) {
    final calibration = cameraCalibration;
    if (!stereo || cameraFrustum || calibration == null ||
        !maxScale.isFinite || maxScale < 1) {
      return null;
    }
    final extents = <EyeRayBounds>[];
    for (final isLeft in [true, false]) {
      final e = eye(isLeft), b = band(isLeft), w = warp(isLeft);
      if (!(b.left < e.axis.dx && b.right > e.axis.dx &&
            b.top < e.axis.dy && b.bottom > e.axis.dy)) {
        return null;
      }
      if (w != null &&
          (![w.k1, w.k2, w.scale, w.lensPx].every((v) => v.isFinite) ||
           w.k1 < 0 || w.k2 < 0 || w.scale <= 0 || w.lensPx <= 0 ||
           w.axis != e.axis)) {
        return null;
      }
      final p = [
        for (final q in [b.topLeft, b.topRight, b.bottomLeft, b.bottomRight])
          (w?.sourceFor(q) ?? q) - e.axis,
      ];
      if (p.any((q) => !q.dx.isFinite || !q.dy.isFinite)) return null;
      extents.add((
        left: p.map((q) => q.dx).reduce(math.min),
        top: p.map((q) => q.dy).reduce(math.min),
        right: p.map((q) => q.dx).reduce(math.max),
        bottom: p.map((q) => q.dy).reduce(math.max),
      ));
    }
    final f = calibration.coveringFocal(
      extents, minimum: focalPx, maximum: focalPx * maxScale,
    );
    return f == null ? null : SceneGeometry._fromCameraFrustum(this, f);
  }

  double viewEyeOffsetM(bool isLeft) =>
      stereo && !cameraFrustum ? (isLeft ? -viewer.interLensM / 2 : viewer.interLensM / 2) : 0;

  final Size eyeSize;
  final ViewerProfile viewer;
  final ScreenGeometry screen;
  final bool stereo;
  final double cameraAspect;
  final double cameraHfovDeg;
  final bool fillPassthrough;
  final ViewportCalibration? cameraCalibration;

  /// The lens pre-distortion (stereo only); off draws linear at the axis's
  /// scale.
  final bool lensCorrection;
  final double uiDegPerPt;
  final double hudDegPerPt;
  late final EyePlacement left;
  late final EyePlacement right;

  /// Px per tan unit at which the room is drawn; windows use the same, so a
  /// 0.5 m window at 1 m looks as wide as 0.5 m of room at 1 m.
  late final double focalPx;
  late final double _cameraWidth;

  /// The visible band of an eye (eye px), or the whole eye in mono.
  Rect band(bool isLeft) => eye(isLeft).band ?? Offset.zero & eyeSize;

  /// The lens correction of an eye, or null (mono, or switched off).
  LensWarp? warp(bool isLeft) => eye(isLeft).warp;

  /// Head-locked layout: eye px per point of a control, and of the HUD.
  double get uiPxPerPt => focalPx * math.tan(uiDegPerPt * math.pi / 180);
  double get hudPxPerPt => focalPx * math.tan(hudDegPerPt * math.pi / 180);

  /// A head-locked direction ([yawDeg] right, [pitchDeg] up of straight
  /// ahead) at the HUD plane's depth, in eye px.
  Offset headLocked(bool isLeft, double yawDeg, double pitchDeg) =>
      projectDirection(isLeft, yawDeg * math.pi / 180, pitchDeg * math.pi / 180, 0, viewer.hudPlaneM);

  /// The angle in degrees an eye px of the left eye is at, right and up of
  /// straight ahead (at the HUD plane's depth).
  (double, double) headLockedAngle(Offset leftEyePx) {
    final xs = (leftEyePx.dx - left.axis.dx) / focalPx - left.towardNoseTan;
    final ys = (left.axis.dy - leftEyePx.dy) / focalPx;
    return (math.atan(xs) * 180 / math.pi, math.atan(ys) * 180 / math.pi);
  }

  /// The room is placed at this depth for the eye offset.
  static const roomDepthM = 2.0;

  EyePlacement eye(bool isLeft) => isLeft ? left : right;

  /// Where the camera image is drawn, centred on the eye's axis.
  Rect cameraRect(bool isLeft) {
    final e = eye(isLeft);
    final c = e.project(0, 0, distanceM: roomDepthM, viewer: viewer);
    if (stereo && cameraCalibration != null) {
      final q = cameraCalibration!.eyeRect(e.axis.dx, e.axis.dy, focalPx, (c.dx - e.axis.dx) / focalPx);
      if (q != null) return Rect.fromLTWH(q.left, q.top, q.width, q.height);
    }
    return legacyCameraRect(isLeft);
  }

  /// Stock viewport contract, independent from capture calibration.
  Rect legacyCameraRect(bool isLeft) {
    final e = eye(isLeft);
    final c = e.project(0, 0, distanceM: roomDepthM, viewer: viewer);
    final h = _cameraWidth / cameraAspect;
    return Rect.fromCenter(center: c, width: _cameraWidth, height: h);
  }

  /// A camera point (normalised) in eye px.
  Offset cameraPoint(bool isLeft, Offset normalised) {
    final r = cameraRect(isLeft);
    return Offset(r.left + normalised.dx * r.width, r.top + normalised.dy * r.height);
  }

  /// Eye px to the normalised camera point (for the gaze cursor in the image).
  Offset toCameraPoint(bool isLeft, Offset eyePx) {
    final r = cameraRect(isLeft);
    return Offset((eyePx.dx - r.left) / r.width, (eyePx.dy - r.top) / r.height);
  }

  /// A direction relative to the head, as yaw and pitch offsets, to eye px.
  Offset projectDirection(bool isLeft, double dYaw, double dPitch, double roll, double distanceM) {
    final e = eye(isLeft);
    final cy = math.cos(dYaw);
    if (cy <= 0.05) return const Offset(-1e6, -1e6);
    var x = math.tan(dYaw);
    var y = math.tan(dPitch) / cy;
    if (roll != 0) {
      final c = math.cos(-roll), s = math.sin(-roll);
      final rx = x * c - y * s;
      final ry = x * s + y * c;
      x = rx;
      y = ry;
    }
    final nose = e.towardNoseTan == 0 ? 0.0 : e.towardNoseTan * viewer.hudPlaneM / distanceM;
    // The room's own px per tan unit, so windows and room agree.
    return Offset(e.axis.dx + (x + nose) * focalPx, e.axis.dy - y * focalPx);
  }

  // World geometry ---------------------------------------------------------

  /// The unit direction of an anchor: yaw positive to the right, pitch
  /// positive up, in the world frame (x right, y up, z forward).
  static Vector3 directionOf3(double yaw, double pitch) =>
      Vector3(math.sin(yaw) * math.cos(pitch), math.sin(pitch), math.cos(yaw) * math.cos(pitch));

  /// The head's rotation: yaw about the world's up axis, then pitch, then
  /// roll about the line of sight. Column major, as vector_math stores it.
  static Matrix4 headRotation(HeadPose pose) {
    final cy = math.cos(pose.yaw), sy = math.sin(pose.yaw);
    final cp = math.cos(pose.pitch), sp = math.sin(pose.pitch);
    final cr = math.cos(pose.roll), sr = math.sin(pose.roll);
    // Ry(yaw): forward (0,0,1) -> (sin yaw, 0, cos yaw).
    final ry = Matrix4(cy, 0, -sy, 0, 0, 1, 0, 0, sy, 0, cy, 0, 0, 0, 0, 1);
    // Rx(pitch): forward -> (0, sin pitch, cos pitch), so looking up brings
    // a window placed above to the centre.
    final rx = Matrix4(1, 0, 0, 0, 0, cp, -sp, 0, 0, sp, cp, 0, 0, 0, 0, 1);
    // Rz(roll) about the line of sight, positive clockwise as the wearer sees
    // it: the head's right goes down.
    final rz = Matrix4(cr, -sr, 0, 0, sr, cr, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1);
    return ry * rx * rz;
  }

  /// A world point into one eye's px, or null when it is behind the eye.
  Offset? projectWorld(bool isLeft, Vector3 p, HeadPose pose, {HeadPositionM headM = headAtOrigin}) {
    final e = eye(isLeft);
    final rt = headRotation(pose)..transpose();
    // The eye sits half the lens distance to the side of the head's centre.
    final eyeOffset = viewEyeOffsetM(isLeft);
    final q = rt.transformed3(Vector3(p.x - headM.x - pose.x, p.y - headM.y - pose.y, p.z - headM.z - pose.z));
    q.x -= eyeOffset;
    if (q.z <= 0.05) return null;
    return Offset(e.axis.dx + q.x / q.z * focalPx, e.axis.dy - q.y / q.z * focalPx);
  }

  /// The late rotation warp of the passthrough (2026-11-17): the camera
  /// image was taken with the head at [captured]; the eye is drawn with the
  /// head at [drawn]. The map (in eye px) that moves the image to
  /// where the room is now: three points of the image at the room's depth,
  /// put in the world with the captured rotation and projected with the
  /// drawn one (the same projection the windows use, so the room and the
  /// windows agree), as a homography. Rotation only: both at the drawn
  /// position. Identity when the two rotations agree.
  Matrix4 passthroughWarp(bool isLeft, HeadPose drawn, HeadPose captured) {
    if (drawn.yaw == captured.yaw && drawn.pitch == captured.pitch && drawn.roll == captured.roll) return Matrix4.identity();
    final cap = captured.copyWith(x: drawn.x, y: drawn.y, z: drawn.z);
    final r = headRotation(cap);
    final head = Vector3(drawn.x, drawn.y, drawn.z);
    Offset? at(Vector3 local, HeadPose pose) => projectWorld(isLeft, r.transformed3(local)..add(head), pose);
    // Four points of the image at the room's depth (top left, top right,
    // bottom right, bottom left): a homography, exact for a rotation.
    const h = 0.6;
    final pts = [Vector3(-h, h, roomDepthM), Vector3(h, h, roomDepthM), Vector3(h, -h, roomDepthM), Vector3(-h, -h, roomDepthM)];
    final from = [for (final p in pts) at(p, cap)];
    final to = [for (final p in pts) at(p, drawn)];
    if (from.contains(null) || to.contains(null)) return Matrix4.identity();
    const unit = Rect.fromLTWH(0, 0, 1, 1);
    final hFrom = WindowQuad([for (final o in from) o!]).homographyFrom(unit);
    final hTo = WindowQuad([for (final o in to) o!]).homographyFrom(unit);
    final inv = Matrix4.tryInvert(hFrom);
    if (inv == null) return Matrix4.identity();
    return hTo * inv;
  }

  /// The four corners of a plane in the world: centred [distanceM] along
  /// the anchor's direction, facing the sphere's centre, [widthM] by
  /// [heightM], shifted by [rightM] and [downM] within its own plane.
  /// [frame] places the whole plane in the world (the window's frame for
  /// its anchor mode, [worldFrameOf]); null is the world itself.
  static List<Vector3> planeCorners(WindowAnchor a, double widthM, double heightM, {double rightM = 0, double downM = 0, RigidFrame? frame}) {
    final cy = math.cos(a.yaw), sy = math.sin(a.yaw);
    final cp = math.cos(a.pitch), sp = math.sin(a.pitch);
    final centre = directionOf3(a.yaw, a.pitch)..scale(a.distanceM);
    final u = Vector3(cy, 0, -sy); // the plane's right
    final v = Vector3(-sy * sp, cp, -cy * sp); // the plane's up
    final c = centre + u * rightM - v * downM;
    final hw = widthM / 2, hh = heightM / 2;
    final local = [
      c - u * hw + v * hh,
      c + u * hw + v * hh,
      c + u * hw - v * hh,
      c - u * hw - v * hh,
    ];
    if (frame == null || frame.isIdentity) return local;
    return [for (final p in local) frame.apply(p)];
  }

  /// A plane in the world projected into one eye, or null when any corner
  /// is behind the eye.
  WindowQuad? planeQuad(
    bool isLeft,
    WindowAnchor a,
    double widthM,
    double heightM,
    HeadPose pose, {
    double rightM = 0,
    double downM = 0,
    HeadPositionM headM = headAtOrigin,
    RigidFrame? frame,
  }) {
    final corners = <Offset>[];
    for (final p in planeCorners(a, widthM, heightM, rightM: rightM, downM: downM, frame: frame)) {
      final o = projectWorld(isLeft, p, pose, headM: headM);
      if (o == null) return null;
      corners.add(o);
    }
    return WindowQuad(corners);
  }

  /// The window's quad in eye px for the head pose given.
  WindowQuad? windowQuad(bool isLeft, WindowState w, HeadPose pose, {HeadPositionM headM = headAtOrigin}) =>
      planeQuad(isLeft, w.anchor, w.widthM, w.heightM, pose, headM: headM, frame: windowFrame(w, pose));

  /// The window's frame in the world for its anchor mode and the pose.
  static RigidFrame windowFrame(WindowState w, HeadPose pose) => worldFrameOf(w.anchorMode, w.anchor.frame, pose);

  /// The window's bounding rectangle in eye px for the head pose given (the
  /// quad's bounds; far off screen when the window is behind the eye).
  Rect windowRect(bool isLeft, WindowState w, HeadPose pose, {HeadPositionM headM = headAtOrigin}) =>
      windowQuad(isLeft, w, pose, headM: headM)?.bounds ?? const Rect.fromLTWH(-1e6, -1e6, 1, 1);

  /// Converts a drag in eye px to the yaw and pitch change of an anchor at
  /// [distanceM].
  (double, double) dragToAngles(Offset deltaPx) => (math.atan(deltaPx.dx / focalPx), -math.atan(deltaPx.dy / focalPx));

  /// The gaze cursor: straight ahead on the eye's axis.
  Offset gazeCursor(bool isLeft) => eye(isLeft).project(0, 0, distanceM: 1.2, viewer: viewer);

  /// The direction of an eye px in the left eye, as yaw and pitch offsets
  /// from the head, for placing a new window where the pointer is.
  (double, double) directionOf(Offset leftEyePx, {double distanceM = 1.2}) {
    final e = left;
    final nose = e.towardNoseTan == 0 ? 0.0 : e.towardNoseTan * viewer.hudPlaneM / distanceM;
    final x = (leftEyePx.dx - e.axis.dx) / focalPx - nose;
    final y = (e.axis.dy - leftEyePx.dy) / focalPx;
    return (math.atan(x), math.atan(y));
  }
}
