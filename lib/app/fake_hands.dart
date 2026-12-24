import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:vector_math/vector_math_64.dart' show Vector3;

import '../core/hand_geometry.dart';
import '../core/hand_replay.dart';
import '../core/hand_tracker.dart';
import '../core/input.dart';
import '../core/places.dart' show windowWorldPose;
import '../core/spatial.dart' show worldFrameOf, headPositionOf;
import '../core/synthetic_hand.dart';
import '../core/window_manager.dart';

/// One frame of a fake hand: where the open hand's pinch point aims (a world
/// point), how far along the sight ray it is held, and how closed the pinch
/// is. Null aim: no hand in view.
class FakeHandFrame {
  const FakeHandFrame(this.aim, {this.pinch = 0, this.depthM = 0.42});
  final Vector3? aim;
  final double pinch;
  final double depthM;
}

/// `hands:fake ...`: a synthetic hand fed live into the real [HandTracker]
/// at 30 Hz, aimed at world points (a window's content, an angle from the
/// head), with the head pose of the moment and MediaPipe-like noise. It
/// drives the whole input path (rays, pinch, press, drag, grab depth, the
/// window chrome) on a device with no hand model, such as the emulator.
///
/// ```
///   hands:fake tap <window> <u> <v>            pinch and release at (u, v) of the window's content (0..1)
///   hands:fake drag <window> <u> <v> <dyawDeg> <dpitchDeg> [pushM] [ms]
///                                              pinch, carry the aim by the angles (and the hand nearer by pushM), release
///   hands:fake hold <window> <u> <v> <s>       open hand held still at (u, v) for s seconds (jitter)
///   hands:fake idle <s>                        a relaxed open hand in view for s seconds (false presses)
///   hands:fake noise <px>                      image noise per landmark, px (default 1.5)
///   hands:fake off                             stop
/// ```
class FakeHands {
  FakeHands({required this.tracker, required this.windows, required this.head, this.toCompositor});

  /// The native compositor's hand feed (its hand mask takes the hand model's
  /// landmarks in Kotlin; the synthetic hand goes there through the channel).
  final void Function(List<List<Offset>> hands, int captureUs)? toCompositor;

  /// The pinch classifier on the synthetic hand when its switch is on;
  /// null: as before.
  Future<List<RawHand>> Function(List<RawHand> hands, int tUs)? annotate;
  bool Function()? annotateWhen;

  final HandTracker tracker;
  final WindowManager windows;
  final HeadPose Function() head;

  static const int hz = 30;
  double noisePx = 1.5;
  int seed = 11;

  Timer? _timer;
  final List<FakeHandFrame> _queue = [];
  bool get running => _timer != null;
  int framesSent = 0;
  int _tUs = 0;
  TrackBuilder? _b;
  bool _tail = false;
  int _generation = 0;

  /// The world point at (u, v) of a window's content (0..1, from the top
  /// left), or null when the window is not open.
  Vector3? windowPoint(String id, double u, double v) {
    final w = windows.byId(id);
    if (w == null) return null;
    final frame = worldFrameOf(w.anchorMode, w.anchor.frame, head());
    final p = windowWorldPose(frame, w.anchor.yaw, w.anchor.pitch, w.anchor.distanceM);
    final local = Vector3((u - 0.5) * w.widthM, (0.5 - v) * w.heightM, 0);
    return p.centre + p.rotation.rotated(local);
  }

  /// The world point [yawDeg] right and [pitchDeg] up of [from], seen from
  /// the head, at the same distance.
  Vector3 turned(Vector3 from, double yawDeg, double pitchDeg) {
    final h = headPositionOf(head());
    final d = from - h;
    final r = d.length;
    final yaw = math.atan2(d.x, d.z) + yawDeg * math.pi / 180;
    final pitch = math.asin((d.y / r).clamp(-1.0, 1.0)) + pitchDeg * math.pi / 180;
    return h + Vector3(math.cos(pitch) * math.sin(yaw), math.sin(pitch), math.cos(pitch) * math.cos(yaw)) * r;
  }

  void _frames(Iterable<FakeHandFrame> f) {
    _tail = false;
    _queue.addAll(f);
    _ensure();
  }

  int _n(double ms) => math.max(1, (ms * hz / 1000).round());

  void hold(Vector3 aim, double ms, {double pinch = 0, double depth = 0.42}) =>
      _frames(List.filled(_n(ms), FakeHandFrame(aim, pinch: pinch, depthM: depth)));

  void pinchTo(Vector3 aim, double from, double to, double ms, {double depth = 0.42}) {
    final n = _n(ms);
    _frames([for (var i = 1; i <= n; i++) FakeHandFrame(aim, pinch: from + (to - from) * i / n, depthM: depth)]);
  }

  void move(Vector3 from, Vector3 to, double ms, {double pinch = 0, double depth = 0.42, double? depthTo}) {
    final n = _n(ms);
    _frames([
      for (var i = 1; i <= n; i++)
        () {
          final f = i / n;
          final e = f * f * (3 - 2 * f);
          return FakeHandFrame(from + (to - from) * e, pinch: pinch, depthM: depth + ((depthTo ?? depth) - depth) * e);
        }(),
    ]);
  }

  void gap(double ms) => _frames(List.filled(_n(ms), const FakeHandFrame(null)));

  void tap(Vector3 aim) {
    hold(aim, 300);
    pinchTo(aim, 0, 1, 130);
    hold(aim, 130, pinch: 1);
    pinchTo(aim, 1, 0, 130);
    hold(aim, 200);
    gap(100);
  }

  void drag(Vector3 from, Vector3 to, {double pushM = 0, double ms = 900}) {
    hold(from, 300);
    pinchTo(from, 0, 1, 130);
    hold(from, 150, pinch: 1);
    move(from, to, ms, pinch: 1, depthTo: 0.42 - pushM);
    hold(to, 150, pinch: 1, depth: 0.42 - pushM);
    pinchTo(to, 1, 0, 130, depth: 0.42 - pushM);
    hold(to, 200, depth: 0.42 - pushM);
    gap(100);
  }

  void stop() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _queue.clear();
  }

  void _ensure() {
    if (_timer != null) return;
    if (tracker.inputFence?.disposed == true || tracker.inputFence?.legacy == false) return;
    _generation++;
    _b = TrackBuilder(k: tracker.drawIntrinsics(640, 480), mount: tracker.mount, hz: hz, seed: seed++, imageNoisePx: noisePx, worldNoiseM: 0.002);
    _tUs = tracker.nowUs() ?? DateTime.now().microsecondsSinceEpoch;
    _timer = Timer.periodic(const Duration(microseconds: 1000000 ~/ hz), (_) => _tick());
  }

  void _tick() {
    if (tracker.inputFence?.disposed == true || tracker.inputFence?.legacy == false) {
      stop();
      return;
    }
    if (_queue.isEmpty) {
      // The hand leaves the view as the model would report it: empty frames
      // past the tracker's dropout hold, so no track is left on screen.
      if (!_tail) {
        _tail = true;
        _queue.addAll(List.filled(_n(800), const FakeHandFrame(null)));
      } else {
        stop();
        return;
      }
    }
    final f = _queue.removeAt(0);
    final b = _b!;
    final pose = head();
    b.head = pose;
    final now = tracker.nowUs() ?? (_tUs + 1000000 ~/ hz);
    _tUs = math.max(_tUs + 1, now);
    final hands = <RawHand>[];
    final aim = f.aim;
    // The aim is a world point; the sight ray starts at the head.
    if (aim != null) hands.add(b.hand(pinchHead: b.aimPoint(aim - headPositionOf(pose), f.depthM, pose), pinch: f.pinch));
    framesSent++;
    toCompositor?.call([for (final h in hands) h.image], _tUs);
    final tUs = _tUs;
    final generation = _generation;
    void send(List<RawHand> hs) {
      if (generation != _generation || tracker.inputFence?.disposed == true ||
          tracker.inputFence?.legacy == false) {
        return;
      }
      tracker.ingest(HandFrame(
          hands: hs,
          tMs: tUs ~/ 1000,
          width: 640,
          height: 480,
          captureUs: tUs,
          sentUs: tUs,
          rateHz: hz.toDouble(),
          inferenceMs: 0,
          head: HeadPose(yaw: pose.yaw, pitch: pose.pitch, roll: pose.roll, x: pose.x, y: pose.y, z: pose.z, positional: pose.positional, timestampUs: tUs),
        ));
    }
    final a = annotate;
    if (a == null || hands.isEmpty || !(annotateWhen?.call() ?? false)) {
      send(hands);
    } else {
      unawaited(a(hands, tUs).then(send));
    }
  }

  /// The adb verb; returns what it did.
  String command(List<String> a) {
    double d(int i, double dflt) => i < a.length ? (double.tryParse(a[i]) ?? dflt) : dflt;
    final verb = a.isEmpty ? 'off' : a.first;
    switch (verb) {
      case 'off':
        stop();
        return 'fake hands off';
      case 'noise':
        noisePx = d(1, 1.5);
        return 'fake hands noise $noisePx px';
      case 'idle':
        final p = _centreAim();
        if (p == null) return 'fake hands: no window to aim near';
        // A relaxed hand below the view's centre, drifting slowly.
        final s = d(1, 30);
        final n = _n(s * 1000);
        _frames([for (var i = 0; i < n; i++) FakeHandFrame(turned(p, 6 * math.sin(i / 40), -14 + 3 * math.sin(i / 23)), pinch: 0.15 + 0.1 * math.sin(i / 17))]);
        return 'fake hands idle ${s}s';
      case 'tap' || 'drag' || 'hold':
        if (a.length < 4) return 'fake hands: $verb <window> <u> <v> ...';
        final p = windowPoint(a[1], d(2, 0.5), d(3, 0.5));
        if (p == null) return 'fake hands: no window ${a[1]}';
        if (verb == 'tap') {
          tap(p);
        } else if (verb == 'hold') {
          hold(p, d(4, 5) * 1000);
          gap(100);
        } else {
          drag(p, turned(p, d(4, 10), d(5, 0)), pushM: d(6, 0), ms: d(7, 900));
        }
        return 'fake hands $verb on ${a[1]} at ${p.x.toStringAsFixed(2)}, ${p.y.toStringAsFixed(2)}, ${p.z.toStringAsFixed(2)}';
      default:
        return 'fake hands: unknown "$verb"';
    }
  }

  Vector3? _centreAim() {
    final h = headPositionOf(head());
    final pose = head();
    return h + headRotation3(pose).transformed(Vector3(0, 0, 1));
  }
}
