import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import '../core/camera_geometry.dart';
import '../core/hand_geometry.dart' show CameraIntrinsics;
import '../core/input.dart';

/// The wearer's real hands over the windows (visionOS draws the hands in
/// front of the UI): each eye draws the passthrough a second time after the
/// windows, clipped to a silhouette built from MediaPipe's 21 image
/// landmarks: the palm polygon, a capsule along each finger bone and a
/// stretch of wrist and forearm, with widths from the hand's own size in the
/// image. The silhouette is in the passthrough's own px (the landmarks are
/// normalised in the analysis image, which has the preview's field of view),
/// so it sits on the hand the wearer sees.
///
/// The landmarks are older than the passthrough frame on screen (the model's
/// time), so the silhouette is moved forward by the hand's image velocity
/// over that lag ([HandMaskPredictor]).
class HandMask {
  HandMask._();

  // The bones, as in the skeleton: (from, to, half width over palm length).
  static const List<(int, int, double)> _bones = [
    // Half widths from real fingers (index about 1.8 cm wide on a 9.5 cm
    // palm), a touch under them: an outline of room around the fingers reads
    // as a stroke, a sliver of finger lost under the UI does not.
    (0, 1, 0.14), (1, 2, 0.12), (2, 3, 0.105), (3, 4, 0.095), // thumb
    (5, 6, 0.10), (6, 7, 0.09), (7, 8, 0.08), // index
    (9, 10, 0.10), (10, 11, 0.09), (11, 12, 0.08), // middle
    (13, 14, 0.095), (14, 15, 0.085), (15, 16, 0.075), // ring
    (17, 18, 0.085), (18, 19, 0.075), (19, 20, 0.07), // pinky
  ];

  static const List<int> _palm = [0, 1, 2, 5, 9, 13, 17];

  /// The silhouette of one hand from its 21 points in eye px. [width] scales
  /// every width (the `occlusionWidth` tunable).
  static void addHand(Path path, List<Offset> p, {double width = 1.0}) {
    if (p.length < 21) return;
    final palmLen = (p[9] - p[0]).distance;
    if (!palmLen.isFinite || palmLen < 2) return;
    final k = palmLen * width;
    // The palm: its hull, grown by a finger's half width at every corner.
    _addPolygon(path, _hull([for (final i in _palm) p[i]]));
    for (final i in _palm) {
      _addDisc(path, p[i], (i == 0 ? 0.14 : 0.10) * k);
    }
    for (final (a, b, w) in _bones) {
      _addCapsule(path, p[a], p[b], w * k);
    }
    // Wrist and forearm: from the wrist away from the middle knuckle, about
    // a palm's length, as wide as the wrist.
    final dir = p[0] - p[9];
    final len = dir.distance;
    if (len > 0) {
      final end = p[0] + dir / len * palmLen * 1.3;
      _addTaper(path, p[0], end, 0.30 * k, 0.36 * k);
    }
  }

  /// A path for every present hand, landmarks mapped by [toEye].
  static Path build(List<List<Offset>> hands, Offset Function(Offset normalised) toEye, {double width = 1.0}) {
    final path = Path()..fillType = PathFillType.nonZero;
    for (final lm in hands) {
      addHand(path, [for (final q in lm) toEye(q)], width: width);
    }
    return path;
  }

  // Every sub-path is wound the same way (positive area in px, y down), so
  // the non-zero fill unites them with no holes where they overlap.

  static double _area(List<Offset> pts) {
    var a = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final p = pts[i], q = pts[(i + 1) % pts.length];
      a += p.dx * q.dy - q.dx * p.dy;
    }
    return a / 2;
  }

  static void _addPolygon(Path path, List<Offset> pts) {
    if (pts.length < 3) return;
    final ordered = _area(pts) < 0 ? pts.reversed.toList() : pts;
    path.addPolygon(ordered, true);
  }

  static void _addDisc(Path path, Offset c, double r) {
    const n = 10;
    _addPolygon(path, [for (var i = 0; i < n; i++) c + Offset(math.cos(i * 2 * math.pi / n), math.sin(i * 2 * math.pi / n)) * r]);
  }

  static void _addCapsule(Path path, Offset a, Offset b, double r) => _addTaper(path, a, b, r, r);

  /// A capsule from [a] (radius [ra]) to [b] (radius [rb]).
  static void _addTaper(Path path, Offset a, Offset b, double ra, double rb) {
    final d = b - a;
    final len = d.distance;
    if (len < 1e-3) {
      _addDisc(path, a, math.max(ra, rb));
      return;
    }
    final n = Offset(-d.dy / len, d.dx / len);
    _addPolygon(path, [a + n * ra, b + n * rb, b - n * rb, a - n * ra]);
    _addDisc(path, a, ra);
    _addDisc(path, b, rb);
  }

  /// The convex hull (monotone chain).
  static List<Offset> _hull(List<Offset> pts) {
    final s = [...pts]..sort((a, b) => a.dx != b.dx ? a.dx.compareTo(b.dx) : a.dy.compareTo(b.dy));
    if (s.length < 3) return s;
    double cross(Offset o, Offset a, Offset b) => (a.dx - o.dx) * (b.dy - o.dy) - (a.dy - o.dy) * (b.dx - o.dx);
    final lower = <Offset>[];
    for (final p in s) {
      while (lower.length >= 2 && cross(lower[lower.length - 2], lower.last, p) <= 0) {
        lower.removeLast();
      }
      lower.add(p);
    }
    final upper = <Offset>[];
    for (final p in s.reversed) {
      while (upper.length >= 2 && cross(upper[upper.length - 2], upper.last, p) <= 0) {
        upper.removeLast();
      }
      upper.add(p);
    }
    return [...lower.sublist(0, lower.length - 1), ...upper.sublist(0, upper.length - 1)];
  }
}

/// Moves each hand's landmarks forward by its image velocity: the whole hand
/// is translated by the smoothed velocity of its palm centre (a rigid shift
/// is steadier than 21 extrapolated points) times the lag, at most 80 ms.
class HandMaskPredictor {
  final Map<int, (int, Offset, Offset)> _state = {}; // id -> (captureUs, centre, velocity per us)

  List<Offset> predict(HandState h, int leadUs) {
    final lm = h.landmarks;
    if (lm.length < 21) return lm;
    final c = (lm[0] + lm[5] + lm[9] + lm[13] + lm[17]) / 5;
    final prev = _state[h.id];
    var v = Offset.zero;
    if (prev != null) {
      final dt = h.captureUs - prev.$1;
      if (dt > 0 && dt < 200000) {
        final raw = (c - prev.$2) / dt.toDouble();
        v = prev.$3 * 0.5 + raw * 0.5;
      } else if (dt == 0) {
        v = prev.$3; // the same frame again: keep its velocity
      }
      if (dt == 0) {
        // Not a new frame: the stored centre stays.
        final lead = leadUs.clamp(0, 80000);
        return _shift(lm, v * lead.toDouble());
      }
    }
    _state[h.id] = (h.captureUs, c, v);
    if (_state.length > 8) _state.remove(_state.keys.first);
    final lead = leadUs.clamp(0, 80000);
    return _shift(lm, v * lead.toDouble());
  }

  static List<Offset> _shift(List<Offset> lm, Offset by) => by == Offset.zero ? lm : [for (final p in lm) p + by];
}

/// One segmentation of the hands: an image whose alpha is the hand (white,
/// alpha = MediaPipe's body-skin confidence through a short ramp), the crop
/// it covers in the analysis image (normalised), and its frame's capture time.
class SegMask {
  SegMask(this.image, this.crop, this.captureUs);
  final ui.Image image;
  final Rect crop;
  final int captureUs;
}

/// The mask's box from the model's input onto the passthrough (the input
/// may be padded, and the hands' image another picture of the sensor than
/// the passthrough; camera_geometry.dart). A pinhole to pinhole map keeps
/// boxes boxes.
Rect maskBoxToView(Rect box, Map<String, dynamic> e) {
  final input = HandInputGeometry.fromMap(e['input'] as Map<Object?, Object?>?);
  final k = e['intrinsics'] as Map<Object?, Object?>?;
  final view = CameraIntrinsics.fromMap(k?['view'] as Map<Object?, Object?>?);
  final image = CameraIntrinsics.fromMap(k);
  if (input == null && view == null) return box;
  final g = input ?? HandInputGeometry.identity(image?.width.round() ?? 1, image?.height.round() ?? 1);
  final img = image ?? CameraIntrinsics.fromHfov(60, (g.modelW - 2 * g.padL) / g.scale, (g.modelH - 2 * g.padT) / g.scale);
  final v = view ?? img;
  final (l, t, _) = modelToView(box.left, box.top, 0, g, img, v);
  final (r, b, _) = modelToView(box.right, box.bottom, 0, g, img, v);
  return Rect.fromLTRB(l, t, r, b);
}

/// The segmentation masks from Kotlin as images, newest only.
class SegMaskSource {
  final ValueNotifier<SegMask?> mask = ValueNotifier(null);
  StreamSubscription<Map<String, dynamic>>? _sub;
  bool _decoding = false;
  double segMs = 0;

  void start(Stream<Map<String, dynamic>> masks) {
    _sub ??= masks.listen((e) {
      if (_decoding) return; // the newest wins; a busy decoder drops one
      final rgba = e['rgba'] as Uint8List?;
      final w = (e['w'] as num?)?.toInt() ?? 0;
      final h = (e['h'] as num?)?.toInt() ?? 0;
      if (rgba == null || w <= 0 || h <= 0 || rgba.length < w * h * 4) return;
      var crop = Rect.fromLTRB((e['l'] as num).toDouble(), (e['t'] as num).toDouble(), (e['r'] as num).toDouble(), (e['b'] as num).toDouble());
      crop = maskBoxToView(crop, e);
      final cap = ((e['captureNs'] as num?)?.toDouble() ?? 0) ~/ 1000;
      segMs = (e['segMs'] as num?)?.toDouble() ?? segMs;
      _decoding = true;
      ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, (img) {
        _decoding = false;
        final old = mask.value;
        mask.value = SegMask(img, crop, cap);
        old?.image.dispose();
      });
    }, onError: (Object _) {});
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
  }
}
