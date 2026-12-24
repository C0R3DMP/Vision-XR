import 'dart:math' as math;
import 'dart:ui';

/// The headset as numbers, with the lens model of Google Cardboard's viewer
/// profiles (CardboardDevice.DeviceParams): the lenses sit [interLensM]
/// apart, centred on the screen; a point on the screen d metres from a lens
/// axis is at r = d / [screenToLensM] in screen tan units and is seen at the
/// tan angle  r (1 + k1 r^2 + k2 r^4)  (the lens's pincushion, the same
/// polynomial as Cardboard's PolynomialRadialDistortion::Distort, which maps
/// the real screen to the virtual one; its DistortionMesh places each
/// texture point on the screen with the inverse). The drawing is therefore
/// pre-distorted with the inverse (barrel), so straight lines look straight.
///
/// One number sets the scale: the visible half width of each eye's band
/// ([visibleWidthM] / 4 from the axis) is seen at [fovHalfDeg]. The lens
/// distance and k1, k2 only shape the curve between the axis and that edge.
/// This is the number the Headset fit page's Size slider moves.
class ViewerProfile {
  const ViewerProfile({
    this.name = 'VR Shinecon G05',
    this.screenToLensM = 0.039,
    this.interLensM = 0.062,
    this.fovHalfDeg = 40,
    this.k1 = 0.20,
    this.k2 = 0.10,
    this.hudPlaneM = 1.2,
    this.visibleWidthM = 0.1219,
  });

  final String name;
  final double screenToLensM;

  /// Between the two lens centres; the G05's sliders span about 55 to 65 mm.
  final double interLensM;

  /// The angle at which the edge of the visible band is seen, half of it.
  final double fovHalfDeg;
  final double k1;
  final double k2;

  /// The depth the head-locked controls are drawn at (their convergence).
  final double hudPlaneM;

  /// How much of the screen's long edge shows through the two lenses,
  /// centred on the screen (I measured 121.9 mm on the S22 Ultra).
  final double visibleWidthM;

  /// The compact VR Shinecon G05 I wear: about 80 degrees, IPD
  /// sliders 55 to 65 mm, made for 5.5 to 6.5 inch phones. Retail figures;
  /// the lens distance and k1, k2 are estimates to tune in Headset fit.
  static const g05 = ViewerProfile();

  /// The larger VR Shinecon G10 (90 to 100 degrees by the maker).
  static const g10 = ViewerProfile(
    name: 'VR Shinecon G10',
    screenToLensM: 0.042,
    interLensM: 0.064,
    fovHalfDeg: 45,
    k1: 0.22,
    k2: 0.12,
  );

  static const presets = <ViewerProfile>[g05, g10];

  static ViewerProfile preset(String name) => presets.firstWhere((p) => p.name == name, orElse: () => g05);

  /// The ranges the Headset fit page and adb accept.
  static const ranges = <String, (double, double)>{
    'interLensM': (0.050, 0.075),
    'visibleWidthM': (0.080, 0.160),
    'screenToLensM': (0.025, 0.060),
    'fovHalfDeg': (25, 65),
    'k1': (0, 0.6),
    'k2': (0, 0.4),
    'hudPlaneM': (0.5, 3),
  };

  /// The half width of one eye's visible band, metres.
  double get halfVisibleM => visibleWidthM / 4;

  /// Cardboard's radial polynomial: screen tan units to seen tan units,
  /// before the overall [gain].
  double distort(double r) {
    final r2 = r * r;
    return r * (1 + k1 * r2 + k2 * r2 * r2);
  }

  /// The magnification that puts the visible band's half width at
  /// [fovHalfDeg].
  double get gain => math.tan(fovHalfDeg * math.pi / 180) / distort(halfVisibleM / screenToLensM);

  /// The tan of the angle at which a screen point [dM] from the lens axis is
  /// seen.
  double seenTan(double dM) => gain * distort(dM / screenToLensM);

  /// The inverse of [seenTan]: where on the screen (metres from the axis) a
  /// direction of tan [t] must be drawn. Newton on the monotonic polynomial.
  double screenM(double t) {
    var r = t / gain;
    for (var i = 0; i < 12; i++) {
      final r2 = r * r;
      final f = gain * r * (1 + k1 * r2 + k2 * r2 * r2) - t;
      final df = gain * (1 + 3 * k1 * r2 + 5 * k2 * r2 * r2);
      r -= f / df;
    }
    return r * screenToLensM;
  }

  ViewerProfile copyWith({
    String? name,
    double? screenToLensM,
    double? interLensM,
    double? fovHalfDeg,
    double? k1,
    double? k2,
    double? hudPlaneM,
    double? visibleWidthM,
  }) =>
      ViewerProfile(
        name: name ?? this.name,
        screenToLensM: screenToLensM ?? this.screenToLensM,
        interLensM: interLensM ?? this.interLensM,
        fovHalfDeg: fovHalfDeg ?? this.fovHalfDeg,
        k1: k1 ?? this.k1,
        k2: k2 ?? this.k2,
        hudPlaneM: hudPlaneM ?? this.hudPlaneM,
        visibleWidthM: visibleWidthM ?? this.visibleWidthM,
      );

  /// One number by its JSON name, clamped to [ranges]; null when unknown.
  ViewerProfile? withValue(String key, double v) {
    final range = ranges[key];
    if (range == null) return null;
    final x = v.clamp(range.$1, range.$2).toDouble();
    return switch (key) {
      'interLensM' => copyWith(interLensM: x),
      'visibleWidthM' => copyWith(visibleWidthM: x),
      'screenToLensM' => copyWith(screenToLensM: x),
      'fovHalfDeg' => copyWith(fovHalfDeg: x),
      'k1' => copyWith(k1: x),
      'k2' => copyWith(k2: x),
      'hudPlaneM' => copyWith(hudPlaneM: x),
      _ => null,
    };
  }

  /// One number by its JSON name.
  double? valueOf(String key) => switch (key) {
        'interLensM' => interLensM,
        'visibleWidthM' => visibleWidthM,
        'screenToLensM' => screenToLensM,
        'fovHalfDeg' => fovHalfDeg,
        'k1' => k1,
        'k2' => k2,
        'hudPlaneM' => hudPlaneM,
        _ => null,
      };

  Map<String, Object> toJson() => {
        'name': name,
        'screenToLensM': screenToLensM,
        'interLensM': interLensM,
        'fovHalfDeg': fovHalfDeg,
        'k1': k1,
        'k2': k2,
        'hudPlaneM': hudPlaneM,
        'visibleWidthM': visibleWidthM,
      };

  factory ViewerProfile.fromJson(Map<String, dynamic> j) {
    final base = preset(j['name'] as String? ?? g05.name);
    double n(String k, double d) => (j[k] as num?)?.toDouble() ?? d;
    return ViewerProfile(
      name: j['name'] as String? ?? base.name,
      screenToLensM: n('screenToLensM', base.screenToLensM),
      interLensM: n('interLensM', base.interLensM),
      fovHalfDeg: n('fovHalfDeg', base.fovHalfDeg),
      k1: n('k1', base.k1),
      k2: n('k2', base.k2),
      hudPlaneM: n('hudPlaneM', base.hudPlaneM),
      visibleWidthM: n('visibleWidthM', base.visibleWidthM),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ViewerProfile &&
      other.name == name &&
      other.screenToLensM == screenToLensM &&
      other.interLensM == interLensM &&
      other.fovHalfDeg == fovHalfDeg &&
      other.k1 == k1 &&
      other.k2 == k2 &&
      other.hudPlaneM == hudPlaneM &&
      other.visibleWidthM == visibleWidthM;

  @override
  int get hashCode => Object.hash(name, screenToLensM, interLensM, fovHalfDeg, k1, k2, hudPlaneM, visibleWidthM);

  @override
  String toString() => '$name: lenses ${(interLensM * 1000).toStringAsFixed(1)} mm apart, visible ${(visibleWidthM * 1000).toStringAsFixed(1)} mm, '
      'fov ${(2 * fovHalfDeg).toStringAsFixed(1)} deg, lens ${(screenToLensM * 1000).toStringAsFixed(1)} mm, k1 ${k1.toStringAsFixed(3)}, k2 ${k2.toStringAsFixed(3)}';
}

/// The phone's screen, from what the display reports.
class ScreenGeometry {
  const ScreenGeometry({required this.sizeLogical, required this.pixelRatio, required this.xdpi, this.centreShiftLogical = 0});

  /// Landscape, logical px.
  final Size sizeLogical;
  final double pixelRatio;

  /// Physical pixels per inch along the long edge.
  final double xdpi;

  /// How far right of the app surface's centre the glass's own centre is,
  /// logical px (non-zero only when the app does not cover the whole panel).
  final double centreShiftLogical;

  double get widthM => sizeLogical.width * pixelRatio / xdpi * 0.0254;
  double get logicalPxPerM => sizeLogical.width / widthM;

  /// The glass's centre, logical px from the surface's left edge.
  double get centreX => sizeLogical.width / 2 + centreShiftLogical;

  /// Galaxy S22 Ultra in landscape, until the display reports.
  static const s22Ultra = ScreenGeometry(sizeLogical: Size(882.3, 411.4), pixelRatio: 3.5, xdpi: 500);
}

/// One eye's lens correction: for each screen px of the eye, the px of the
/// undistorted drawing seen there. The fragment shader (shaders/lens.frag)
/// and the test mesh use exactly this.
class LensWarp {
  const LensWarp({
    required this.axis,
    required this.lensPx,
    required this.scale,
    required this.k1,
    required this.k2,
    required this.band,
  });

  /// The lens axis, eye px.
  final Offset axis;

  /// The lens distance in eye px (the radius unit of k1 and k2).
  final double lensPx;

  /// Drawing px per screen px at the axis (gain x focal / lensPx).
  final double scale;
  final double k1;
  final double k2;

  /// The visible band of this eye, eye px; outside it the screen is black.
  final Rect band;

  /// Where the drawing is sampled for the screen px [p].
  Offset sourceFor(Offset p) {
    final d = p - axis;
    final r2 = (d.dx * d.dx + d.dy * d.dy) / (lensPx * lensPx);
    final f = scale * (1 + k1 * r2 + k2 * r2 * r2);
    return axis + d * f;
  }

  /// The uniforms after the engine's u_size, in the shader's order.
  List<double> uniforms(Size eye) => [
        eye.width,
        eye.height,
        axis.dx,
        axis.dy,
        lensPx,
        scale,
        k1,
        k2,
        band.left,
        band.top,
        band.right,
        band.bottom,
      ];

  /// A grid mesh for Canvas.drawVertices: screen positions and the drawing's
  /// texture coordinates (px of the undistorted eye image), as Cardboard's
  /// DistortionMesh pairs them. Only the band is covered.
  (List<Offset>, List<Offset>, List<int>) mesh({int cols = 40, int rows = 40}) {
    final pos = <Offset>[];
    final tex = <Offset>[];
    for (var j = 0; j <= rows; j++) {
      for (var i = 0; i <= cols; i++) {
        final p = Offset(band.left + band.width * i / cols, band.top + band.height * j / rows);
        pos.add(p);
        tex.add(sourceFor(p));
      }
    }
    final idx = <int>[];
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < cols; i++) {
        final a = j * (cols + 1) + i;
        final b = a + 1, c = a + cols + 1, d = c + 1;
        idx.addAll([a, b, d, a, d, c]);
      }
    }
    return (pos, tex, idx);
  }
}

/// Where one eye draws the shared scene inside its half of the screen.
/// The scene is one cyclopean view, its centre straight ahead. Each eye puts
/// that centre on its own optical axis (the lens centre on the screen) and
/// draws undistorted at [pxPerTan]; the lens pass then warps the eye.
/// Ported from Orion MR's EyePlacement.
class EyePlacement {
  const EyePlacement({required this.axis, required this.pxPerTan, required this.towardNoseTan, required this.left, this.band, this.warp});

  /// The optical axis in the eye's half, logical px from its top left.
  final Offset axis;

  /// Logical px of the (undistorted) drawing per tan unit: the focal length
  /// of every projection in this eye.
  final double pxPerTan;

  /// How far toward the nose a point straight ahead on the HUD plane
  /// appears: positive for the left eye, negative for the right.
  final double towardNoseTan;

  final bool left;

  /// The visible band in the eye's half (null in mono: all of it).
  final Rect? band;

  /// The lens correction (null when it is off or in mono).
  final LensWarp? warp;

  /// The two eyes of a headset on [screen]: the lens axes
  /// [ViewerProfile.interLensM] apart around the glass's centre, each eye's
  /// band the half of the visible width on its side. The drawing's focal
  /// length is the one that is 1:1 with the screen at the axis, or less when
  /// the band's edge would need drawing from beyond the eye's half (the warp
  /// then enlarges the centre slightly); both eyes use the smaller value.
  /// Without the lens correction the drawing is linear at the axis's scale.
  ///
  /// [eye] is the laid-out eye (half the drawing surface); the glass's
  /// centre is placed on the surface's centre plus the reported shift, in
  /// case the display's own numbers differ a little from the surface.
  static (EyePlacement, EyePlacement) stereoPair(ViewerProfile v, ScreenGeometry screen, {bool lensCorrection = true, Size? eye}) {
    final eyeW = eye?.width ?? screen.sizeLogical.width / 2;
    final eyeH = eye?.height ?? screen.sizeLogical.height;
    final centreX = eye == null ? screen.centreX : eyeW + screen.centreShiftLogical;
    final pxPerM = screen.logicalPxPerM;
    final lensPx = v.screenToLensM * pxPerM;
    var focal = lensPx / v.gain;
    final axes = <bool, Offset>{};
    final bands = <bool, Rect>{};
    for (final left in [true, false]) {
      final lensX = centreX + (left ? -1 : 1) * v.interLensM / 2 * pxPerM;
      final origin = left ? 0.0 : eyeW;
      final axis = Offset(lensX - origin, eyeH / 2);
      final half = v.visibleWidthM / 2 * pxPerM;
      final bandL = (left ? centreX - half : centreX) - origin;
      final bandR = (left ? centreX : centreX + half) - origin;
      final band = Rect.fromLTRB(bandL.clamp(0, eyeW).toDouble(), 0, bandR.clamp(0, eyeW).toDouble(), eyeH);
      axes[left] = axis;
      bands[left] = band;
      if (lensCorrection) {
        // Each side: the band edge is seen at seenTan(edge); its drawing
        // sits focal x that tan from the axis and must stay in the half.
        for (final (edgePx, roomPx) in [(axis.dx - band.left, axis.dx), (band.right - axis.dx, eyeW - axis.dx)]) {
          if (edgePx <= 0 || roomPx <= 0) continue;
          final t = v.seenTan(edgePx / pxPerM);
          focal = math.min(focal, roomPx / t);
        }
      }
    }
    EyePlacement make(bool left) {
      final axis = axes[left]!;
      return EyePlacement(
        axis: axis,
        pxPerTan: focal,
        towardNoseTan: (left ? 1 : -1) * v.interLensM / 2 / v.hudPlaneM,
        left: left,
        band: bands[left],
        warp: lensCorrection
            ? LensWarp(axis: axis, lensPx: lensPx, scale: v.gain * focal / lensPx, k1: v.k1, k2: v.k2, band: bands[left]!)
            : null,
      );
    }

    return (make(true), make(false));
  }

  factory EyePlacement.screen(ViewerProfile v, ScreenGeometry screen, {required bool left, bool lensCorrection = true}) {
    final (l, r) = stereoPair(v, screen, lensCorrection: lensCorrection);
    return left ? l : r;
  }

  /// Mono: one eye over the whole screen, axis in the middle (the phone in
  /// the hand, no lens).
  factory EyePlacement.mono(ViewerProfile v, ScreenGeometry screen) => EyePlacement(
        axis: Offset(screen.sizeLogical.width / 2, screen.sizeLogical.height / 2),
        pxPerTan: v.screenToLensM * screen.logicalPxPerM,
        towardNoseTan: 0,
        left: true,
      );

  /// A direction given as tan units right and up of straight ahead, at a
  /// depth of [distanceM], to eye px. Nearer things shift toward the nose.
  Offset project(double tanRight, double tanUp, {required double distanceM, required ViewerProfile viewer}) {
    final nose = towardNoseTan == 0 ? 0.0 : towardNoseTan * viewer.hudPlaneM / distanceM;
    return Offset(axis.dx + (tanRight + nose) * pxPerTan, axis.dy - tanUp * pxPerTan);
  }

  /// The inverse of [project] for the left eye: eye px to tan units at
  /// [distanceM].
  (double, double) unproject(Offset px, {required double distanceM, required ViewerProfile viewer}) {
    final nose = towardNoseTan == 0 ? 0.0 : towardNoseTan * viewer.hudPlaneM / distanceM;
    return ((px.dx - axis.dx) / pxPerTan - nose, (axis.dy - px.dy) / pxPerTan);
  }

  /// The half angle the eye sees at the edge of its half, degrees.
  double halfFovDeg(Size eye) => math.atan((eye.width / 2) / pxPerTan) * 180 / math.pi;
}

/// Head-locked controls (the control bar, the toolbar) at about the angle a
/// visionOS ornament has at a window's usual distance: 340 pt of toolbar is
/// 13.6 degrees, a 44 pt button 1.8 degrees.
const double kUiDegPerPt = 0.04;

/// The debug HUD's text: a 150 pt column is 10.5 degrees, an 11 pt line 0.8
/// degrees.
const double kHudDegPerPt = 0.07;
