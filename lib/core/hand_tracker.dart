import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:vector_math/vector_math_64.dart' show Matrix3, Vector3;

import 'hand_geometry.dart';
import 'hand_replay.dart';
import 'hand_stats.dart';
import 'hand_tunables.dart';
import 'input.dart';
import 'spatial_input_fence.dart';
import 'one_euro.dart';
import 'synthetic_hand.dart' show SynthHand;
import 'platform/channels.dart';

/// Turns the tracker's landmarks into [HandState]s: each hand placed in 3D,
/// its pointer ray in the world at the frame's capture pose, and a pinch
/// with hysteresis, arming, debounce and a confidence gate.
///
/// The ray (sight mode, the default) starts at the head and passes through
/// the pinch point as the passthrough shows it: the image point is turned
/// into a direction with the same pinhole the passthrough is drawn with,
/// rotated into the world with the head pose at the frame's capture time.
/// So what lies behind the fingers in the headset is what the ray hits,
/// and the hand's depth plays no part in aiming. The hand's 3D position
/// (from the world landmarks and the lens intrinsics) gives the pinch in
/// metres, the poke and the push and pull of a held window.
class HandTracker {
  HandTracker(
    this.hub, {
    HandTunables? tunables,
    HeadPose? Function(int captureUs)? poseAtCapture,
    HeadPose Function()? fallbackPose,
    CameraIntrinsics Function(double width, double height)? drawIntrinsics,
    this.mount = const CameraMount(-0.044, 0.020, 0.080),
    int? Function()? nowUs,
    int Function()? passthroughLatencyMs,
    this.inputFence,
  })  : tunables = tunables ?? HandTunables(),
        poseAtCapture = poseAtCapture ?? ((_) => null),
        fallbackPose = fallbackPose ?? (() => hub.head.value),
        drawIntrinsics = drawIntrinsics ?? ((w, h) => CameraIntrinsics.fromHfov(75, w, h)),
        nowUs = nowUs ?? HandClock.instance.nowNativeUs,
        passthroughLatencyMs = passthroughLatencyMs ?? (() => 80);

  final InputHub hub;
  final HandTunables tunables;
  final SpatialInputFence? inputFence;

  /// The head pose at a capture time (elapsedRealtime microseconds), or null
  /// when unknown; [fallbackPose] is used then.
  HeadPose? Function(int captureUs) poseAtCapture;
  HeadPose Function() fallbackPose;

  /// The pinhole the passthrough is drawn with, for an image of this size.
  /// The pointer ray goes through it, so it matches the image the wearer sees.
  CameraIntrinsics Function(double width, double height) drawIntrinsics;
  CameraMount mount;

  /// Now on the capture clock, or null when the clocks are not synced.
  int? Function() nowUs;
  int Function() passthroughLatencyMs;

  /// Called when the device's lens first arrives with the hands (or changes).
  void Function(CameraIntrinsics lens)? onLens;

  StreamSubscription<Map<String, dynamic>>? _sub;
  HandFrame? Function(Map<String, dynamic>)? decodeViewportFrame;

  Timer? _liveSilence;
  bool _liveSuspended = false;
  // A conservative minimum for a totally silent live source; the existing
  // user dropout hold may extend it. Replays do not use a wall-clock timer.
  int get _liveGapMs => math.max(500, tunables.dropoutHoldMs);

  /// Cancel contacts, not camera calibration. Empty hands produce pointer
  /// cancels, never releases, in the existing PointerSynth.
  void cancelLiveContacts() {
    _liveSilence?.cancel();
    _liveSilence = null;
    _tracks.clear();
    if (hub.hands.value.isNotEmpty) hub.hands.value = const [];
  }

  /// Only used while a legacy camera is being explicitly stopped/started.
  /// Drop pending results before decoding them while ownership is absent.
  void suspendLiveContacts() {
    _liveSuspended = true;
    cancelLiveContacts();
  }

  void resumeLiveContacts() => _liveSuspended = false;

  /// Preserve the calibrated handoff's existing reset semantics.
  void resetViewportTracking() {
    deviceIntrinsics = null;
    cancelLiveContacts();
  }
  final List<_Track> _tracks = [];
  int _nextId = 1;

  double rateHz = 0;
  double inferenceMs = 0;
  int imageWidth = 0;
  int imageHeight = 0;
  int lastResultMs = 0;
  int emptyResults = 0;
  int rejectedResults = 0;
  int _lastLiveUs = 0;

  // Only gate live timestamps. Replays can legitimately seek backwards.
  void ingestLive(HandFrame f) {
    if (_liveSuspended || inputFence?.acceptsCapture(f.captureUs) == false) return;
    if (f.captureUs > 0) {
      if (f.captureUs <= _lastLiveUs) {
        rejectedResults++;
        return;
      }
      // Monotonic does not imply fresh: an overloaded producer may drain
      // several old frames in order. Those must not enact past gestures.
      final now = nowUs();
      if (now != null && now - f.captureUs > _liveGapMs * 1000) {
        rejectedResults++;
        cancelLiveContacts();
        _lastLiveUs = f.captureUs;
        return;
      }
      if (_lastLiveUs > 0 && f.captureUs - _lastLiveUs > _liveGapMs * 1000) {
        cancelLiveContacts();
      }
      _lastLiveUs = f.captureUs;
    }
    if (f.hands.isEmpty) emptyResults++;
    _ingest(f);
    _liveSilence?.cancel();
    _liveSilence = null;
    if (_sub != null && _tracks.isNotEmpty) {
      _liveSilence = Timer(Duration(milliseconds: _liveGapMs), cancelLiveContacts);
    }
  }
  int frames = 0;

  /// The lens as the device reports it (null until the camera sends it).
  CameraIntrinsics? deviceIntrinsics;

  /// Capture to state, microseconds, over the last frames.
  final LatencyWindow captureToState = LatencyWindow();

  /// Capture to result posted by Kotlin, microseconds.
  final LatencyWindow captureToSent = LatencyWindow();

  /// Pinch presses fired, for the false-positive count with idle hands.
  int presses = 0;

  /// Presses that fired by motion (fast closing that stopped) without the
  /// ratio crossing the threshold, and near-misses (armed fingers that
  /// dipped and opened again without a press).
  int motionPresses = 0;
  int nearMisses = 0;

  /// The press threshold (ratio) in force for a hand [depth] m from the
  /// camera.
  static double pressThreshold(HandTunables k, double? depth) => _Track.pressThreshold(k, depth);

  /// Called with each near-miss (min ratio, its 3D and image parts, depth,
  /// closing speed); the app logs it as a `gesture` row.
  void Function(Map<String, Object?> miss)? onPinchNearMiss;

  /// The pinch classifier's events with its switch on: each press with the detector that fired it (rule, model or both)
  /// and the probability, the classifier's near misses, and in shadow mode
  /// where it and the rule disagree. The app logs them as `gesture` rows.
  void Function(Map<String, Object?> e)? onPinchModel;

  /// The newest pinch probability and the detector of the last press (the
  /// Developer page's Hands lab).
  double? lastPinchP;
  String? lastPinchBy;

  /// Detection by distance (close hands), for the metrics row and the log.
  final HandDistanceStats distance = HandDistanceStats();

  void start() {
    _sub ??= HandsChannel.results().listen(
      (e) {
        if (_liveSuspended || inputFence?.permits() == false) return;
        final decode = decodeViewportFrame;
        final frame = decode == null ? HandFrame.fromChannelInView(e) : decode(e);
        if (frame != null) ingestLive(frame);
      },
      onError: (Object _) {},
    );
    unawaited(HandClock.instance.start());
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    _liveSuspended = false;
    cancelLiveContacts();
  }

  /// Feeds one tracker result (from the channel or a replay) and publishes
  /// the hands on [InputHub.hands].
  List<HandState> ingest(HandFrame f) {
    // Synthetic/replay input has no actual presentation lineage in tagged
    // mode. Legacy testing/replay remains unchanged.
    if (inputFence?.disposed == true || inputFence?.legacy == false) return const [];
    return _ingest(f);
  }

  List<HandState> _ingest(HandFrame f) {
    frames++;
    rateHz = f.rateHz > 0 ? f.rateHz : rateHz;
    inferenceMs = f.inferenceMs > 0 ? f.inferenceMs : inferenceMs;
    imageWidth = f.width > 0 ? f.width : imageWidth;
    imageHeight = f.height > 0 ? f.height : imageHeight;
    final lens = f.intrinsics;
    if (lens != null && _plausible(lens)) {
      final changed = deviceIntrinsics == null || (deviceIntrinsics!.fx - lens.fx).abs() > 1e-6 || deviceIntrinsics!.width != lens.width;
      deviceIntrinsics = lens;
      if (changed && lens.source != 'arcore-live-viewport') onLens?.call(lens);
    }
    lastResultMs = DateTime.now().millisecondsSinceEpoch;
    final tUs = f.timeUs;
    final pose = f.head ?? (f.captureUs != 0 ? poseAtCapture(f.captureUs) : null) ?? fallbackPose();
    final now = nowUs();
    final latency = now != null && f.captureUs != 0 ? now - f.captureUs : null;
    if (latency != null && latency > 0 && latency < 2000000) captureToState.add(latency);
    if (f.sentUs != 0 && f.captureUs != 0) captureToSent.add(f.sentUs - f.captureUs);

    final w = (f.width > 0 ? f.width : 640).toDouble();
    final h = (f.height > 0 ? f.height : 360).toDouble();
    final drawK = lens?.source == 'arcore-live-viewport'
        ? lens!.scaledTo(w, h)
        : drawIntrinsics(w, h);
    final metricK = deviceIntrinsics?.scaledTo(w, h) ?? drawK;
    final rot = headRotation3(pose);

    // Expire tracks that were absent in an earlier result before matching.
    // Otherwise a hand returning after the dropout hold inherits its old
    // contact. A slow but continuously observed hand is not a dropout;
    // entirely silent live sources have their own watchdog.
    final holdUs = tunables.dropoutHoldMs * 1000;
    _tracks.removeWhere((t) => t.missed && tUs - t.lastSeenUs > holdUs);

    // Match this frame's hands to the tracks by the palm centre in the
    // image; MediaPipe's label can flip, so it is only an attribute.
    final matched = <_Track>{};
    final assigned = List<_Track?>.filled(f.hands.length, null);
    final candidates = <(double, int, _Track)>[];
    final reliable = [for (final hand in f.hands) _reliable(hand, f.seen, tunables)];
    for (var i = 0; i < f.hands.length; i++) {
      if (!reliable[i]) continue;
      final c = _palmCentre(f.hands[i].image);
      if (c == null) continue;
      for (final t in _tracks) {
        candidates.add(((t.lastCentre - c).distance, i, t));
      }
    }
    candidates.sort((a, b) => a.$1.compareTo(b.$1));
    for (final (d, i, t) in candidates) {
      if (d > 0.25 || assigned[i] != null || matched.contains(t)) continue;
      assigned[i] = t;
      matched.add(t);
    }

    final out = <HandState>[];
    final fresh = <(int, double?)>[];
    for (var i = 0; i < f.hands.length; i++) {
      final raw = f.hands[i];
      if (!reliable[i]) continue;
      var t = assigned[i];
      if (t == null) {
        t = _Track(_nextId++, tunables);
        _tracks.add(t);
        matched.add(t);
      }
      t.missed = false;
      final s = t.update(raw, tUs, pose, rot, drawK, metricK, mount, tunables, latency, passthroughLatencyMs(), seen: f.seen);
      if (raw.model != null) _modelEvents(t, raw.model!, s);
      if (t.pressedThisFrame) presses++;
      if (t.pressedThisFrame && t.pressedByMotion) motionPresses++;
      final miss = t.nearMiss;
      if (miss != null) {
        nearMisses++;
        onPinchNearMiss?.call({'hand': t.id, ...miss});
      }
      out.add(s);
      fresh.add((s.id, s.depthM));
    }
    // Tracks not seen: a short dropout keeps the last state (a press is not
    // released by one lost frame); a long one ends the track.
    for (final t in _tracks.toList()) {
      if (matched.contains(t)) continue;
      // A low-quality observation is a dropout, not gesture evidence.
      // Keep an established press for its normal short hold, but never
      // bridge a contact/velocity decision across unobserved samples.
      t.noteMissing();
      final gap = tUs - t.lastSeenUs;
      if (gap <= holdUs && t.last != null) {
        out.add(t.last!);
      } else {
        _tracks.remove(t);
      }
    }
    distance.onFrame(padded: f.padded, hands: fresh);
    hub.hands.value = out;
    return out;
  }

  void _modelEvents(_Track t, HandModelOut m, HandState s) {
    if (m.pinchP != null) lastPinchP = m.pinchP;
    final mode = tunables.pinchModel;
    if (mode == 'rule' || m.pinchP == null) return;
    double r3(double? v) => v == null ? -1 : (v * 1000).round() / 1000;
    final base = {'hand': t.id, 'mode': mode, 'model': m.pinchModel, 'p': r3(m.pinchP), 'on': r3(m.pinchOn), 'ratio': r3(s.pinchRatio), 'src': m.src};
    if (mode == 'shadow') {
      if (m.pinchPress && !t.pressedThisFrame) onPinchModel?.call({...base, 'kind': 'shadow_model_only', 'rule_pinching': t.pinching});
      if (t.pressedThisFrame && !m.pinchDown) onPinchModel?.call({...base, 'kind': 'shadow_rule_only'});
      if (t.pressedThisFrame && m.pinchDown) onPinchModel?.call({...base, 'kind': 'shadow_both'});
    } else if (t.pressedThisFrame) {
      lastPinchBy = t.pinchBy;
      onPinchModel?.call({...base, 'kind': 'press', 'by': t.pinchBy, 'motion': t.pressedByMotion});
    }
    if (m.pinchNear != null && !t.pinching) onPinchModel?.call({...base, 'kind': 'near_miss', 'peak': r3(m.pinchNear)});
  }

  /// A lens the metric depth can trust: a field of view a phone camera has
  /// and a principal point near the image's centre.
  static bool _plausible(CameraIntrinsics k) =>
      k.hfovDeg > 30 &&
      k.hfovDeg < 120 &&
      (k.fx / k.fy - 1).abs() < 0.1 &&
      (k.cx / k.width - 0.5).abs() < 0.2 &&
      (k.cy / k.height - 0.5).abs() < 0.2;

  static bool _reliable(RawHand raw, Rect seen, HandTunables k) {
    final img = raw.image;
    if (img.length < 21 || !raw.score.isFinite || raw.score < k.minScore ||
        img.any((p) => !p.dx.isFinite || !p.dy.isFinite)) {
      return false;
    }
    final world = raw.world;
    if (world != null && (world.length < 21 ||
        world.any((p) => !p.x.isFinite || !p.y.isFinite || !p.z.isFinite))) {
      return false;
    }
    // Preserve the toolbar allowance for hands partially below the image.
    var inFrame = 0;
    for (final p in img) {
      if (p.dx >= seen.left && p.dx <= seen.right && p.dy >= seen.top && p.dy <= seen.bottom) inFrame++;
    }
    final mx = 0.05 * seen.width, my = 0.05 * seen.height;
    bool near(Offset p) => p.dx >= seen.left - mx && p.dx <= seen.right + mx &&
        p.dy >= seen.top - my && p.dy <= seen.bottom + my;
    return inFrame / img.length >= k.minInFrame || (near(img[Lm.thumbTip]) && near(img[Lm.indexTip]));
  }

  static Offset? _palmCentre(List<Offset> p) {
    if (p.length < 21) return null;
    return (p[Lm.wrist] + p[Lm.indexMcp] + p[Lm.middleMcp] + p[Lm.pinkyMcp]) / 4;
  }
}

class _Sample {
  _Sample(this.tUs, this.yaw, this.pitch, this.d);
  final int tUs;
  final double yaw, pitch, d;
}

/// One hand followed across frames: its filters and its pinch machine.
class _Track {
  _Track(this.id, HandTunables k)
      : _yaw = OneEuro(minCutoff: k.rayMinCutoffHz, beta: k.rayBeta, dCutoff: k.rayDCutoffHz),
        _pitch = OneEuro(minCutoff: k.rayMinCutoffHz, beta: k.rayBeta, dCutoff: k.rayDCutoffHz),
        _depth = OneEuro(minCutoff: k.depthMinCutoffHz, beta: k.depthBeta),
        _pinchF = OneEuro(minCutoff: k.pinchMinCutoffHz);

  final int id;
  final OneEuro _yaw, _pitch, _depth, _pinchF;
  final Map<int, OneEuro> _lmX = {}, _lmY = {};
  final List<_Sample> _history = [];
  int frames = 0;
  int lastSeenUs = 0;
  bool missed = false;
  Offset lastCentre = Offset.zero;
  HandState? last;
  int _leftVotes = 0, _rightVotes = 0;

  // Pinch machine.
  bool pinching = false;
  double _closedRatio = 0;
  // The last ratios and their times, newest last (at most 4).
  final List<(int, double)> _rs = [];
  double releaseAt = 0;
  bool armed = false;
  int? _openSinceUs;
  int _contactFrames = 0;
  WorldPoint? _contactAim;
  int _releaseFrames = 0;
  bool pressedThisFrame = false;
  bool pressedByMotion = false;

  // The pinch classifier: what fired this press
  // (rule, model or both), and whether the classifier was down during it.
  String? pinchBy;
  bool _modelDown = false;
  // The classifier's down episode already pressed (a press is latched per
  // episode, so a frame lost or under the gate does not lose it), and when
  // its output last came.
  bool _modelEpisodeUsed = false;
  int? _lastModelUs;
  Vector3? _pressDir;

  // The hand's size: the last per-frame estimates (metres).
  final List<double> _scales = [];

  // This frame's parts of the ratio and the thresholds in force, for the
  // near-miss trace.
  double? _r3, _r2;
  double _onNow = 0.30;
  double? _depthNow;

  // The near-miss watch: the lowest ratio of a dip that has not pressed, its
  // parts, and the fastest closing on the way down.
  double? _dipMin;
  double? _dipR3, _dipR2, _dipDepth, _dipOn;
  double _dipSpeed = 0;
  double _dipPeak = 0;
  int _dipAtUs = 0;
  int _lastMissUs = 0;
  Map<String, Object?>? nearMiss;

  void noteMissing() {
    missed = true;
    _history.clear();
    _rs.clear();
    _openSinceUs = null;
    _contactFrames = 0;
    _contactAim = null;
    _releaseFrames = 0;
    _dipMin = null;
  }

  HandState update(
    RawHand raw,
    int tUs,
    HeadPose pose,
    Matrix3 rot,
    CameraIntrinsics drawK,
    CameraIntrinsics metricK,
    CameraMount mount,
    HandTunables k,
    int? latencyUs,
    int passthroughMs, {
    Rect seen = const Rect.fromLTRB(0, 0, 1, 1),
  }) {
    frames++;
    pressedThisFrame = false;
    pressedByMotion = false;
    nearMiss = null;
    final dtGapUs = lastSeenUs == 0 ? 0 : tUs - lastSeenUs;
    lastSeenUs = tUs;
    final img = raw.image;
    lastCentre = (img[Lm.wrist] + img[Lm.indexMcp] + img[Lm.middleMcp] + img[Lm.pinkyMcp]) / 4;
    final label = raw.label.toLowerCase();
    if (label.startsWith('l')) _leftVotes++;
    if (label.startsWith('r')) _rightVotes++;
    // The camera looks away from the wearer, so MediaPipe's label is the
    // wearer's own hand without mirroring (to verify on the phone).
    final hand = _leftVotes == 0 && _rightVotes == 0
        ? Handedness.unknown
        : _leftVotes > _rightVotes
            ? Handedness.left
            : Handedness.right;

    // Only reliable observations reach this state machine.
    const quality = true;

    // The hand in 3D, camera frame.
    final world = raw.world?.map((p) => p * k.handScale).toList();
    Vector3? tCam = world != null ? HandSolve.translation(world, img, metricK) : null;
    if (tCam == null) {
      final z = HandSolve.depthFromSize(img, metricK, scale: k.handScale);
      if (z != null) tCam = metricK.rayCam(lastCentre) * z;
    }
    double? depth;
    Vector3? tipCam, pinchCam;
    if (tCam != null) {
      final zf = _depth.filter(tCam.z, tUs);
      depth = zf;
      final scaled = tCam * (zf / tCam.z);
      if (world != null) {
        tipCam = world[Lm.indexTip] + scaled;
        pinchCam = (world[Lm.indexTip] + world[Lm.thumbTip]) * 0.5 + scaled;
      } else {
        tipCam = metricK.rayCam(img[Lm.indexTip]) * zf;
        pinchCam = metricK.rayCam((img[Lm.indexTip] + img[Lm.thumbTip]) / 2) * zf;
      }
    }
    final headPos = Vector3(pose.x, pose.y, pose.z);
    Vector3 toWorld(Vector3 c) => rot.transformed(camToHead(c) + mount.offset)..add(headPos);

    // Pinch distance: in metres when the world landmarks come (the larger of
    // the 3D tip distance and the image distance at the hand's depth, since a
    // projection can only shorten it), else the 2D ratio to the palm.
    //
    // The ratio (the default machine): the same two distances over the
    // hand's own size, wrist to middle knuckle, in the same units: the 3D
    // tips over the 3D palm, and the image tips at this frame's own depth
    // (not the filtered one, which lags a hand moving toward the camera)
    // over the 3D palm. So the hand's size, its distance and MediaPipe's
    // depth scale all cancel: a hand 20 cm from the camera reads like one at
    // 60 cm.
    double d, on, off;
    final bool metric;
    double? ratio;
    if (world != null && depth != null) {
      final d3 = (world[Lm.thumbTip] - world[Lm.indexTip]).length;
      final a = metricK.rayCam(img[Lm.thumbTip]), b = metricK.rayCam(img[Lm.indexTip]);
      final d2 = (a - b).length * depth;
      d = math.max(d3, d2);
      on = k.pinchOnM;
      off = k.pinchOffM;
      metric = true;
      final palm = _handScale(world, k);
      final zNow = tCam?.z ?? depth;
      if (palm > 1e-4) {
        _r3 = d3 / palm;
        _r2 = (a - b).length * zNow / palm;
        ratio = k.pinchDistance == '3d' ? _r3 : math.max(_r3!, _r2!);
      }
    } else {
      final size = (img[Lm.wrist] - img[Lm.middleMcp]).distance;
      d = size > 1e-5 ? (img[Lm.thumbTip] - img[Lm.indexTip]).distance / size : 10;
      on = k.pinchOnRatio;
      off = k.pinchOffRatio;
      metric = false;
      ratio = d;
      _r3 = null;
      _r2 = null;
    }
    final useRatio = k.pinchMode != 'metres' && ratio != null;
    // The value the machine runs on, and its history (the rewind, the fast
    // press) in the same units.
    final dv = useRatio ? ratio : d;

    // The ray.
    final pinchImg = (img[Lm.thumbTip] + img[Lm.indexTip]) / 2;
    Vector3 origin;
    Vector3 dir;
    if (k.rayMode == 'arm' && pinchCam != null) {
      final shoulder = shoulderOf(hand, pose);
      final p = toWorld(pinchCam);
      origin = shoulder;
      dir = (p - shoulder).normalized();
    } else {
      origin = headPos;
      dir = rot.transformed(camToHead(drawK.rayCam(pinchImg)).normalized());
    }
    final (yawRaw, pitchRaw) = anglesOf(dir);
    if (dtGapUs > 300000) {
      _yaw.reset();
      _pitch.reset();
    }
    // Keep the yaw continuous across +-180 for the filter.
    var yawDeg = yawRaw * 180 / math.pi;
    final prevYaw = _yaw.value;
    if (prevYaw != null) {
      while (yawDeg - prevYaw > 180) {
        yawDeg -= 360;
      }
      while (yawDeg - prevYaw < -180) {
        yawDeg += 360;
      }
    }
    final yf = _yaw.filter(yawDeg, tUs);
    final pf = _pitch.filter(pitchRaw * 180 / math.pi, tUs);
    RayJitter.instance.add(yawDeg, pitchRaw * 180 / math.pi, yf, pf, _yaw.speed, _pitch.speed, tUs, id: id);
    final horizonMs = k.predictMs >= 0
        ? k.predictMs.toDouble()
        : latencyUs == null
            ? 0.0
            : (latencyUs / 1000 - passthroughMs).clamp(0, k.maxPredictMs).toDouble();
    final yp = yf + _yaw.speed * horizonMs / 1000;
    final pp = pf + _pitch.speed * horizonMs / 1000;
    final rayDir = directionOfAngles(yp * math.pi / 180, pp * math.pi / 180);

    _history.add(_Sample(tUs, yf, pf, dv));
    while (_history.isNotEmpty && tUs - _history.first.tUs > 700000) {
      _history.removeAt(0);
    }

    // The pinch machine.
    if (useRatio) {
      _ratioMachine(ratio, tUs, quality, k, rayDir, depth: depth, model: raw.model);
    } else {
      _metresMachine(d, on, off, metric, tUs, quality, k);
    }
    final df = _pinchF.filter(dv, tUs);
    final dOpen = useRatio ? k.pinchArmRatio + 0.1 : (metric ? off + 0.02 : off * 1.4);
    final dOn = useRatio ? k.pinchOnRatio : on;
    final pinchAmount = ((dOpen - df) / (dOpen - dOn)).clamp(0.0, 1.0);

    // Smoothed image landmarks for the skeleton drawing only.
    final landmarks = <Offset>[
      for (var j = 0; j < img.length; j++)
        Offset(
          _lmX.putIfAbsent(j, () => OneEuro(minCutoff: 1.2, beta: 0.6)).filter(img[j].dx, tUs),
          _lmY.putIfAbsent(j, () => OneEuro(minCutoff: 1.2, beta: 0.6)).filter(img[j].dy, tUs),
        ),
    ];

    final s = HandState(
      hand: hand,
      landmarks: landmarks,
      pinch: pinching ? 1.0 : math.min(pinchAmount, 0.95),
      pinching: pinching,
      timestampMs: tUs ~/ 1000,
      id: id,
      score: raw.score,
      quality: quality,
      captureUs: tUs,
      rayOrigin: wp(origin),
      rayDir: wp(rayDir),
      pressRayDir: _pressDir == null ? null : wp(_pressDir!),
      indexTipWorld: tipCam == null ? null : wp(toWorld(tipCam)),
      pinchPointWorld: pinchCam == null ? null : wp(toWorld(pinchCam)),
      depthM: depth,
      pinchDistanceM: metric ? d : null,
      pinchRatio: ratio,
      releaseAtRatio: useRatio && pinching ? releaseAt : null,
      latencyUs: latencyUs,
      armed: armed,
    );
    last = s;
    return s;
  }

  void _pressNow(int tUs, HandTunables k, double closed) {
    pinching = true;
    armed = false;
    pressedThisFrame = true;
    _contactFrames = 0;
    _releaseFrames = 0;
    _pressDir = _rewind(k);
    _contactAim = null;
    _closedRatio = closed;
    releaseAt = releaseThreshold(closed, k);
  }

  void _releaseNow(int tUs) {
    pinching = false;
    _modelDown = false;
    _releaseFrames = 0;
    _pressDir = null;
    _openSinceUs = null;
  }

  /// The release threshold for a pinch closed at [closed] (ratio units).
  static double releaseThreshold(double closed, HandTunables k) {
    final at = math.max(closed * k.pinchReleaseScale, closed + k.pinchReleaseMarginRatio);
    return at.clamp(k.pinchReleaseMinRatio, math.max(k.pinchReleaseMinRatio, k.pinchReleaseMaxRatio)).toDouble();
  }

  /// The pinch in hand-size units: hysteresis
  /// between the contact threshold and a release relative to how closed the
  /// fingers were, an opening-speed release, arming above [pinchArmRatio].
  void _ratioMachine(double r, int tUs, bool quality, HandTunables k, Vector3 rayDir, {double? depth, HandModelOut? model}) {
    // The pinch classifier takes part only with its switch on ('fused' or
    // 'tcn') and its probability here; otherwise cls is null and the
    // machine is the rule alone, as before.
    final modelMode = k.pinchModel == 'fused' || k.pinchModel == 'tcn';
    final cls = modelMode && model?.pinchP != null ? model : null;
    if (cls != null) {
      _lastModelUs = tUs;
      if (!cls.pinchDown) _modelEpisodeUsed = false;
    }
    // The classifier is live: it gave this hand a probability in the last
    // half second (a frame the models let through keeps it live; a fallback
    // to the current path does not).
    final modelLive = modelMode && _lastModelUs != null && tUs - _lastModelUs! < 500000;
    final ruleMayPress = !(k.pinchModel == 'tcn' && modelLive);
    _rs.add((tUs, r));
    if (_rs.length > 4) _rs.removeAt(0);
    if (_rs.length >= 2 && tUs - _rs[_rs.length - 2].$1 > 350000) _rs.removeRange(0, _rs.length - 1);
    final on = pressThreshold(k, depth);
    final arm = math.max(k.pinchArmRatio + (on - k.pinchOnRatio), on + 0.04);
    _onNow = on;
    _depthNow = depth;
    if (!pinching) {
      if (r > arm && !(cls?.pinchDown ?? false)) {
        _openSinceUs ??= tUs;
        if (tUs - _openSinceUs! >= k.armOpenMs * 1000 && frames >= k.minTrackFrames && quality) armed = true;
      } else {
        _openSinceUs = null;
      }
      if (quality && armed && r < on) {
        final prev = last;
        final recent = prev != null && tUs > prev.captureUs && tUs - prev.captureUs <= k.rewindMs * 1000;
        if (_contactFrames == 0) {
          // At 10 Hz the second contact confirms 200 ms after the last
          // open hover. Preserve that aim at onset, before the tips shift.
          _contactAim = recent && prev.quality && prev.armed && (prev.pinchRatio ?? 0) > arm ? prev.rayDir : null;
        }
        _contactFrames++;
        if ((_closingFast(k, false) || _contactFrames >= k.confirmFrames) && ruleMayPress) {
          final aim = _contactFrames == 2 && recent ? _contactAim : null;
          _pressNow(tUs, k, r);
          if (aim != null) {
            final hover = v3(aim);
            if (angleBetween(hover, rayDir) <= k.pressSlopDeg * math.pi / 180) _pressDir = hover;
          }
          pinchBy = cls != null && cls.pinchDown ? 'both' : 'rule';
        }
      } else {
        _contactFrames = 0;
      }
      if (!pinching && quality && armed && ruleMayPress && _contactByMotion(k, r, tUs, on)) {
        _pressNow(tUs, k, r);
        pressedByMotion = true;
        pinchBy = cls != null && cls.pinchDown ? 'both' : 'rule';
      }
      if (!pinching && cls != null && cls.pinchDown && !_modelEpisodeUsed && quality && armed) {
        _pressNow(tUs, k, r);
        pinchBy = 'model';
      }
      if (pinching && cls != null) {
        _modelDown = cls.pinchDown;
        if (cls.pinchDown) _modelEpisodeUsed = true;
      }
      _watchDip(r, tUs, k, depth, armed && !pinching);
      return;
    }
    if (cls != null && cls.pinchDown) _modelDown = true;
    // A live model that held this press and now reports up may release
    // immediately on a reliable reacquisition; it needs no ratio history.
    if (cls != null && _modelDown && !cls.pinchDown) {
      _releaseNow(tUs);
      if (quality && r > arm) _openSinceUs = tUs;
      return;
    }
    // Pressed: the closed distance follows the median of three frames,
    // down halfway each frame, up slowly while the fingers stay near it (a
    // grip that relaxes), not at all while they open. Not the minimum: the
    // minimum of noisy frames sits two noise widths under the fingers, which
    // put the threshold inside the noise. The threshold is crossed by that
    // median too.
    if (_rs.length < 2) return;
    final mean = _meanRatio();
    if (mean < _closedRatio) {
      _closedRatio += 0.5 * (mean - _closedRatio);
    } else if (mean < _closedRatio + k.pinchReleaseMarginRatio / 2) {
      _closedRatio += 0.1 * (mean - _closedRatio);
    }
    releaseAt = releaseThreshold(_closedRatio, k);
    // A press the classifier holds is let go by the classifier or a fast
    // opening, not by the ratio's threshold (a classifier press can come at
    // a ratio over the threshold's cap, 0.40).
    final modelHeld = (pinchBy == 'model' || pinchBy == 'both') && modelLive;
    if ((!modelHeld && mean > releaseAt) || _openingFast(k)) {
      _releaseFrames++;
      if (quality || _releaseFrames >= k.releaseFrames) _releaseNow(tUs);
    } else {
      _releaseFrames = 0;
    }
    // A reliable release above the arm threshold is already the first
    // open sample. At 10 Hz discarding it costs a whole 100 ms interval.
    if (!pinching && quality && r > arm) _openSinceUs = tUs;
  }

  /// The press threshold for a hand [depth] metres from the camera: the
  /// tunable, plus the 'high' sensitivity's 0.03, plus the near-camera
  /// allowance (0 at [HandTunables.pinchNearStartM], all of it at
  /// [HandTunables.pinchNearFullM] and nearer).
  static double pressThreshold(HandTunables k, double? depth) {
    final high = k.pinchSensitivity == 'high';
    return k.pinchOnRatio + (high ? 0.02 : 0.0) + nearness(k, depth) * (k.pinchNearBoostRatio + (high ? 0.01 : 0.0));
  }

  /// 0 at [HandTunables.pinchNearStartM] of hand depth and farther, 1 at
  /// [HandTunables.pinchNearFullM] and nearer.
  static double nearness(HandTunables k, double? depth) {
    if (depth == null || k.pinchNearStartM <= k.pinchNearFullM) return 0;
    return ((k.pinchNearStartM - depth) / (k.pinchNearStartM - k.pinchNearFullM)).clamp(0.0, 1.0).toDouble();
  }

  /// The hand's size in metres: wrist to middle knuckle on this frame (the
  /// default, as since #49), or with `pinchScale=bones` the median of four bones (wrist to middle
  /// knuckle as it is; wrist to index knuckle, wrist to little knuckle and
  /// index to little knuckle scaled to it by the proportions of an adult
  /// hand, the synthetic hand's), then the median over the last frames. One bone on one
  /// frame shrinks and grows with the hand's landmark noise near the camera.
  double _handScale(List<Vector3> w, HandTunables k) {
    if (k.pinchScale != 'bones') return (w[Lm.wrist] - w[Lm.middleMcp]).length;
    final est = <double>[
      (w[Lm.wrist] - w[Lm.middleMcp]).length,
      (w[Lm.wrist] - w[Lm.indexMcp]).length * _kIndex,
      (w[Lm.wrist] - w[Lm.pinkyMcp]).length * _kPinky,
      (w[Lm.indexMcp] - w[Lm.pinkyMcp]).length * _kAcross,
    ]..sort();
    final now = (est[1] + est[2]) / 2;
    _scales.add(now);
    while (_scales.length > k.pinchScaleFrames) {
      _scales.removeAt(0);
    }
    final s = [..._scales]..sort();
    return s.length.isOdd ? s[s.length ~/ 2] : (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
  }

  // Bone proportions of an adult hand (the synthetic hand's): wrist to
  // middle knuckle over each other bone.
  static final double _kIndex = _ratioOf(Lm.wrist, Lm.indexMcp);
  static final double _kPinky = _ratioOf(Lm.wrist, Lm.pinkyMcp);
  static final double _kAcross = _ratioOf(Lm.indexMcp, Lm.pinkyMcp);
  static double _ratioOf(int a, int b) {
    final j = SynthHand.joints(0);
    return (j[Lm.wrist] - j[Lm.middleMcp]).length / (j[a] - j[b]).length;
  }

  /// Contact by motion: a step down of the armed fingers that has stopped.
  /// The mean ratio of the frames 200 to 550 ms old against the mean of the
  /// newest frames (the last 150 ms, at least two): a drop of at least
  /// [HandTunables.pinchMotionDropRatio], the newest frames within 0.06 of
  /// each other (the closing has stopped) and their mean within
  /// [HandTunables.pinchMotionAboveRatio] of the press threshold. Means over
  /// several frames, so landmark noise makes neither the drop nor the stop;
  /// a slow drift moves too little between the two windows. A real pinch
  /// near the camera stops at 0.30 to 0.39 from about
  /// 0.5.
  bool _contactByMotion(HandTunables k, double r, int tUs, double on) {
    if (!k.pinchMotion || _history.length < 3) return false;
    final high = k.pinchSensitivity == 'high';
    var oldSum = 0.0, oldN = 0;
    final recent = <double>[];
    for (var i = _history.length - 1; i >= 0; i--) {
      final s = _history[i];
      final age = tUs - s.tUs;
      if (age <= 150000 || recent.length < 2) {
        if (age <= 200000) recent.add(s.d);
      } else if (age >= 200000 && age <= 550000) {
        oldSum += s.d;
        oldN++;
      }
    }
    if (recent.length < 2 || oldN == 0) return false;
    final now = recent.reduce((a, b) => a + b) / recent.length;
    final spread = recent.reduce(math.max) - recent.reduce(math.min);
    final drop = oldSum / oldN - now;
    final above = k.pinchMotionAboveRatio + (high ? 0.01 : 0.0);
    // Farther away a real pinch reads well under the threshold anyway, so
    // the step must be larger there (0.04 more at 20 cm and beyond).
    final minDrop = k.pinchMotionDropRatio + 0.04 * (1 - nearness(k, _depthNow)) - (high ? 0.01 : 0.0);
    return spread <= 0.06 && drop >= minDrop && now <= on + above;
  }

  /// Watches armed fingers that dip toward a pinch: when they open again
  /// past the arming level without a press, [nearMiss] holds the dip (once
  /// per 2 s at most).
  void _watchDip(double r, int tUs, HandTunables k, double? depth, bool watching) {
    if (!k.pinchTrace || !watching) {
      _dipMin = null;
      return;
    }
    final n = _history.length;
    if (n >= 2) {
      final prev = _history[n - 2];
      final dt = (tUs - prev.tUs) / 1e6;
      if (dt > 0) {
        final v = (prev.d - r) / dt;
        if (_dipMin != null && v > _dipSpeed) _dipSpeed = v;
      }
    }
    final level = _onNow + 0.15;
    if (_dipMin == null) {
      if (r < level) {
        var peak = r;
        for (final s in _history) {
          if (tUs - s.tUs <= 400000 && s.d > peak) peak = s.d;
        }
        _dipMin = r;
        _dipPeak = peak;
        _dipR3 = _r3;
        _dipR2 = _r2;
        _dipDepth = depth;
        _dipOn = _onNow;
        _dipAtUs = tUs;
        _dipSpeed = 0;
      }
      return;
    }
    if (r < _dipMin!) {
      _dipMin = r;
      _dipR3 = _r3;
      _dipR2 = _r2;
      _dipDepth = depth;
      _dipOn = _onNow;
      _dipAtUs = tUs;
    }
    if (r > level + 0.05) {
      final m = _dipMin!;
      if (_dipPeak - m >= 0.08 && tUs - _lastMissUs > 2000000) {
        _lastMissUs = tUs;
        double r2(double? v) => v == null ? -1 : (v * 1000).round() / 1000;
        nearMiss = {
          'min_r': r2(m),
          'r3': r2(_dipR3),
          'r2': r2(_dipR2),
          'on_r': r2(_dipOn),
          'peak_r': r2(_dipPeak),
          'depth_m': _dipDepth == null ? null : r2(_dipDepth),
          'close_speed': r2(_dipSpeed),
          'dip_ms': (tUs - _dipAtUs) ~/ 1000,
        };
      }
      _dipMin = null;
    }
  }

  /// The median of the last three ratios (one noisy frame neither lowers the
  /// closed distance nor crosses the threshold; on a steady opening it lags
  /// one frame).
  double _meanRatio() {
    final n = _rs.length;
    if (n < 3) return n < 2 ? _rs.last.$2 : (_rs[n - 1].$2 + _rs[n - 2].$2) / 2;
    final a = _rs[n - 3].$2, b = _rs[n - 2].$2, c = _rs[n - 1].$2;
    return math.max(math.min(a, b), math.min(math.max(a, b), c));
  }

  /// The fingers opening fast: rising on every frame of the last 90 ms or
  /// more (one interval at 8 to 10 Hz, two at 20, three at 30), at least
  /// [HandTunables.pinchOpenSpeedRatio] hand sizes a second over that span
  /// and already [HandTunables.pinchOpenRiseRatio] past the closed distance.
  /// One noisy frame, or two, at 30 Hz read as a fast opening; a run of
  /// rises over 90 ms rarely does.
  bool _openingFast(HandTunables k) {
    final n = _rs.length;
    if (n < 2) return false;
    final (t1, r1) = _rs[n - 1];
    if (r1 <= _closedRatio + k.pinchOpenRiseRatio) return false;
    for (var i = n - 2; i >= 0; i--) {
      final (ti, ri) = _rs[i];
      if (_rs[i + 1].$2 <= ri) return false;
      final span = (t1 - ti) / 1e6;
      if (span >= 0.09) return (r1 - ri) / span >= k.pinchOpenSpeedRatio;
    }
    return false;
  }

  /// The earlier machine on fixed thresholds in metres (`pinchMode=metres`).
  void _metresMachine(double d, double on, double off, bool metric, int tUs, bool quality, HandTunables k) {
    final open = d > off;
    if (open) {
      _openSinceUs ??= tUs;
      if (tUs - _openSinceUs! >= k.armOpenMs * 1000 && frames >= k.minTrackFrames && quality) armed = true;
    } else {
      _openSinceUs = null;
    }
    if (!pinching) {
      if (quality && armed && d < on) {
        _contactFrames++;
        if (_closingFast(k, metric) || _contactFrames >= k.confirmFrames) {
          pinching = true;
          armed = false;
          pressedThisFrame = true;
          _contactFrames = 0;
          _releaseFrames = 0;
          _pressDir = _rewind(k);
        }
      } else {
        _contactFrames = 0;
      }
    } else {
      if (d > off) {
        _releaseFrames++;
        final fast = metric ? d > off + k.releaseFastExtraM : d > off * 1.3;
        if (_releaseFrames >= k.releaseFrames || (fast && quality)) {
          pinching = false;
          _releaseFrames = 0;
          _pressDir = null;
          _openSinceUs = tUs;
        }
      } else {
        _releaseFrames = 0;
      }
    }
  }

  /// The fingers were closing at the fast-path speed over the last two
  /// intervals (the newest sample is this frame's).
  bool _closingFast(HandTunables k, bool metric) {
    // In ratio mode (metric false) the history is in hand sizes.
    if (_history.length < 3) return false;
    final a = _history[_history.length - 3], b = _history[_history.length - 2], c = _history[_history.length - 1];
    final dt1 = (b.tUs - a.tUs) / 1e6, dt2 = (c.tUs - b.tUs) / 1e6;
    if (dt1 <= 0 || dt2 <= 0) return false;
    // In ratio mode the speed is in palm lengths per second.
    final min = metric ? k.closeSpeedMps : k.closeSpeedMps / kPalmLengthM;
    return (a.d - b.d) / dt1 >= min && (b.d - c.d) / dt2 >= min;
  }

  /// The ray from the last frame before the fingers began to close, at most
  /// [HandTunables.rewindMs] back.
  Vector3 _rewind(HandTunables k) {
    final now = _history.last;
    var pick = now;
    for (var i = _history.length - 1; i > 0; i--) {
      final cur = _history[i], prev = _history[i - 1];
      if (now.tUs - prev.tUs > k.rewindMs * 1000) break;
      if (prev.d <= cur.d) break; // the closing started after prev
      pick = prev;
    }
    return directionOfAngles(pick.yaw * math.pi / 180, pick.pitch * math.pi / 180);
  }
}

/// The shoulder for the arm ray: below and to the side of the head, turned
/// with the head's yaw only (the body follows the head's heading).
Vector3 shoulderOf(Handedness hand, HeadPose pose) {
  final side = hand == Handedness.left ? -0.18 : 0.18;
  final c = math.cos(pose.yaw), s = math.sin(pose.yaw);
  const y = -0.25, z = -0.05;
  return Vector3(side * c + z * s + pose.x, y + pose.y, -side * s + z * c + pose.z);
}

/// A rolling window of latency samples, microseconds.
class LatencyWindow {
  final List<int> _v = [];
  int get count => _v.length;

  void add(int us) {
    _v.add(us);
    if (_v.length > 300) _v.removeAt(0);
  }

  double percentileMs(double p) {
    if (_v.isEmpty) return 0;
    final s = [..._v]..sort();
    return s[((s.length - 1) * p).round()] / 1000;
  }

  double get medianMs => percentileMs(0.5);
  double get p95Ms => percentileMs(0.95);
}

/// The capture clock (elapsedRealtime) seen from Dart: the offset between
/// a local stopwatch and the native clock, from the round trip with the
/// smallest delay over the last syncs.
class HandClock {
  HandClock._();
  static final HandClock instance = HandClock._();
  static const _m = MethodChannel('orion/hands/control');

  final Stopwatch _local = Stopwatch()..start();
  int? _offsetUs;
  int _bestRttUs = 1 << 30;
  Timer? _timer;

  int? nowNativeUs() => _offsetUs == null ? null : _local.elapsedMicroseconds + _offsetUs!;
  int get rttUs => _bestRttUs;

  Future<void> start() async {
    if (_timer != null) return;
    await sync();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => unawaited(sync()));
  }

  /// Stops the periodic sync (tests that start the whole runtime).
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> sync() async {
    try {
      for (var i = 0; i < 3; i++) {
        final t0 = _local.elapsedMicroseconds;
        final ns = await _m.invokeMethod<int>('clock');
        final t1 = _local.elapsedMicroseconds;
        if (ns == null) return;
        final rtt = t1 - t0;
        // The best round trip ages slowly so a drift is followed.
        _bestRttUs = math.min(_bestRttUs + 200, 1 << 30);
        if (rtt <= _bestRttUs) {
          _bestRttUs = rtt;
          _offsetUs = (ns ~/ 1000) - (t0 + t1) ~/ 2;
        }
      }
    } catch (_) {
      // No native side (tests, an emulator without the module).
    }
  }
}


/// The hand ray's jitter while the hand is held still: frame-to-frame change of the ray, raw (as the model gives it) and
/// after the one euro filter, root mean square in degrees, over frames where
/// the filtered ray moves slower than [stillDegPerS]. Lower is steadier; the
/// filtered figure is what the pointer shows (`hands_jit_raw_deg`,
/// `hands_jit_deg`, `hands_still_n`, in memory for the HUD).
class RayJitter {
  RayJitter._();
  static final RayJitter instance = RayJitter._();

  static const double stillDegPerS = 6;

  // Each hand's previous sample (raw yaw, pitch, filtered yaw, pitch, time):
  // a step is only ever taken within one hand. Before 2026-11-18 one
  // sample served every hand, so a frame of another hand, or a hand found
  // again under a new id, counted the angle between the two as jitter.
  final Map<int, (double, double, double, double, int)> _last = {};
  double _raw2 = 0, _flt2 = 0;
  int _n = 0;

  void add(double rawYaw, double rawPitch, double yaw, double pitch, double yawSpeed, double pitchSpeed, int tUs, {int id = 0}) {
    final prev = _last[id];
    if (prev != null) {
      final (ry, rp, fy, fp, lastUs) = prev;
      final gap = tUs - lastUs;
      if (gap > 0 && gap < 200000 && math.sqrt(yawSpeed * yawSpeed + pitchSpeed * pitchSpeed) < stillDegPerS) {
        _raw2 += (rawYaw - ry) * (rawYaw - ry) + (rawPitch - rp) * (rawPitch - rp);
        _flt2 += (yaw - fy) * (yaw - fy) + (pitch - fp) * (pitch - fp);
        _n++;
      }
    }
    _last.remove(id);
    _last[id] = (rawYaw, rawPitch, yaw, pitch, tUs);
    // Hands gone long ago are dropped (insertion order: oldest first).
    while (_last.length > 4) {
      _last.remove(_last.keys.first);
    }
  }

  /// The figures since the last call (null when no still frames).
  Map<String, Object?> take() {
    double r3(double v) => (v * 1000).round() / 1000;
    final out = <String, Object?>{
      'hands_jit_raw_deg': _n == 0 ? null : r3(math.sqrt(_raw2 / _n)),
      'hands_jit_deg': _n == 0 ? null : r3(math.sqrt(_flt2 / _n)),
      'hands_still_n': _n,
    };
    _raw2 = 0;
    _flt2 = 0;
    _n = 0;
    return out;
  }
}
