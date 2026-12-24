import 'dart:math' as math;
import 'dart:ui';

import 'package:vector_math/vector_math_64.dart' show Matrix3, Vector3;

import 'hand_geometry.dart';
import 'hand_replay.dart';
import 'input.dart';

/// A synthetic hand: 21 joints of an adult right hand in its own frame
/// (metres, origin at the wrist, x toward the thumb, y along the fingers,
/// z out of the back of the hand), open or pinched, placed in the head frame
/// and seen through a pinhole camera mounted on the head, with the noise
/// MediaPipe adds. It stands in for the phone in the tests and, through
/// `hands:fake` (lib/app/fake_hands.dart), on the emulator, which has no hand
/// model. Recorded sessions replace it where they exist.
class SynthHand {
  static final List<Vector3> _open = [
    Vector3(0, 0, 0), // 0 wrist
    Vector3(0.022, 0.025, -0.012), // 1 thumb CMC
    Vector3(0.040, 0.045, -0.022), // 2 thumb MCP
    Vector3(0.052, 0.068, -0.030), // 3 thumb IP
    Vector3(0.060, 0.088, -0.035), // 4 thumb tip
    Vector3(0.028, 0.090, 0), // 5 index MCP
    Vector3(0.031, 0.130, -0.004), // 6
    Vector3(0.033, 0.153, -0.008), // 7
    Vector3(0.034, 0.172, -0.012), // 8 index tip
    Vector3(0.008, 0.095, 0), // 9 middle MCP
    Vector3(0.009, 0.135, -0.006),
    Vector3(0.009, 0.158, -0.012),
    Vector3(0.009, 0.176, -0.018),
    Vector3(-0.012, 0.090, 0), // 13 ring MCP
    Vector3(-0.014, 0.126, -0.008),
    Vector3(-0.015, 0.147, -0.016),
    Vector3(-0.016, 0.163, -0.022),
    Vector3(-0.030, 0.080, 0), // 17 little MCP
    Vector3(-0.034, 0.108, -0.008),
    Vector3(-0.036, 0.125, -0.015),
    Vector3(-0.038, 0.139, -0.021),
  ];

  /// The thumb and index joints with the tips touching (1.1 cm apart, as
  /// landmarks inside touching fingertips read). The tips meet a little
  /// below and in front of where their midpoint was with the hand open, so
  /// the pinch point moves about 1.3 cm while the fingers close (the
  /// displacement the rewind at press absorbs).
  static final Map<int, Vector3> _closed = {
    2: Vector3(0.042, 0.050, -0.026),
    3: Vector3(0.048, 0.085, -0.033),
    4: Vector3(0.049, 0.119, -0.0345),
    6: Vector3(0.032, 0.128, -0.012),
    7: Vector3(0.040, 0.137, -0.026),
    8: Vector3(0.045, 0.129, -0.0365),
  };

  /// Joints in the hand frame for a pinch amount 0 (open) to 1 (closed).
  static List<Vector3> joints(double pinch, {bool left = false}) {
    final p = pinch.clamp(0.0, 1.0);
    final out = <Vector3>[];
    for (var i = 0; i < 21; i++) {
      final c = _closed[i];
      final v = c == null ? _open[i].clone() : _open[i] + (c - _open[i]) * p;
      if (left) v.x = -v.x;
      out.add(v);
    }
    return out;
  }

  /// The pinch point (between the tips) of the open hand, hand frame: what
  /// the wearer aims with before closing the fingers.
  static Vector3 aimPinchPoint({bool left = false}) {
    final j = joints(0, left: left);
    return (j[4] + j[8]) * 0.5;
  }

  /// The hand frame to the head frame: fingers up and tipped [tiltDeg]
  /// away from the wearer, the back of the hand toward the camera, turned
  /// [twistDeg] about the vertical.
  static Matrix3 orientation({double tiltDeg = 30, double twistDeg = 0}) {
    final t = tiltDeg * math.pi / 180, w = twistDeg * math.pi / 180;
    // Columns: the hand's x, y, z in the head frame (right hand, seen from
    // behind: thumb to the wearer's left).
    final x = Vector3(-1, 0, 0);
    final y = Vector3(0, math.cos(t), math.sin(t));
    final z = x.cross(y);
    final base = Matrix3.columns(x, y, z);
    final cw = math.cos(w), sw = math.sin(w);
    final twist = Matrix3(cw, 0, -sw, 0, 1, 0, sw, 0, cw);
    return twist * base;
  }
}

/// Renders hands to tracker results at a fixed rate with a head pose per
/// frame, the way the phone would report them.
class TrackBuilder {
  TrackBuilder({
    required this.k,
    this.mount = const CameraMount(-0.044, 0.020, 0.080),
    this.hz = 30,
    int seed = 7,
    this.imageNoisePx = 0.0,
    this.worldNoiseM = 0.0,
    this.handScale = 1.0,
    this.startUs = 5000000000,
  })  : _rng = math.Random(seed),
        tUs = startUs;

  final CameraIntrinsics k;
  final CameraMount mount;
  final int hz;
  final double imageNoisePx;
  final double worldNoiseM;

  /// The wearer's hand against MediaPipe's average hand: MediaPipe reports
  /// the world landmarks of an average hand, so a bigger hand reads nearer.
  final double handScale;
  final int startUs;
  final math.Random _rng;
  int tUs;
  HeadPose head = HeadPose.zero;
  final List<HandFrame> frames = [];

  int get periodUs => 1000000 ~/ hz;

  double _gauss() {
    final u = 1 - _rng.nextDouble(), v = _rng.nextDouble();
    return math.sqrt(-2 * math.log(u)) * math.cos(2 * math.pi * v);
  }

  /// The head frame direction from the camera that a world point is seen
  /// along, and a point at [depthAlongRayM] from the camera on it.
  Vector3 aimPoint(Vector3 targetWorld, double depthAlongRayM, HeadPose pose) {
    final rt = headRotation3(pose)..transpose();
    // The sight ray starts at the head: the pinch point must be seen by the
    // camera along the direction the target has from the head.
    final dHead = rt.transformed(targetWorld).normalized();
    return mount.offset + dHead * depthAlongRayM;
  }

  /// One hand at one frame, placed so its open hand's pinch point is at
  /// [pinchHead] in the head frame (the hand stays put while the fingers
  /// close), pinch amount [pinch].
  RawHand hand({required Vector3 pinchHead, required double pinch, bool left = false, double tiltDeg = 30, double twistDeg = 0, double score = 0.96}) {
    final rot = SynthHand.orientation(tiltDeg: tiltDeg, twistDeg: twistDeg);
    final j = SynthHand.joints(pinch, left: left);
    final origin = pinchHead - rot.transformed(SynthHand.aimPinchPoint(left: left));
    final cam = <Vector3>[];
    for (final p in j) {
      final h = origin + rot.transformed(p) - mount.offset;
      cam.add(Vector3(h.x, -h.y, h.z));
    }
    final image = <Offset>[];
    for (final c in cam) {
      final n = k.project(c);
      image.add(Offset(n.dx + _gauss() * imageNoisePx / k.width, n.dy + _gauss() * imageNoisePx / k.height));
    }
    var centre = Vector3.zero();
    for (final c in cam) {
      centre += c;
    }
    centre.scale(1 / cam.length);
    final world = [
      for (final c in cam)
        (c - centre) / handScale + Vector3(_gauss() * worldNoiseM, _gauss() * worldNoiseM, _gauss() * worldNoiseM),
    ];
    return RawHand(label: left ? 'Left' : 'Right', score: score, image: image, world: world);
  }

  /// The camera-frame depth of the palm's centre (wrist and the index,
  /// middle and little knuckles) for a placement.
  double palmDepth({required Vector3 pinchHead, required double pinch, bool left = false, double tiltDeg = 30}) {
    final rot = SynthHand.orientation(tiltDeg: tiltDeg);
    final j = SynthHand.joints(pinch, left: left);
    final origin = pinchHead - rot.transformed(SynthHand.aimPinchPoint(left: left));
    var z = 0.0;
    for (final i in const [0, 5, 9, 17]) {
      z += (origin + rot.transformed(j[i]) - mount.offset).z;
    }
    return z / 4;
  }

  /// The camera-frame depth of the hand's centre for a placement.
  double handDepth({required Vector3 pinchHead, required double pinch, bool left = false, double tiltDeg = 30}) {
    final rot = SynthHand.orientation(tiltDeg: tiltDeg);
    final j = SynthHand.joints(pinch, left: left);
    final origin = pinchHead - rot.transformed(SynthHand.aimPinchPoint(left: left));
    var z = 0.0;
    for (final p in j) {
      z += (origin + rot.transformed(p) - mount.offset).z;
    }
    return z / j.length;
  }

  void emit(List<RawHand> hands, {int? latencyUs}) {
    frames.add(HandFrame(
      hands: hands,
      tMs: tUs ~/ 1000,
      width: k.width.toInt(),
      height: k.height.toInt(),
      captureUs: tUs,
      sentUs: tUs + (latencyUs ?? 28000),
      rateHz: hz.toDouble(),
      inferenceMs: 14,
      intrinsics: k,
      head: HeadPose(yaw: head.yaw, pitch: head.pitch, roll: head.roll, timestampUs: tUs),
    ));
    tUs += periodUs;
  }

  /// Holds one hand aimed at [target] for [ms] with pinch [pinch].
  void hold(Vector3 target, double ms, {double pinch = 0, double depth = 0.42, bool left = false}) {
    final n = (ms * hz / 1000).round();
    for (var i = 0; i < n; i++) {
      emit([hand(pinchHead: aimPoint(target, depth, head), pinch: pinch, left: left)]);
    }
  }

  /// Moves the aim from [from] to [to] (world points) over [ms], easing in
  /// and out, at pinch [pinch]; [headTo] turns the head along the way.
  void move(Vector3 from, Vector3 to, double ms, {double pinch = 0, double depth = 0.42, double? depthTo, HeadPose? headTo, bool left = false}) {
    final n = math.max(1, (ms * hz / 1000).round());
    final h0 = head;
    for (var i = 1; i <= n; i++) {
      final f = i / n;
      final e = f * f * (3 - 2 * f);
      if (headTo != null) {
        head = HeadPose(
          yaw: h0.yaw + (headTo.yaw - h0.yaw) * e,
          pitch: h0.pitch + (headTo.pitch - h0.pitch) * e,
          roll: h0.roll + (headTo.roll - h0.roll) * e,
          timestampUs: tUs,
        );
      }
      final target = from + (to - from) * e;
      final d = depth + ((depthTo ?? depth) - depth) * e;
      emit([hand(pinchHead: aimPoint(target, d, head), pinch: pinch, left: left)]);
    }
  }

  /// Closes or opens the pinch at [target] over [ms].
  void pinchTo(Vector3 target, double from, double to, double ms, {double depth = 0.42, bool left = false}) {
    final n = math.max(1, (ms * hz / 1000).round());
    for (var i = 1; i <= n; i++) {
      final p = from + (to - from) * i / n;
      emit([hand(pinchHead: aimPoint(target, depth, head), pinch: p, left: left)]);
    }
  }

  /// Approach, pinch and release at [target]: a tap.
  void tap(Vector3 target, {double depth = 0.42, double settleMs = 300, double holdMs = 130}) {
    hold(target, settleMs, depth: depth);
    pinchTo(target, 0, 1, 130, depth: depth);
    hold(target, holdMs, pinch: 1, depth: depth);
    pinchTo(target, 1, 0, 130, depth: depth);
    hold(target, 120, depth: depth);
  }

  /// A hand with the index tip at [tipWorld] (world frame), fingers open:
  /// a poke.
  RawHand handByTip(Vector3 tipWorld, {double tiltDeg = 30}) {
    final rt = headRotation3(head)..transpose();
    final tipHead = rt.transformed(tipWorld);
    final rot = SynthHand.orientation(tiltDeg: tiltDeg);
    final j = SynthHand.joints(0);
    final aim = tipHead - rot.transformed(j[8]) + rot.transformed(SynthHand.aimPinchPoint());
    return hand(pinchHead: aim, pinch: 0, tiltDeg: tiltDeg);
  }

  /// Moves the index tip from [from] to [to] (world) over [ms].
  void pokeMove(Vector3 from, Vector3 to, double ms) {
    final n = math.max(1, (ms * hz / 1000).round());
    for (var i = 1; i <= n; i++) {
      emit([handByTip(from + (to - from) * (i / n))]);
    }
  }

  /// No hand for [ms].
  void gap(double ms) {
    final n = (ms * hz / 1000).round();
    for (var i = 0; i < n; i++) {
      emit(const []);
    }
  }
}
