import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'input.dart';
import 'platform/channels.dart';
import 'spatial.dart';

/// Where the head pose comes from right now.
enum SpatialState {
  /// Rotation only: the game rotation vector; the position stays where
  /// tracking last left it.
  rotationOnly,

  /// ARCore is running but not tracking yet (or lost it): rotation only
  /// meanwhile, with the HUD hint to move the phone slowly.
  searching,

  /// ARCore tracks: 6DoF, the head has a real position in metres.
  tracking,
}

/// The head pose: ARCore's 6DoF camera pose when it tracks, else the game
/// rotation vector (rotation only), the two joined so nothing on screen
/// jumps when one takes over from the other.
///
/// The phone lies in the headset in landscape, so the camera looks along the
/// device's -Z axis and the screen's up is the device's +X (rotation 90) or
/// -X (rotation 270). Yaw and pitch are the camera's direction in the
/// world; roll is the tilt of the screen's up vector around that direction.
class HeadTracker {
  HeadTracker(this.hub, {this.displayRotation = 1});

  final InputHub hub;

  /// Surface rotation of the display: 1 is ROTATION_90, 3 is ROTATION_270.
  int displayRotation;

  /// Positive flips the roll sign if the first phone session shows it inverted.
  double rollSign = 1;

  /// While ARCore tracks, windows are drawn with the pose of the camera
  /// frame the passthrough shows (true: they stay on the room exactly and
  /// step with it at the camera's rate), or with the 120 Hz rotation sensor
  /// turned onto ARCore's heading (false: smoother, can swim against the
  /// room by one camera frame of motion).
  bool syncToFrame = true;

  /// The default since 2026-11-17 (`sync=warp`): the windows are drawn with
  /// the newest rotation sensor sample (at ARCore's position) on every
  /// display frame, and the passthrough, a camera frame older, is turned by
  /// the rotation since its capture ([passthroughPose]) so the room and the
  /// windows agree at the display rate, not the camera's 30 Hz.
  bool warpPassthrough = false;

  /// No ARCore frame for this long while tracking means ARCore stopped
  /// delivering: the rotation sensor takes over.
  int arStaleUs = 400000;

  /// Pose gating (2026-11-17, "the windows must never jump"): ARCore's
  /// poses move the windows only after this many tracking frames in a row
  /// (at 30 fps, 15 is half a second), at the start and after every loss;
  /// until then the view turns with the gyro and the position holds.
  int stableFrames = 1;

  /// A tracked pose that moves the head more than this per camera frame
  /// (6 cm at 30 fps is 1.8 m/s, past a brisk walk) is not used; five in a
  /// row count as a loss. 0 = no gate.
  double maxStepM = 0;

  /// When tracking is accepted again and ARCore's position is this far from
  /// the held one, the world is re-anchored silently so nothing on screen
  /// moves (ARCore relocalised into a shifted map). 0 = never.
  double reanchorM = 0;

  /// A return to tracking whose heading differs from the held one by more
  /// than this (degrees) re-anchors too (a reset map can come back at the
  /// same place but turned). 0 = never.
  double reanchorDeg = 0;

  /// ARCore's capture times and the rotation sensor's should be one clock
  /// (elapsedRealtime); one test read frames 72 ms in the future of
  /// the newest sensor sample. A capture time not between 0 and 500 ms
  /// behind the newest sample is placed [fallbackAgeUs] behind it instead
  /// (for the passthrough's warp and the heading correction), and counted.
  int fallbackAgeUs = 60000;
  int clockFallbacks = 0;

  /// A camera frame's capture time on the sensor's clock (see [fallbackAgeUs]).
  int sensorTimeOf(int captureUs) {
    if (_history.isEmpty) return captureUs;
    final newest = _history.last.timestampUs;
    final age = newest - captureUs;
    if (age >= 0 && age <= 500000) return captureUs;
    clockFallbacks++;
    return newest - fallbackAgeUs;
  }

  int _stable = 0;

  /// Zero-velocity update (in one test, seated, ARCore in a
  /// dim room walked the head 7.5 m away while it said "tracking"): while
  /// [motion] says the head is still, ARCore's translation is not used (the
  /// position holds, the rotation is ARCore's); what it moved goes into the
  /// world's alignment instead ([ArPoseAligner.shift]), so the head never
  /// moves in the app's world. Moving, a step faster than [maxStepM] per
  /// camera frame is taken out the same way. Off: ARCore's translation as
  /// before.
  bool get holdWhileStill => _hold;
  set holdWhileStill(bool v) {
    // Switched on: the turning bound starts from where the head is then,
    // not from where it was before the hold was off.
    if (v && !_hold) _restPos = null;
    _hold = v;
  }

  bool _hold = true;
  final StillDetector motion = StillDetector();

  /// On every return to tracking the world is re-anchored on the held pose
  /// (the gyro-carried rotation, the held position), whatever the distance:
  /// a returned pose never moves the head, only motion after it does. Off:
  /// only past [reanchorM] / [reanchorDeg], then eased ([blendUs]).
  bool holdOnReturn = true;

  /// The translation taken out so far (held still, jumps, the leash, the
  /// re-anchors), as a vector in the app's world (metres), and the head's
  /// accepted translation path (metres; what a walk adds up to).
  Vector3 offset = Vector3.zero();
  double acceptedPathM = 0;

  /// The accepted translation while the phone did not feel still (moving,
  /// or no motion sensors), for the log.
  double walkedPathM = 0;

  /// Translation not used, by reason, with the time (sensor us) and length
  /// (m), for the per-minute metrics.
  final List<(int, double, String)> _rejections = [];
  double rejectedM = 0;
  int stillFrames = 0;
  int movingFrames = 0;

  /// Called when the leash corrects the frame (the window, how far it had
  /// grown, the correction).
  void Function(String windowId, double grewM, double walkedM, Vector3 shift)? onLeash;

  /// Frames not used (settling or jumps), for the log and the metrics.
  int gatedFrames = 0;
  int reanchors = 0;

  /// After a loss, the pose eases from the one the rotation sensor carried
  /// to ARCore's over this long (us; 0 jumps at once), so World windows do
  /// not jump when tracking returns (2026-11-17).
  int blendUs = 300000;

  /// Called when a return to tracking re-anchors the world (the jump, m).
  void Function(double jumpM)? onReanchor;

  /// Called when tracking returns with the drift the blend corrects: the
  /// position (m) and the yaw (rad) between the held pose and ARCore's.
  void Function(double positionM, double yawRad, String why)? onDrift;

  // The blend: the held pose minus ARCore's at the moment tracking returned.
  int _blendStartUs = 0;
  double _dYaw = 0, _dPitch = 0, _dRoll = 0, _dx = 0, _dy = 0, _dz = 0;

  final ArPoseAligner aligner = ArPoseAligner(mount: Vector3(-0.044, 0.020, 0.080));

  /// The current source, for the HUD hint and the log.
  final ValueNotifier<SpatialState> state = ValueNotifier(SpatialState.rotationOnly);

  /// ARCore's last failure reason while not tracking.
  String? failure;

  /// Called on every change of [state] with the reason (logged by the app).
  void Function(SpatialState from, SpatialState to, String why)? onStateChange;

  StreamSubscription<Map<String, dynamic>>? _sub;
  double? _yaw0;

  /// Added to the sensor's yaw so that it carries on from ARCore's heading.
  double _yawOffset = 0;
  final List<HeadPose> _history = [];
  final List<HeadPose> _arHistory = [];
  HeadPose? _lastAr;
  bool _arRunning = false;
  int samples = 0;
  double rateHz = 0;
  int _rateCount = 0;
  int _rateStartUs = 0;
  int arFrames = 0;
  double arHz = 0;
  int _arCount = 0;
  int _arRateStartUs = 0;
  int losses = 0;

  /// The last position tracking gave (kept through a loss).
  Vector3 position = Vector3.zero();

  void start() {
    _sub ??= HeadChannel.poses().listen(_onSample, onError: (Object _) {});
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
  }

  /// Makes the current direction the new straight ahead. With 6DoF this
  /// turns the room's frame about the head (every World window turns with
  /// it), as the rotation-only recentre always did.
  void recenter() {
    final a = _lastAr;
    if (state.value == SpatialState.tracking && a != null) {
      aligner.turn(-a.yaw, headPositionOf(a));
      _arHistory.clear();
      _lastAr = a.copyWith(yaw: 0);
      _yawOffset -= a.yaw;
      // Now, not at the next sample: the Home View is placed at the gaze
      // right after (one action, DI recenter), with any sync mode.
      hub.head.value = syncToFrame ? _lastAr! : hub.head.value.copyWith(yaw: 0);
      return;
    }
    _yaw0 = null;
    _yawOffset = 0;
    hub.head.value = hub.head.value.copyWith(yaw: 0);
  }

  /// The pose the windows are drawn with: the passthrough frame's pose while
  /// ARCore tracks (or the sensor's, see [syncToFrame]), else the rotation
  /// [latencyUs] old (the camera image's age).
  HeadPose drawPose(int latencyUs) {
    final a = _lastAr;
    if (warpPassthrough) {
      final now = _history.isEmpty ? hub.head.value : _history.last;
      if (state.value == SpatialState.tracking && a != null) {
        final b = blended(a);
        return now.copyWith(x: b.x, y: b.y, z: b.z, positional: true);
      }
      return now;
    }
    if (state.value == SpatialState.tracking && syncToFrame && a != null) return blended(a);
    return poseAgo(latencyUs);
  }

  /// The head's rotation when the camera frame on screen was taken, on the
  /// same sensor as [drawPose] (so only the rotation between the two shows):
  /// the newest ARCore frame's capture time while tracking, else the
  /// passthrough's own latency ago. Null when the history has no sample.
  HeadPose? passthroughPose(int latencyUs) {
    final a = _lastAr;
    final tUs = state.value == SpatialState.tracking && a != null
        ? sensorTimeOf(a.timestampUs)
        : (_history.isEmpty ? 0 : _history.last.timestampUs - latencyUs);
    return _interpolate(_history, tUs, 1 << 40);
  }

  /// ARCore is running (true) or stopped (false; rotation only).
  void setArRunning(bool on, {String why = ''}) {
    if (on == _arRunning) return;
    _arRunning = on;
    if (!on) {
      if (state.value == SpatialState.tracking) _continueSensorFrom(_lastAr);
      _setState(SpatialState.rotationOnly, why.isEmpty ? 'arcore stopped' : why);
    } else if (state.value == SpatialState.rotationOnly) {
      _setState(SpatialState.searching, why.isEmpty ? 'arcore started' : why);
    }
  }

  /// One ARCore frame from the camera module. [nowUs] is when it arrived
  /// (the stale check); its own timestamp by default.
  void onArFrame(ArFrame f, {int? nowUs}) {
    if (!_arRunning) setArRunning(true);
    final current = state.value == SpatialState.tracking ? (_lastAr ?? hub.head.value) : _sensorNow(f.timestampUs);
    final rebasesBefore = aligner.rebases;
    var p = aligner.convert(f, current);
    if (p == null) _stable = 0;
    if (p == null) {
      failure = f.failure;
      if (state.value == SpatialState.tracking) {
        losses++;
        _continueSensorFrom(_lastAr);
        _setState(SpatialState.searching, 'lost: ${f.failure ?? f.tracking}');
      } else if (state.value == SpatialState.rotationOnly) {
        _setState(SpatialState.searching, 'not tracking yet: ${f.failure ?? f.tracking}');
      }
      return;
    }
    failure = null;
    if (state.value != SpatialState.tracking) {
      // Settling: tracking again, but not yet trusted.
      _stable++;
      if (_stable < stableFrames) {
        gatedFrames++;
        failure = 'settling';
        return;
      }
      // Accepted. The world is re-anchored so that ARCore's pose lands on
      // the one held (the rotation the gyro carried, the position held):
      // nothing on screen moves at the return ([holdOnReturn]); without it,
      // only when ARCore's map moved past [reanchorM] / [reanchorDeg].
      final held = hub.head.value;
      final heldPos = Vector3(held.x, held.y, held.z);
      final dYawDeg = _wrap(p.yaw - held.yaw).abs() * 180 / math.pi;
      final jump = (headPositionOf(p) - heldPos).length;
      final far = reanchorM > 0 && jump > reanchorM;
      final turned = reanchorDeg > 0 && dYawDeg > reanchorDeg;
      final any = holdOnReturn && (jump > 0.001 || dYawDeg > 0.05);
      if (_lastAr != null && (far || turned || any)) {
        final before = headPositionOf(p);
        final q = aligner.realign(f, held.copyWith(timestampUs: f.timestampUs));
        if (q != null) {
          p = q;
          offset += headPositionOf(q) - before;
          reanchors++;
          onReanchor?.call(jump);
        }
      }
    } else {
      p = _gateStep(p);
    }
    final wasTracking = state.value == SpatialState.tracking;
    _lastAr = p;
    _lastArArrivedUs = nowUs ?? f.timestampUs;
    position = headPositionOf(p);
    _arHistory.add(p);
    while (_arHistory.length > 90) {
      _arHistory.removeAt(0);
    }
    arFrames++;
    _arCount++;
    if (_arRateStartUs == 0) _arRateStartUs = p.timestampUs;
    if (p.timestampUs - _arRateStartUs >= 1000000) {
      arHz = _arCount * 1e6 / (p.timestampUs - _arRateStartUs);
      _arCount = 0;
      _arRateStartUs = p.timestampUs;
    }
    if (!wasTracking) {
      // The pose drawn until now (the rotation sensor from ARCore's last
      // pose, at its last position) against ARCore's: eased out over
      // [blendUs] instead of a jump.
      final held = hub.head.value;
      _dYaw = _wrap(held.yaw - p.yaw);
      _dPitch = held.pitch - p.pitch;
      _dRoll = held.roll - p.roll;
      _dx = held.x - p.x;
      _dy = held.y - p.y;
      _dz = held.z - p.z;
      _blendStartUs = p.timestampUs;
      final drift = math.sqrt(_dx * _dx + _dy * _dy + _dz * _dz);
      final why = aligner.rebases > rebasesBefore ? 'tracking again in a new ARCore world (re-anchored)' : 'tracking';
      _setState(SpatialState.tracking, why);
      if (losses > 0) onDrift?.call(drift, _dYaw, why);
    }
    // The sensor's yaw follows ARCore's heading: fully at the start of
    // tracking, smoothed after (the two clocks' jitter stays out).
    final s = _interpolate(_history, sensorTimeOf(p.timestampUs), 40000);
    if (s != null) _yawOffset += _wrap(p.yaw - s.yaw) * (wasTracking ? 0.1 : 1.0);
    if (syncToFrame) hub.head.value = blended(p);
  }

  /// [p] with what is left of the recovery blend added.
  HeadPose blended(HeadPose p) {
    if (_blendStartUs == 0 || blendUs <= 0) return p;
    final t = (p.timestampUs - _blendStartUs) / blendUs;
    if (t >= 1 || t < 0) {
      if (t >= 1) _blendStartUs = 0;
      return p;
    }
    final k = 1 - t;
    return p.copyWith(
      yaw: _wrap(p.yaw + _dYaw * k),
      pitch: p.pitch + _dPitch * k,
      roll: p.roll + _dRoll * k,
      x: p.x + _dx * k,
      y: p.y + _dy * k,
      z: p.z + _dz * k,
    );
  }

  int _lastArArrivedUs = 0;

  /// The head speed a tracked step may have (m/s): [maxStepM] per camera
  /// frame at 30 fps (6 cm: 1.8 m/s); 0 no limit.
  double get maxSpeedMs => maxStepM <= 0 ? double.infinity : maxStepM / 0.0334;

  /// The sensor's newest time (us), for the motion state.
  int get _sensorNowUs => _history.isEmpty ? 0 : _history.last.timestampUs;

  /// The motion state now.
  Motion get motionNow => motion.at(_sensorNowUs);

  /// ARCore's step since the last tracked frame, kept or taken out: held
  /// still ([holdWhileStill] and [motion] still) nothing moves the head; a
  /// step faster than [maxSpeedMs] is a jump and is taken out too. What is
  /// taken out shifts the world's alignment, so the frames after continue
  /// from the held position.
  HeadPose _gateStep(HeadPose p) {
    final last = _lastAr;
    if (last == null) return p;
    final lastPos = headPositionOf(last);
    final d = headPositionOf(p) - lastPos;
    final dt = math.max(1e-3, (p.timestampUs - last.timestampUs) / 1e6);
    final m = motionNow;
    // Walking: the phone feels a step (or no motion sensor says otherwise).
    final walking = m == Motion.unknown || (m == Motion.moving && motion.accRms >= motion.moveAcc);
    if (m == Motion.still) {
      stillFrames++;
    } else {
      movingFrames++;
    }
    _restPos ??= lastPos.clone();
    var keep = d;
    String? why;
    if (d.length / dt > maxSpeedMs) {
      keep = Vector3.zero();
      why = 'jump';
      gatedFrames++;
    } else if (holdWhileStill && m == Motion.still) {
      keep = Vector3.zero();
      why = 'still';
    } else if (holdWhileStill && !walking) {
      // Turning the head without a step: the head's centre moves on the
      // neck, a few centimetres; it may not leave [restRadiusM] around
      // where the last walk ended.
      final to = lastPos + d;
      final off = to - _restPos!;
      if (off.length > restRadiusM) {
        keep = _restPos! + off.normalized() * restRadiusM - lastPos;
        why = 'turning';
      }
    }
    if (walking) _restPos = lastPos + keep;
    final drop = d - keep;
    acceptedPathM += keep.length;
    if (m != Motion.still) walkedPathM += keep.length;
    if (why == null || drop.length2 < 1e-12) return p;
    aligner.shift(-drop);
    offset -= drop;
    rejectedM += drop.length;
    _rejections.add((p.timestampUs, drop.length, why));
    while (_rejections.isNotEmpty && p.timestampUs - _rejections.first.$1 > 60000000) {
      _rejections.removeAt(0);
    }
    final q = lastPos + keep;
    return p.copyWith(x: q.x, y: q.y, z: q.z);
  }

  /// Not walking, the head's centre stays within this of where the last walk
  /// ended (m): a seated head turns on the neck, it does not travel.
  double restRadiusM = 0.15;
  Vector3? _restPos;

  /// Translation not used in the last minute (cm), by any reason.
  double get rejectedCmLastMinute {
    final now = _lastAr?.timestampUs ?? 0;
    var sum = 0.0;
    for (final r in _rejections) {
      if (now - r.$1 <= 60000000) sum += r.$2;
    }
    return sum * 100;
  }

  /// Moves the head by [d] in the app's world without moving any window:
  /// the leash's correction of drift (the frame, never the window).
  void correctFrame(Vector3 d) {
    aligner.shift(d);
    offset += d;
    position += d;
    HeadPose sh(HeadPose p) => p.copyWith(x: p.x + d.x, y: p.y + d.y, z: p.z + d.z);
    final a = _lastAr;
    if (a != null) _lastAr = sh(a);
    for (var i = 0; i < _arHistory.length; i++) {
      _arHistory[i] = sh(_arHistory[i]);
    }
    for (var i = 0; i < _history.length; i++) {
      _history[i] = sh(_history[i]);
    }
    hub.head.value = sh(hub.head.value);
  }

  /// The leash's check (the app calls it a few times a second): [leash]
  /// against the World windows; a correction is applied and reported.
  void checkLeash(DriftLeash leash, List<({String id, Object anchor, Vector3 centre})> windows) {
    if (state.value != SpatialState.tracking) return;
    final head = headPositionOf(hub.head.value);
    final c = leash.check(windows, head, motion.walkAllowanceM);
    if (c == null) return;
    correctFrame(c.shift);
    _restPos = headPositionOf(hub.head.value);
    onLeash?.call(c.id, c.grewM, c.walkedM, c.shift);
  }

  HeadPose _sensorNow(int tUs) => _interpolate(_history, tUs, 1 << 40) ?? hub.head.value;

  void _setState(SpatialState to, String why) {
    final from = state.value;
    if (from == to) return;
    state.value = to;
    onStateChange?.call(from, to, why);
  }

  /// The rotation sensor carries on from [p] (its yaw and position).
  void _continueSensorFrom(HeadPose? p) {
    if (p == null) return;
    position = headPositionOf(p);
    final s = _interpolate(_history, p.timestampUs, 1 << 40);
    if (s != null) _yawOffset += _wrap(p.yaw - s.yaw);
  }

  void _onSample(Map<String, dynamic> e) {
    final m = (e['m'] as List).map((v) => (v as num).toDouble()).toList();
    final tUs = ((e['t'] as num).toInt() / 1000).round();
    final acc = e['acc'], gyr = e['gyr'];
    if (acc is num && gyr is num) motion.add(acc.toDouble(), gyr.toDouble(), tUs);
    final (yawAbs, pitch, roll) = poseFromSensor(m, displayRotation: displayRotation, rollSign: rollSign);
    _yaw0 ??= yawAbs;
    _onRotation(HeadPose(yaw: yawAbs - _yaw0!, pitch: pitch, roll: roll, timestampUs: tUs));
  }

  /// Yaw (from the sensor's own reference), pitch and roll of the headset
  /// from the rotation sensor's matrix [m] (row major, device to world). The
  /// native compositor ports this line for line (PoseMath.yawPitchRoll).
  static (double, double, double) poseFromSensor(List<double> m, {int displayRotation = 1, double rollSign = 1}) {
    // Columns of R are the device axes in world coordinates.
    final fx = -m[2], fy = -m[5], fz = -m[8]; // device -Z
    final sign = displayRotation == 3 ? -1.0 : 1.0;
    final ux = sign * m[0], uy = sign * m[3], uz = sign * m[6]; // device +X or -X
    final yawAbs = math.atan2(fx, fy);
    final pitch = math.asin(fz.clamp(-1.0, 1.0));
    // Roll: the screen's up against the world vertical, seen along the forward axis.
    final hLen = math.sqrt(fx * fx + fy * fy);
    double roll;
    if (hLen < 1e-4) {
      roll = 0;
    } else {
      // World up projected perpendicular to forward.
      final dot = fz; // forward . worldUp
      final vx = -fx * dot, vy = -fy * dot, vz = 1 - fz * dot;
      final vLen = math.sqrt(vx * vx + vy * vy + vz * vz);
      final wx = vx / vLen, wy = vy / vLen, wz = vz / vLen;
      // Right = forward x worldUpPerp.
      final rx = fy * wz - fz * wy, ry = fz * wx - fx * wz, rz = fx * wy - fy * wx;
      roll = rollSign * math.atan2(ux * rx + uy * ry + uz * rz, ux * wx + uy * wy + uz * wz);
    }
    return (yawAbs, pitch, roll);
  }

  /// A rotation sample from the sensor (yaw from its own start), turned
  /// onto the app's heading and put at the tracked position.
  void _onRotation(HeadPose raw) {
    final tUs = raw.timestampUs;
    if (state.value == SpatialState.tracking && _lastArArrivedUs != 0 && tUs - _lastArArrivedUs > arStaleUs) {
      // ARCore stopped delivering frames without saying so.
      losses++;
      _stable = 0;
      _continueSensorFrom(_lastAr);
      _setState(SpatialState.searching, 'no arcore frame for ${((tUs - _lastArArrivedUs) / 1000).round()} ms');
    }
    final pose = raw.copyWith(yaw: _wrap(raw.yaw + _yawOffset), x: position.x, y: position.y, z: position.z, positional: false);
    _history.add(pose);
    while (_history.length > 240) {
      _history.removeAt(0);
    }
    samples++;
    _rateCount++;
    if (_rateStartUs == 0) _rateStartUs = tUs;
    if (tUs - _rateStartUs >= 1000000) {
      rateHz = _rateCount * 1e6 / (tUs - _rateStartUs);
      _rateCount = 0;
      _rateStartUs = tUs;
    }
    if (state.value == SpatialState.tracking) {
      if (syncToFrame) return;
      // Smooth: the sensor's rotation (on ARCore's heading) at ARCore's position.
      final a = _lastAr;
      hub.head.value = a == null ? pose : pose.copyWith(x: a.x, y: a.y, z: a.z, positional: true);
      return;
    }
    hub.head.value = pose;
  }

  /// A rotation sample through the sensor's path (tests): [raw]'s yaw is the
  /// sensor's own, before the heading correction.
  @visibleForTesting
  void addRotation(HeadPose raw) => _onRotation(raw);

  static double _wrap(double a) {
    var y = a;
    while (y > math.pi) {
      y -= 2 * math.pi;
    }
    while (y < -math.pi) {
      y += 2 * math.pi;
    }
    return y;
  }

  /// The pose at [tUs] (elapsedRealtime microseconds, the clock of the
  /// sensor and of the camera's capture times), interpolated between the
  /// two samples around it; null when [tUs] is outside the history (more
  /// than 2 s old, or more than 40 ms past the newest sample). While ARCore
  /// tracks, its own frames (the hands' frames are the same camera frames)
  /// answer first.
  HeadPose? poseAt(int tUs) {
    if (state.value == SpatialState.tracking) {
      final a = _interpolate(_arHistory, tUs, 40000);
      if (a != null) return a;
      final s = _interpolate(_history, tUs, 40000);
      return s == null ? null : _withTracking(s);
    }
    return _interpolate(_history, tUs, 40000);
  }

  static HeadPose? _interpolate(List<HeadPose> h, int tUs, int aheadUs) {
    if (h.isEmpty) return null;
    final last = h.last;
    if (tUs >= last.timestampUs) return tUs - last.timestampUs <= aheadUs ? last : null;
    if (tUs < h.first.timestampUs) return null;
    for (var i = h.length - 1; i > 0; i--) {
      final a = h[i - 1], b = h[i];
      if (a.timestampUs <= tUs && tUs <= b.timestampUs) {
        final span = b.timestampUs - a.timestampUs;
        final f = span <= 0 ? 0.0 : (tUs - a.timestampUs) / span;
        var dy = b.yaw - a.yaw;
        if (dy > math.pi) dy -= 2 * math.pi;
        if (dy < -math.pi) dy += 2 * math.pi;
        return HeadPose(
          yaw: a.yaw + dy * f,
          pitch: a.pitch + (b.pitch - a.pitch) * f,
          roll: a.roll + (b.roll - a.roll) * f,
          timestampUs: tUs,
          x: a.x + (b.x - a.x) * f,
          y: a.y + (b.y - a.y) * f,
          z: a.z + (b.z - a.z) * f,
          positional: a.positional && b.positional,
        );
      }
    }
    return null;
  }

  /// Adds a sample directly as it is (replays and tests).
  void addSample(HeadPose pose) {
    _history.add(pose);
    while (_history.length > 240) {
      _history.removeAt(0);
    }
    hub.head.value = pose;
  }

  /// The pose [agoUs] before the newest sample, for drawing windows against
  /// a camera image that is that old.
  HeadPose poseAgo(int agoUs) {
    if (_history.isEmpty) return _lastAr ?? HeadPose.zero;
    final target = _history.last.timestampUs - agoUs;
    for (var i = _history.length - 1; i >= 0; i--) {
      if (_history[i].timestampUs <= target) return _withTracking(_history[i]);
    }
    return _withTracking(_history.first);
  }

  /// A sensor pose with ARCore's position while it tracks.
  HeadPose _withTracking(HeadPose p) {
    final a = _lastAr;
    if (state.value == SpatialState.tracking && a != null) return p.copyWith(x: a.x, y: a.y, z: a.z, positional: true);
    return p;
  }

  /// The last ARCore pose (null before the first tracked frame).
  HeadPose? get lastArPose => _lastAr;
}

/// The passthrough's late warp per drawn frame, for the metrics row
/// (`pt_fps`, `pt_warp_ms`, `pt_warp_deg`): how often it is drawn, how old the
/// camera frame is against the pose it is turned to, and how far it is
/// turned (medians over the last second).
class WarpStats {
  final List<int> _frameMs = [];
  final List<double> _ms = [];
  final List<double> _deg = [];

  void add(HeadPose drawn, HeadPose? captured, {int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    _frameMs.add(now);
    while (_frameMs.isNotEmpty && now - _frameMs.first > 1000) {
      _frameMs.removeAt(0);
    }
    if (captured == null) return;
    _ms.add((drawn.timestampUs - captured.timestampUs) / 1000);
    final dy = drawn.yaw - captured.yaw, dp = drawn.pitch - captured.pitch, dr = drawn.roll - captured.roll;
    _deg.add(math.sqrt(dy * dy + dp * dp + dr * dr) * 180 / math.pi);
    if (_ms.length > 240) _ms.removeAt(0);
    if (_deg.length > 240) _deg.removeAt(0);
  }

  double get fps => _frameMs.length.toDouble();

  static double? _median(List<double> v) {
    if (v.isEmpty) return null;
    final s = [...v]..sort();
    return s[s.length ~/ 2];
  }

  /// The row's figures, and a fresh window for the next second.
  Map<String, Object?> take() {
    double? r1(double? v) => v == null ? null : (v * 10).round() / 10;
    final out = {'pt_fps': fps, 'pt_warp_ms': r1(_median(_ms)), 'pt_warp_deg': r1(_median(_deg))};
    _ms.clear();
    _deg.clear();
    return out;
  }
}
