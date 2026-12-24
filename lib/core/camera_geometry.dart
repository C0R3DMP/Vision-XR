import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'hand_geometry.dart';
import 'hand_replay.dart';

/// The camera decisions as pure functions: which
/// ARCore camera config runs the passthrough and the hands, and how a hand
/// found in the model's input image maps onto the passthrough the wearer
/// sees. Kotlin reports, Dart decides, the tests check.

/// One of ARCore's camera configs as the camera module lists it.
class ArCameraConfig {
  const ArCameraConfig({
    required this.index,
    required this.imageW,
    required this.imageH,
    required this.textureW,
    required this.textureH,
    required this.fpsMin,
    required this.fpsMax,
    this.cameraId = '',
    this.depth = false,
  });

  /// Its place in ARCore's list (what the module is told to use).
  final int index;

  /// The CPU image (the hands) and the GPU texture (the passthrough), px.
  final int imageW, imageH, textureW, textureH;
  final int fpsMin, fpsMax;
  final String cameraId;

  /// Uses the depth sensor.
  final bool depth;

  double get textureAspect => textureW / math.max(1, textureH);
  double get imageAspect => imageW / math.max(1, imageH);
  int get texturePixels => textureW * textureH;

  /// 4:3 (more vertical field of view than 16:9 from the same sensor).
  bool get textureIs43 => (textureAspect - 4 / 3).abs() < 0.02;
  bool get sameAspect => (textureAspect - imageAspect).abs() < 0.02;

  static ArCameraConfig? fromMap(Map<Object?, Object?> m) {
    int i(String k) => (m[k] as num?)?.toInt() ?? 0;
    final c = ArCameraConfig(
      index: i('index'),
      imageW: i('imageW'),
      imageH: i('imageH'),
      textureW: i('textureW'),
      textureH: i('textureH'),
      fpsMin: i('fpsMin'),
      fpsMax: i('fpsMax'),
      cameraId: '${m['cameraId'] ?? ''}',
      depth: m['depth'] == true,
    );
    return c.textureW > 0 && c.imageW > 0 ? c : null;
  }

  Map<String, Object> toJson() => {
        'index': index,
        'image': '${imageW}x$imageH',
        'texture': '${textureW}x$textureH',
        'fps': '$fpsMin-$fpsMax',
        'cameraId': cameraId,
        if (depth) 'depth': true,
      };

  @override
  String toString() => '#$index texture ${textureW}x$textureH image ${imageW}x$imageH $fpsMin-$fpsMax fps${depth ? ' depth' : ''}';
}

/// The config for the passthrough and the hands, or null when none runs at
/// [fps]. In order:
/// 1. runs at [fps] (its range holds it) and its texture is at most
///    [maxWidth] wide;
/// 2. the shape asked for ([aspect] '4:3' or '16:9'), when one has it;
/// 3. a texture at least [goodWidth] wide (enough for the eye: the
///    passthrough covers about 1100 physical px of each eye);
/// 4. ('auto') the texture has the CPU image's shape, so the hand points
///    and the passthrough are the same picture; then 4:3, which sees about
///    a third more vertically (hands low in the view, close hands);
/// 5. no depth sensor and a maximum of [fps] rather than a range up to 60;
///    once coverage shape and usable stream size match, avoid extra work;
/// 6. the most texture pixels, then CPU image nearest [cpuWidth] wide.
ArCameraConfig? chooseArConfig(
  List<ArCameraConfig> configs, {
  String aspect = 'auto',
  int maxWidth = 1920,
  int cpuWidth = 640,
  int fps = 30,
  int goodWidth = 1280,
  bool smallCpuImage = true,
}) {
  var c = configs.where((x) => x.fpsMin <= fps && fps <= x.fpsMax && x.textureW <= maxWidth).toList();
  if (c.isEmpty) c = configs.where((x) => x.fpsMin <= fps && fps <= x.fpsMax).toList();
  if (c.isEmpty) return null;
  if (aspect == '4:3' || aspect == '16:9') {
    final want = aspect == '4:3' ? 4 / 3 : 16 / 9;
    final shaped = c.where((x) => (x.textureAspect - want).abs() < 0.02).toList();
    if (shaped.isNotEmpty) c = shaped;
  }
  int b(bool v) => v ? 1 : 0;
  List<num> key(ArCameraConfig x) => [
        b(x.textureW >= goodWidth),
        // The CPU image nearest cpuWidth before its shape (2026-11-17): it
        // is the stream ARCore tracks from, and a 1280 x 720 one cost
        // ARCore enough on the hot phone that its tracking lost images
        // ("Failed to find an image with the requested timestamp", 531 in
        // one test); the hands take 640 x 480 4:3 well.
        if (smallCpuImage) -(x.imageW - cpuWidth).abs(),
        if (aspect == 'auto') b(x.sameAspect),
        if (aspect == 'auto') b(x.textureIs43),
        b(!x.depth),
        b(x.fpsMax == fps),
        x.texturePixels,
        -(x.imageW - cpuWidth).abs(),
      ];
  c.sort((a, z) {
    final ka = key(a), kz = key(z);
    for (var i = 0; i < ka.length; i++) {
      final d = kz[i].compareTo(ka[i]);
      if (d != 0) return d;
    }
    return a.index.compareTo(z.index);
  });
  return c.first;
}

/// How the hand model's input image was made from the camera image: the
/// camera image (its own intrinsics) scaled by [scale] and placed [padL],
/// [padT] px into a [modelW] x [modelH] canvas (the rest black). A close
/// hand that fills the camera image is then smaller in the model's input,
/// and a hand cut by the image's edge ends at black, which the palm
/// detector takes better than an edge.
class HandInputGeometry {
  const HandInputGeometry({required this.modelW, required this.modelH, this.padL = 0, this.padT = 0, this.scale = 1});

  /// The input the camera image was given as it is.
  factory HandInputGeometry.identity(int w, int h) => HandInputGeometry(modelW: w, modelH: h);

  /// The camera image [w] x [h] with [pad] of its size added on every side,
  /// the whole scaled so its longest side is at most [maxSide] (0: no cap).
  factory HandInputGeometry.padded(int w, int h, double pad, {int maxSide = 0}) {
    final pw = w * (1 + 2 * pad), ph = h * (1 + 2 * pad);
    final k = maxSide > 0 ? math.min(1.0, maxSide / math.max(pw, ph)) : 1.0;
    return HandInputGeometry(
      modelW: (pw * k).round(),
      modelH: (ph * k).round(),
      padL: w * pad * k,
      padT: h * pad * k,
      scale: k,
    );
  }

  final int modelW, modelH;
  final double padL, padT, scale;

  bool get isIdentity => padL == 0 && padT == 0 && scale == 1;

  /// A model-input normalised point to camera-image px.
  Offset toImagePx(Offset modelNorm) => Offset((modelNorm.dx * modelW - padL) / scale, (modelNorm.dy * modelH - padT) / scale);

  static HandInputGeometry? fromMap(Map<Object?, Object?>? m) {
    if (m == null) return null;
    final w = (m['modelW'] as num?)?.toInt() ?? 0, h = (m['modelH'] as num?)?.toInt() ?? 0;
    if (w <= 0 || h <= 0) return null;
    return HandInputGeometry(
      modelW: w,
      modelH: h,
      padL: (m['padL'] as num?)?.toDouble() ?? 0,
      padT: (m['padT'] as num?)?.toDouble() ?? 0,
      scale: (m['scale'] as num?)?.toDouble() ?? 1,
    );
  }

  Map<String, Object> toJson() => {'modelW': modelW, 'modelH': modelH, 'padL': padL, 'padT': padT, 'scale': scale};
}

/// Maps one model-input landmark (normalised, MediaPipe's z relative to the
/// input's width) to the passthrough view's normalised frame: through the
/// input geometry to camera-image px, through the image's pinhole to a ray,
/// through the view's pinhole back to px. Returns (x, y, z) with z relative
/// to the view's width, as MediaPipe's is to its input's.
(double, double, double) modelToView(double x, double y, double z, HandInputGeometry g, CameraIntrinsics image, CameraIntrinsics view) {
  final p = g.toImagePx(Offset(x, y));
  final rx = (p.dx - image.cx) / image.fx;
  final ry = (p.dy - image.cy) / image.fy;
  final vx = view.cx + rx * view.fx;
  final vy = view.cy + ry * view.fy;
  // z is in input-width units: to image px, then to view px by the focal ratio.
  final zPx = z * g.modelW / g.scale * (view.fx / image.fx);
  return (vx / view.width, vy / view.height, zPx / view.width);
}

/// A tracker frame from the model's input to the passthrough view: every
/// hand's points mapped by [modelToView], the frame's size and intrinsics
/// the view's. Frames without a view (CameraX's analysis and preview share
/// one picture) come back as they are.
HandFrame frameToView(HandFrame f, HandInputGeometry? g, CameraIntrinsics? image, CameraIntrinsics? view) {
  if (image == null || view == null) {
    if (g == null || g.isIdentity) return f;
  }
  final geo = g ?? HandInputGeometry.identity(f.width, f.height);
  // Without the two lenses the input's own picture is the view.
  final img = image ?? CameraIntrinsics.fromHfov(60, f.width / geo.scale - 2 * geo.padL / geo.scale, f.height / geo.scale - 2 * geo.padT / geo.scale);
  final v = view ?? img;
  final hands = <RawHand>[];
  for (final h in f.hands) {
    final pts = <Offset>[];
    final zs = <double>[];
    for (var i = 0; i < h.image.length; i++) {
      final (x, y, z) = modelToView(h.image[i].dx, h.image[i].dy, i < h.imageZ.length ? h.imageZ[i] : 0, geo, img, v);
      pts.add(Offset(x, y));
      zs.add(z);
    }
    hands.add(RawHand(label: h.label, score: h.score, image: pts, imageZ: zs, world: h.world, model: h.model));
  }
  // The camera picture's own corners in the view.
  final (l, t, _) = modelToView(geo.padL / geo.modelW, geo.padT / geo.modelH, 0, geo, img, v);
  final (r, b, _) = modelToView((geo.modelW - geo.padL) / geo.modelW, (geo.modelH - geo.padT) / geo.modelH, 0, geo, img, v);
  return HandFrame(
    seen: Rect.fromLTRB(l, t, r, b),
    padded: geo.padL > 0 || geo.padT > 0,
    hands: hands,
    tMs: f.tMs,
    width: v.width.round(),
    height: v.height.round(),
    captureUs: f.captureUs,
    arrivedUs: f.arrivedUs,
    submitUs: f.submitUs,
    resultUs: f.resultUs,
    sentUs: f.sentUs,
    rateHz: f.rateHz,
    inferenceMs: f.inferenceMs,
    intrinsics: view ?? f.intrinsics,
    head: f.head,
  );
}

/// What [ultraWidePlan] found: the ultra-wide camera, whether Android lets
/// it stream beside the camera ARCore holds, and why.
typedef UltraWidePlan = ({String? id, double? hfovDeg, bool concurrent, String reason});

/// Whether the hands could run on the ultra-wide camera (about 120 degrees
/// on the S22 Ultra) while ARCore holds [mainId]: the widest back camera at
/// least 20 degrees wider than the main one, and a concurrent set from
/// CameraManager.getConcurrentCameraIds that holds both ids (a physical
/// camera inside the logical one ARCore opened cannot be opened on its own
/// beside it). [report] is the camera module's `cameras` answer.
UltraWidePlan ultraWidePlan(Map<String, dynamic> report, {required String mainId}) {
  final cams = [
    for (final c in (report['cameras'] as List? ?? const [])) (c as Map<Object?, Object?>).map((k, v) => MapEntry('$k', v)),
  ];
  Map<String, Object?>? byId(String id) => cams.where((c) => c['id'] == id).firstOrNull;
  final main = byId(mainId);
  final mainFov = (main?['hfovDeg'] as num?)?.toDouble() ?? 70;
  final back = cams.where((c) => c['facing'] == 'back' && c['hfovDeg'] is num).toList()
    ..sort((a, b) => (b['hfovDeg'] as num).compareTo(a['hfovDeg'] as num));
  final wide = back.where((c) => (c['hfovDeg'] as num).toDouble() >= mainFov + 20).firstOrNull;
  if (wide == null) return (id: null, hfovDeg: null, concurrent: false, reason: 'no back camera 20 degrees wider than the main ${mainFov.toStringAsFixed(0)} degrees');
  final id = '${wide['id']}';
  final fov = (wide['hfovDeg'] as num).toDouble();
  final mainPhysical = [for (final p in (main?['physicalIds'] as List? ?? const [])) '$p'];
  if (mainPhysical.contains(id) || wide['logicalOf'] == mainId) {
    final sets = (report['concurrent'] as List? ?? const []);
    return (
      id: id,
      hfovDeg: fov,
      concurrent: false,
      reason: 'the ultra-wide ($id, ${fov.toStringAsFixed(0)} degrees) is a physical camera inside the logical camera $mainId that ARCore holds; '
          'it cannot be opened beside it (concurrent sets: $sets)',
    );
  }
  final sets = [
    for (final s in (report['concurrent'] as List? ?? const [])) [for (final x in s as List) '$x'],
  ];
  final together = sets.any((s) => s.contains(id) && s.contains(mainId));
  return (
    id: id,
    hfovDeg: fov,
    concurrent: together,
    reason: together
        ? 'the ultra-wide ($id, ${fov.toStringAsFixed(0)} degrees) may stream beside $mainId'
        : 'Android lists no concurrent set with $mainId and the ultra-wide $id (sets: $sets)',
  );
}
