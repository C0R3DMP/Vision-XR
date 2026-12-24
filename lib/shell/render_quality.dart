import 'dart:math' as math;
import 'dart:ui';


import '../windows/web_window_options.dart';
import '../windows/window_manager_impl.dart';
import 'comfort.dart';
import 'scene.dart';

/// The pixel chain of a window, from its texture to the phone's screen, and
/// the texture size that suits it.
///
/// A window goes through two resamplings: its texture is drawn into the
/// eye's layer (the undistorted drawing, at the device's px), then the lens
/// pass samples that layer for every screen px. On the S22 Ultra in the G05
/// at the default fit:
///
/// * the eye layer has `focalPx x dpr` px per tan unit: 203 x 3.5 = 710, so
///   12.4 px per degree straight ahead;
/// * the lens pass reads [LensWarp.scale] drawing px per screen px at the
///   axis (0.86): the screen shows 14.5 px per degree there, so the centre
///   of the drawing is magnified 1.17 times (less toward the edge of the
///   band). That step belongs to the projection; it is reported here, not
///   changed;
/// * a web window's texture was 810 px wide (320 dpi) for a 0.5 m reel at
///   1.2 m, 296 layer px: a 2.7 times minification through bilinear
///   sampling with no mipmaps (external textures have none). Bilinear
///   filtering reads 2 x 2 texels, so above 2 times it skips texels; thin
///   text strokes then flicker as the head moves (the shimmer) and the
///   letters lose weight.
///
/// The fix is to match, not to add: the texture is made [supersample]
/// times the window's layer px (1.5, inside bilinear's alias-free range up
/// to 2), the CSS layout is kept (the page is laid out at the same CSS px,
/// at a lower device scale factor), so the page renders its text at the px
/// it will be seen at, once, and the one downscale is clean. A window later
/// made 1.33 times larger reads at 1.1; one made 0.75 times smaller at 2.0.
abstract final class RenderQuality {
  /// Texture px per layer px at creation.
  static const double supersample = 1.5;

  /// Bilinear without mipmaps is alias free up to this minification.
  static const double maxMinification = 2.0;

  /// Texture widths are multiples of this (codec and GPU friendly).
  static const int quantum = 16;

  /// The smallest texture width a window gets (very far windows).
  static const int minTextureWidth = 320;

  /// The lowest density a page renders at: half a device px per CSS px.
  static const int minDpi = 80;

  /// The device px of the eye's layer per tan unit.
  static double layerPxPerTan(SceneGeometry scene, double dpr) => scene.focalPx * dpr;

  /// The eye layer's px per degree straight ahead.
  static double layerPxPerDeg(SceneGeometry scene, double dpr) => layerPxPerTan(scene, dpr) * math.tan(math.pi / 180);

  /// The screen's px per degree at the lens axis (the lens pass divides by
  /// its scale there); the layer's own without the pass.
  static double screenPxPerDeg(SceneGeometry scene, double dpr, {bool left = true}) {
    final w = scene.warp(left);
    return layerPxPerDeg(scene, dpr) / (w?.scale ?? 1);
  }

  /// The lens pass's magnification of the drawing at the axis (above 1:
  /// the screen shows more px than the layer has there).
  static double lensMagnification(SceneGeometry scene, {bool left = true}) => 1 / (scene.warp(left)?.scale ?? 1);

  /// A window's width in the eye layer's device px, seen straight on.
  static double windowLayerPx(SceneGeometry scene, double dpr, {required double widthM, required double distanceM}) =>
      widthM / distanceM * layerPxPerTan(scene, dpr);

  /// A window's angular width, degrees.
  static double windowDeg({required double widthM, required double distanceM}) => 2 * math.atan(widthM / 2 / distanceM) * 180 / math.pi;

  /// The texture width for a window: [supersample] times its layer px,
  /// never above the spec's own [maxWidth], at least [minTextureWidth], in
  /// steps of [quantum].
  static int textureWidth(SceneGeometry scene, double dpr, {required double widthM, required double distanceM, required int maxWidth}) {
    final want = windowLayerPx(scene, dpr, widthM: widthM, distanceM: distanceM) * supersample;
    final q = (want / quantum).ceil() * quantum;
    return q.clamp(math.min(minTextureWidth, maxWidth), maxWidth);
  }

  /// The texture and density for a web window of [cssSize] CSS px drawn
  /// [widthM] wide at [distanceM]: the same CSS layout at the matched
  /// resolution. The density is the virtual display's dpi (160 is one
  /// device px per CSS px).
  static ({Size texture, int dpi}) webTexture(
    SceneGeometry scene,
    double dpr, {
    required Size cssSize,
    required double widthM,
    required double distanceM,
    required int maxWidth,
  }) {
    var w = textureWidth(scene, dpr, widthM: widthM, distanceM: distanceM, maxWidth: maxWidth);
    // Never below half a device px per CSS px (very far windows): the
    // texture grows instead, so the CSS layout is always the spec's.
    final floor = (cssSize.width * minDpi / 160 / quantum).ceil() * quantum;
    if (w < floor) w = math.min(floor, math.max(maxWidth, floor));
    final h = (w * cssSize.height / cssSize.width).round();
    final dpi = (160 * w / cssSize.width).round();
    return (texture: Size(w.toDouble(), h.toDouble()), dpi: dpi);
  }

  /// How many texture px fall on one layer px (the minification).
  static double minification(SceneGeometry scene, double dpr, {required double textureWidth, required double widthM, required double distanceM}) =>
      textureWidth / windowLayerPx(scene, dpr, widthM: widthM, distanceM: distanceM);

  /// The size on the screen, in screen px at the lens axis, of a font of
  /// [fontPx] (CSS or logical px) in content laid out [contentWidthPx] wide
  /// and drawn [widthM] wide at [distanceM].
  static double fontScreenPx(
    SceneGeometry scene,
    double dpr, {
    required double fontPx,
    required double contentWidthPx,
    required double widthM,
    required double distanceM,
  }) =>
      fontPx / contentWidthPx * windowLayerPx(scene, dpr, widthM: widthM, distanceM: distanceM) * lensMagnification(scene);

  /// The angle of a font of [fontPx] in such content, degrees.
  static double fontDeg({required double fontPx, required double contentWidthPx, required double widthM, required double distanceM}) =>
      math.atan(fontPx / contentWidthPx * widthM / distanceM) * 180 / math.pi;
}

/// Wires the matched textures and the page options into the window
/// manager: every web window is created at [RenderQuality.webTexture] for
/// its width and distance (logged under `window`), with the comfort
/// setting's dark pages unless the window chose its own.
void installWebQuality(WindowManagerImpl wm, ComfortSettings comfort, SceneGeometry Function() scene, double Function() dpr) {
  wm.webResolution = (spec, anchor) {
    if (!comfort.matchTextures) return (texture: spec.texturePx, dpi: spec.dpi);
    final s = scene();
    final r = RenderQuality.webTexture(
      s,
      dpr(),
      cssSize: spec.nominalSize,
      widthM: spec.widthM,
      distanceM: anchor.distanceM,
      maxWidth: spec.texturePx.width.round(),
    );
    return r;
  };
  wm.webOptions = (spec) {
    final own = WebWindowOptions.of(spec) ?? const WebWindowOptions();
    return own.darkPages == null ? own.copyWith(darkPages: comfort.darkPages) : own;
  };
}
