import 'dart:math' as math;

import 'package:vector_math/vector_math_64.dart' show Vector3;

import '../core/input.dart';
import 'scene.dart';

/// What the native compositor draws in front of the wearer's hands, built
/// from the frame Flutter draws: the pointer and
/// the pinch ring (in Flutter mode the hand painter draws them above the
/// hands' passthrough copy; under the compositor the hands are drawn after
/// Flutter's layer, so the compositor draws these too), and per hand whether
/// it is in front of the window it points at.
class NativeOverlay {
  /// Per eye (left, right) two cursors of (x, y, kind, flash): x, y in the
  /// eye's world-layer px at the frame's pose; kind 1 a ring (hover), 2 a dot
  /// (pressed or poking), 0 none; flash 0..1 through the press flash's 300 ms,
  /// else -1.
  final List<double> cursors;

  /// Per present hand (u, v, radius px, pinching 0 or 1): the pinch ring,
  /// u and v the pointer in the camera picture (normalised).
  final List<double> rings;

  /// Per present hand (u, v, world factor): the palm's centre in the camera
  /// picture and 1 when the hand covers the windows (nearer than the window it
  /// points at), 0 when the window is nearer.
  final List<double> hints;

  const NativeOverlay(this.cursors, this.rings, this.hints);

  /// One unit of the hand painter's sizes: 0.12 degrees in the headset.
  static double unit(SceneGeometry scene) => scene.stereo ? scene.focalPx * math.tan(0.12 * math.pi / 180) : 1.0;

  static NativeOverlay build({
    required SceneGeometry scene,
    required HeadPose pose,
    required List<HandState> hands,
    required List<HandPointer> pointers,
    required int lastPressMs,
    required int nowMs,
    required HandDepthGate gate,
  }) {
    final u = unit(scene);
    final cursors = List<double>.filled(16, 0);
    for (var eye = 0; eye < 2; eye++) {
      var k = 0;
      for (final p in pointers) {
        if (k >= 2) break;
        final w = p.hitWorld;
        if (w == null) continue;
        final c = scene.projectWorld(eye == 0, Vector3(w.x, w.y, w.z), pose);
        if (c == null) continue;
        final o = (eye * 2 + k) * 4;
        final age = nowMs - lastPressMs;
        cursors[o] = c.dx;
        cursors[o + 1] = c.dy;
        cursors[o + 2] = p.pressing || p.poking ? 2 : 1;
        cursors[o + 3] = p.pressing && age >= 0 && age < 300 ? age / 300 : -1;
        k++;
      }
    }
    final rings = <double>[];
    final hints = <double>[];
    final head = Vector3(pose.x, pose.y, pose.z);
    for (final h in hands) {
      if (!h.present) continue;
      final c = h.pointer;
      rings.addAll([c.dx, c.dy, (14 - 8 * h.pinch) * u, h.pinching ? 1 : 0]);
      final lm = h.landmarks;
      final palm = (lm[0] + lm[5] + lm[9] + lm[17]) / 4;
      HandPointer? mine;
      for (final p in pointers) {
        if (p.handId == h.id) mine = p;
      }
      hints.addAll([palm.dx, palm.dy, gate.update(h, mine, head)]);
    }
    gate.retain({for (final h in hands) h.id});
    return NativeOverlay(cursors, rings, hints);
  }
}

/// Whether a hand covers the window it points at: by default it does
/// (windows are almost always farther than the hand); only a confident "the
/// window is nearer" (the hand at least [marginM] farther from the head than
/// the hit point) uncovers it, and only a hand back within [marginM] / 2 of it
/// covers it again. The hand's depth near the camera is the least reliable
/// figure the tracker has (one test read 5 cm), hence the margin.
class HandDepthGate {
  HandDepthGate({this.marginM = 0.08});

  final double marginM;
  final Map<int, double> _state = {};

  double update(HandState h, HandPointer? p, Vector3 head) {
    final prev = _state[h.id] ?? 1.0;
    final hit = p?.hitWorld;
    final pinch = h.pinchPointWorld;
    var next = prev;
    if (hit == null || pinch == null) {
      next = 1;
    } else {
      final winD = (Vector3(hit.x, hit.y, hit.z) - head).length;
      final handD = (Vector3(pinch.x, pinch.y, pinch.z) - head).length;
      if (handD > winD + marginM) {
        next = 0;
      } else if (handD < winD + marginM / 2) {
        next = 1;
      }
    }
    _state[h.id] = next;
    return next;
  }

  void retain(Set<int> ids) => _state.removeWhere((k, _) => !ids.contains(k));
}
