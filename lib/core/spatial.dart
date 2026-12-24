import 'dart:math' as math;

import 'package:vector_math/vector_math_64.dart' show Matrix3, Vector3;

import 'input.dart';

/// Where things are in the room: the head's pose with a position, the
/// rigid frames windows are placed in, the three anchor modes, and the
/// conversion from ARCore's camera pose.
///
/// Frames, metres, right handed, the same as hand_geometry.dart:
/// - head: x right, y up, z forward, origin between the eyes;
/// - world: x right, y up (gravity), z forward at the start pose. With 6DoF
///   tracking the head moves in it; without, the head stays at the origin.

/// How a window holds its place (my request 2026-11-16, per window,
/// World by default).
///
/// - [world]: at a fixed place in the room. Walking to it makes it bigger,
///   walking around it shows it from the side, turning away leaves it
///   behind.
/// - [follow]: keeps its direction and distance from the wearer's body and
///   travels with them as they walk (fixed in direction, follows position:
///   the rotation-only behaviour of the first builds).
/// - [screen]: head-locked, pinned in the view where it was placed; it
///   stays in front of them when they turn around.
///
/// Switching keeps the window where it is at that moment, so it never
/// jumps (the window's world frame is the same before and after).
enum AnchorMode {
  world,
  follow,
  screen;

  /// Parses 'world', 'follow', 'screen' (also 'room', 'body', 'head',
  /// 'view', 'pin'); null for anything else.
  static AnchorMode? parse(String s) => switch (s.trim().toLowerCase()) {
        'world' || 'room' || 'place' => AnchorMode.world,
        'follow' || 'body' => AnchorMode.follow,
        'screen' || 'head' || 'view' || 'pin' || 'pinned' => AnchorMode.screen,
        _ => null,
      };
}

/// A rotation and a translation: p_out = R p + t. Immutable.
class RigidFrame {
  RigidFrame(Matrix3 rotation, Vector3 translation)
      : _r = Matrix3.copy(rotation),
        _t = Vector3.copy(translation);

  RigidFrame.translation(double x, double y, double z)
      : _r = Matrix3.identity(),
        _t = Vector3(x, y, z);

  static final RigidFrame identity = RigidFrame(Matrix3.identity(), Vector3.zero());

  /// The head's frame in the world: head coordinates to world coordinates.
  factory RigidFrame.ofHead(HeadPose pose) => RigidFrame(headRotation(pose), Vector3(pose.x, pose.y, pose.z));

  final Matrix3 _r;
  final Vector3 _t;

  Matrix3 get rotation => Matrix3.copy(_r);
  Vector3 get translation => Vector3.copy(_t);

  Vector3 apply(Vector3 p) => _r.transformed(p)..add(_t);
  Vector3 applyDir(Vector3 d) => _r.transformed(d);

  /// this after [other]: (this * other).apply(p) == this.apply(other.apply(p)).
  RigidFrame operator *(RigidFrame other) => RigidFrame(_r * other._r, _r.transformed(other._t)..add(_t));

  RigidFrame inverse() {
    final rt = Matrix3.copy(_r)..transpose();
    return RigidFrame(rt, -(rt.transformed(_t)));
  }

  bool get isIdentity {
    for (var i = 0; i < 9; i++) {
      if ((_r.storage[i] - (i % 4 == 0 ? 1 : 0)).abs() > 1e-12) return false;
    }
    return _t.length2 < 1e-24;
  }

  List<double> toList() => [..._r.storage, ..._t.storage];

  static RigidFrame? fromList(List<num>? v) {
    if (v == null || v.length != 12) return null;
    final d = [for (final x in v) x.toDouble()];
    return RigidFrame(Matrix3.fromList(d.sublist(0, 9)), Vector3(d[9], d[10], d[11]));
  }

  @override
  String toString() =>
      'RigidFrame(t ${_t.x.toStringAsFixed(3)}, ${_t.y.toStringAsFixed(3)}, ${_t.z.toStringAsFixed(3)}; yaw ${(math.atan2(_r.entry(0, 2), _r.entry(2, 2)) * 180 / math.pi).toStringAsFixed(1)} deg)';
}

/// The head's rotation: yaw about up, then pitch, then roll about the line of
/// sight (the same as SceneGeometry.headRotation and headRotation3).
Matrix3 headRotation(HeadPose pose) {
  final cy = math.cos(pose.yaw), sy = math.sin(pose.yaw);
  final cp = math.cos(pose.pitch), sp = math.sin(pose.pitch);
  final cr = math.cos(pose.roll), sr = math.sin(pose.roll);
  final ry = Matrix3(cy, 0, -sy, 0, 1, 0, sy, 0, cy);
  final rx = Matrix3(1, 0, 0, 0, cp, -sp, 0, sp, cp);
  final rz = Matrix3(cr, -sr, 0, sr, cr, 0, 0, 0, 1);
  return ry * rx * rz;
}

/// Yaw, pitch and roll of a head rotation (the inverse of [headRotation]).
(double, double, double) anglesOfRotation(Matrix3 r) {
  // Forward is the third column, right the first.
  final fx = r.entry(0, 2), fy = r.entry(1, 2), fz = r.entry(2, 2);
  final yaw = math.atan2(fx, fz);
  final pitch = math.asin(fy.clamp(-1.0, 1.0));
  // Roll: the head's right against the right it would have without roll.
  final cy = math.cos(yaw), sy = math.sin(yaw);
  final cp = math.cos(pitch), sp = math.sin(pitch);
  final rightFlat = Vector3(cy, 0, -sy);
  final upFlat = Vector3(-sy * sp, cp, -cy * sp);
  final right = Vector3(r.entry(0, 0), r.entry(1, 0), r.entry(2, 0));
  final roll = math.atan2(-right.dot(upFlat), right.dot(rightFlat));
  return (yaw, pitch, roll);
}

/// The head's position as a vector.
Vector3 headPositionOf(HeadPose p) => Vector3(p.x, p.y, p.z);

/// The window frame's place in the world for its mode and the head pose:
/// World is the stored frame itself; Follow is the stored frame carried
/// along with the head's position (not its turning); Screen is the stored
/// frame carried by the head's full pose.
RigidFrame worldFrameOf(AnchorMode mode, RigidFrame? stored, HeadPose pose) {
  final f = stored ?? RigidFrame.identity;
  return switch (mode) {
    AnchorMode.world => f,
    AnchorMode.follow => RigidFrame.translation(pose.x, pose.y, pose.z) * f,
    AnchorMode.screen => RigidFrame.ofHead(pose) * f,
  };
}

/// The stored frame that puts a window at [world] in [mode] for the head
/// pose: the inverse of [worldFrameOf]. Switching modes with the same pose
/// is then an identity (the window does not move).
RigidFrame storedFrameFor(AnchorMode mode, RigidFrame world, HeadPose pose) => switch (mode) {
      AnchorMode.world => world,
      AnchorMode.follow => RigidFrame.translation(-pose.x, -pose.y, -pose.z) * world,
      AnchorMode.screen => RigidFrame.ofHead(pose).inverse() * world,
    };

// ARCore ------------------------------------------------------------------------

/// One ARCore frame as the camera module sends it.
class ArFrame {
  const ArFrame({
    required this.tracking,
    required this.timestampUs,
    this.pose,
    this.failure,
    this.textureSeq = 0,
  });

  /// 'tracking', 'paused' or 'stopped'.
  final String tracking;

  /// The camera frame's capture time, elapsedRealtime microseconds.
  final int timestampUs;

  /// The display oriented camera pose, column major 4 x 4, ARCore's world
  /// (x right, y up, z backward at the session's start; the camera looks
  /// along its own -z), or null while not tracking.
  final List<double>? pose;

  /// ARCore's tracking failure reason when not tracking ('none',
  /// 'bad_state', 'insufficient_light', 'excessive_motion',
  /// 'insufficient_features', 'camera_unavailable').
  final String? failure;

  /// Which passthrough frame this is (counts the texture updates).
  final int textureSeq;

  bool get isTracking => tracking == 'tracking' && pose != null && pose!.length == 16;

  static ArFrame? fromMap(Map<Object?, Object?> m) {
    final t = m['t'];
    if (t is! num) return null;
    final p = m['pose'];
    return ArFrame(
      tracking: (m['tracking'] as String?) ?? 'stopped',
      timestampUs: (t.toDouble() / 1000).round(),
      pose: p is List ? [for (final v in p) (v as num).toDouble()] : null,
      failure: m['failure'] as String?,
      textureSeq: (m['seq'] as num?)?.toInt() ?? 0,
    );
  }
}

/// ARCore's camera pose in the app's world frame: z flipped (ARCore's z
/// points backward), so the camera's -z becomes forward. Returns the head
/// rotation and the camera's position.
(Matrix3, Vector3) arCameraToWorld(List<double> m, {double rollSign = 1}) {
  // Columns of the display oriented pose: the camera's x (screen right),
  // y (screen up) and z (out of the screen, toward the wearer) in ARCore's
  // world; the translation in the fourth column.
  Vector3 col(int c) => Vector3(m[c * 4], m[c * 4 + 1], -m[c * 4 + 2]);
  final right = col(0), up = col(1), back = col(2);
  final forward = -back;
  var r = Matrix3.columns(right, up, forward);
  if (rollSign < 0) {
    final (yaw, pitch, roll) = anglesOfRotation(r);
    r = headRotation(HeadPose(yaw: yaw, pitch: pitch, roll: -roll, timestampUs: 0));
  }
  return (r, Vector3(m[12], m[13], -m[14]));
}

/// Turns ARCore poses into head poses in the app's world, and keeps that
/// world continuous through tracking losses and resets.
///
/// The app's world is ARCore's (z flipped) after an alignment: a turn about
/// the vertical and a shift, chosen when tracking starts so that the head's
/// yaw and position carry on from the pose before it (no jump in anything
/// on screen). A short loss keeps the alignment (ARCore's world is the same
/// after it, so windows come back where they were; ARCore relocalises into
/// the same world within a session, so a long walk while lost is a real
/// walk). Only when [resetJumpM] is set (adb `spatial:set rebaseM=...`) does a
/// jump of the head by more than it across a loss count as a new world, and
/// the alignment is made again from the last good pose.
class ArPoseAligner {
  ArPoseAligner({this.mount, this.resetJumpM = double.infinity});

  /// Where the camera sits in the head frame (from the head centre). Its
  /// offset is taken off the camera's position so the head position is the
  /// point between the eyes.
  Vector3? mount;
  double resetJumpM;
  double rollSign = 1;

  /// The alignment: app world from ARCore world (z already flipped).
  RigidFrame? _align;
  RigidFrame? get alignment => _align;

  HeadPose? _lastGood;
  bool _lost = true;
  int rebases = 0;

  /// The head pose for an ARCore frame, or null when ARCore does not track.
  /// [fallback] is the pose the app has right now (rotation only, or the
  /// last 6DoF pose), which a new alignment continues from.
  HeadPose? convert(ArFrame f, HeadPose fallback) {
    if (!f.isTracking) {
      _lost = true;
      return null;
    }
    final (rAr, camAr) = arCameraToWorld(f.pose!, rollSign: rollSign);
    final m = mount;
    final headAr = m == null ? camAr : camAr - rAr.transformed(m);
    if (_align == null) {
      _align = _alignFor(rAr, headAr, fallback);
    } else if (_lost) {
      // Back from a loss: same world unless the head jumped.
      final before = _lastGood;
      final probe = _poseIn(_align!, rAr, headAr, f.timestampUs);
      if (before != null) {
        final jump = (headPositionOf(probe) - headPositionOf(before)).length;
        if (jump > resetJumpM) {
          _align = _alignFor(rAr, headAr, before);
          rebases++;
        }
      }
    }
    _lost = false;
    final out = _poseIn(_align!, rAr, headAr, f.timestampUs);
    _lastGood = out;
    return out;
  }

  /// Re-anchors silently: the alignment that puts this ARCore frame on
  /// [target] (the pose the app holds), so nothing on screen moves. Returns
  /// the frame's pose in the new alignment.
  HeadPose? realign(ArFrame f, HeadPose target) {
    if (!f.isTracking) return null;
    final (rAr, camAr) = arCameraToWorld(f.pose!, rollSign: rollSign);
    final m = mount;
    final headAr = m == null ? camAr : camAr - rAr.transformed(m);
    _align = _alignFor(rAr, headAr, target);
    rebases++;
    _lost = false;
    final out = _poseIn(_align!, rAr, headAr, f.timestampUs);
    _lastGood = out;
    return out;
  }

  /// Moves the app's world by [d] (metres): every later pose is shifted by
  /// it. Used to take a translation ARCore reports but the wearer did not
  /// make (held still, a jump, the leash) out of the head's position.
  void shift(Vector3 d) {
    final a = _align;
    if (a == null) return;
    _align = RigidFrame.translation(d.x, d.y, d.z) * a;
    final g = _lastGood;
    if (g != null) _lastGood = g.copyWith(x: g.x + d.x, y: g.y + d.y, z: g.z + d.z);
  }

  /// Turns the app's world by [angle] about the vertical through [about]
  /// (the recentre): positive turns the heading to the right.
  void turn(double angle, Vector3 about) {
    final a = _align;
    if (a == null) return;
    final c = math.cos(angle), s = math.sin(angle);
    final r = RigidFrame(Matrix3(c, 0, -s, 0, 1, 0, s, 0, c), Vector3.zero());
    final t = RigidFrame.translation(about.x, about.y, about.z);
    final back = RigidFrame.translation(-about.x, -about.y, -about.z);
    _align = t * r * back * a;
    final g = _lastGood;
    if (g != null) _lastGood = g.copyWith(yaw: g.yaw + angle);
  }

  /// Forgets the alignment (a new session); the next tracked frame aligns
  /// again from the pose the app has then.
  void reset() {
    _align = null;
    _lost = true;
  }

  static HeadPose _poseIn(RigidFrame a, Matrix3 rAr, Vector3 headAr, int tUs) {
    final r = a.rotation * rAr;
    final p = a.apply(headAr);
    final (yaw, pitch, roll) = anglesOfRotation(r);
    return HeadPose(yaw: yaw, pitch: pitch, roll: roll, timestampUs: tUs, x: p.x, y: p.y, z: p.z, positional: true);
  }

  /// The turn about the vertical and the shift that put ARCore's head pose
  /// on [target]'s yaw and position (pitch and roll are both gravity's, so
  /// they agree already).
  static RigidFrame _alignFor(Matrix3 rAr, Vector3 headAr, HeadPose target) {
    final (yawAr, _, _) = anglesOfRotation(rAr);
    final dy = target.yaw - yawAr;
    final c = math.cos(dy), s = math.sin(dy);
    final turn = Matrix3(c, 0, -s, 0, 1, 0, s, 0, c);
    final shifted = turn.transformed(headAr);
    return RigidFrame(turn, Vector3(target.x, target.y, target.z) - shifted);
  }
}

// Motion: still or moving ------------------------------------------------------

/// Whether the wearer's head is moving, from the phone's gravity-free
/// acceleration and its gyroscope (each an RMS over the last half second,
/// computed on the sensor thread: HeadSensors.kt). [unknown] when no motion
/// summary has come for [staleUs] (no such sensor, or a test without one):
/// the head tracker then trusts ARCore's translation as before.
enum Motion { unknown, still, moving }

class StillDetector {
  /// Still: the acceleration RMS under [stillAcc] (m/s^2) and the rotation
  /// RMS under [stillGyro] (rad/s) for [holdUs]. Moving again: either over
  /// [moveAcc] or 1.5 x [stillGyro]. Seated, the phone on the head reads
  /// about 0.05 to 0.15 m/s^2; walking 1 to 3 m/s^2.
  double stillAcc = 0.25;
  double moveAcc = 0.6;
  double stillGyro = 0.8;
  int holdUs = 500000;
  int staleUs = 1000000;

  double accRms = 0;
  double gyroRms = 0;
  int lastUs = 0;
  Motion _state = Motion.unknown;
  int? _quietSinceUs;

  /// The phone's own evidence of a walk, never ARCore's: the time the
  /// acceleration has stayed at or over [moveAcc] for over a second
  /// (a step cycle, not a head shake), in microseconds.
  int walkUs = 0;
  int? _loudSinceUs;

  /// How far a walk could have gone (m): [walkUs] at [walkSpeedMs]. Infinite
  /// before any summary (no motion sensors: no evidence either way).
  double walkSpeedMs = 2;
  double get walkAllowanceM => lastUs == 0 ? double.infinity : walkUs / 1e6 * walkSpeedMs;

  /// One summary (sensor time, microseconds).
  void add(double acc, double gyro, int tUs) {
    final prevUs = lastUs;
    if (acc >= moveAcc) {
      _loudSinceUs ??= tUs;
      if (prevUs != 0 && tUs - _loudSinceUs! >= 1000000) walkUs += math.min(tUs - prevUs, 100000);
    } else {
      _loudSinceUs = null;
    }
    accRms = acc;
    gyroRms = gyro;
    lastUs = tUs;
    final quiet = acc < stillAcc && gyro < stillGyro;
    final loud = acc > moveAcc || gyro > stillGyro * 1.5;
    if (_state == Motion.still) {
      if (loud) {
        _state = Motion.moving;
        _quietSinceUs = null;
      }
      return;
    }
    if (!quiet) {
      _state = Motion.moving;
      _quietSinceUs = null;
      return;
    }
    _quietSinceUs ??= tUs;
    _state = tUs - _quietSinceUs! >= holdUs ? Motion.still : Motion.moving;
  }

  /// The state at [tUs] (sensor time).
  Motion at(int tUs) => lastUs == 0 || tUs - lastUs > staleUs ? Motion.unknown : _state;
}

/// The last defence against drift: a World
/// window placed within [reachM] that ends more than [leashM] farther from
/// the head than when it was placed, while the head has not walked (its
/// accepted translation since then is under half the growth), is drift:
/// the frame is corrected (the head goes back to where it was at the
/// placement), never the window. The walk is the phone's own evidence
/// ([StillDetector.walkAllowanceM]), not ARCore's translation.
class DriftLeash {
  double leashM = 4;
  double reachM = 3;

  final Map<String, ({Object anchor, double d0, Vector3 head, double path})> _placed = {};

  /// One check: [windows] are the World windows now (id, the anchor object,
  /// the centre); [head] the head position; [pathM] how far the phone's
  /// motion sensors say a walk could have gone so far (infinite: no sensors,
  /// no correction). A window seen with a new anchor (placed or moved)
  /// is registered at its current distance. Returns the correction to add
  /// to the head position, or null.
  ({String id, Vector3 shift, double grewM, double walkedM})? check(
      List<({String id, Object anchor, Vector3 centre})> windows, Vector3 head, double pathM) {
    final ids = {for (final w in windows) w.id};
    _placed.removeWhere((id, _) => !ids.contains(id));
    if (!pathM.isFinite) {
      _placed.clear();
      return null;
    }
    ({String id, Vector3 shift, double grewM, double walkedM})? out;
    for (final w in windows) {
      final d = (w.centre - head).length;
      final e = _placed[w.id];
      if (e == null || !identical(e.anchor, w.anchor)) {
        _placed[w.id] = (anchor: w.anchor, d0: d, head: head.clone(), path: pathM);
        continue;
      }
      if (leashM <= 0 || e.d0 > reachM) continue;
      final grew = d - e.d0;
      final walked = pathM - e.path;
      if (grew > leashM && walked < grew / 2 && (out == null || grew > out.grewM)) {
        out = (id: w.id, shift: e.head - head, grewM: grew, walkedM: walked);
      }
    }
    return out;
  }
}
