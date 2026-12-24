import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../theme/glass_theme.dart';

/// How a glass panel reads the room behind it.
enum GlassBackdropMode {
  /// Live blur when the host allows it, tint only otherwise.
  auto,

  /// Always a live BackdropFilter blur (one per panel, clipped to the shape).
  blur,

  /// No backdrop read at all: the translucent tint over whatever is behind.
  tintOnly,
}

/// The visionOS materials.
enum GlassMaterial {
  /// The window glass: the blurred room pulled toward grey.
  glass,

  /// Thin: white 20% over the glass, for buttons and selected rows.
  thin,

  /// Regular: black 25% over the glass, for sidebars.
  regular,

  /// Thick: black 45% over the glass, for text fields and grouped cards.
  thick,

  /// Borderless: no fill at rest, the thin fill on hover (buttons in
  /// ornaments and toolbars).
  borderless,

  /// Nothing painted but the child (plain windows, the Home View).
  none,
}

/// Host settings for backdrop reads.
///
/// The passthrough behind the windows is live video, so the blur cannot be
/// baked into a cached layer. The host chooses between three costs:
///
/// * `liveBlur: true` and a [BackdropGroup] above the windows: every window
///   does one grouped backdrop read per frame (the engine blurs the backdrop
///   once and all windows sample it). This is the visionOS look.
/// * `blurredRoom`: the host hands over a small, already blurred frame of the
///   room (for example the passthrough texture downsampled 8x and blurred on
///   the GPU) and its logical size. Windows sample it with one drawImageRect,
///   no per-frame blur at all. Cheapest faithful look.
/// * neither: tint only, for the lowest-end budget.
class GlassBackdropScope extends InheritedWidget {
  const GlassBackdropScope({
    super.key,
    required super.child,
    this.liveBlur = true,
    this.blurredRoom,
    this.roomSize,
    this.shadows = true,
  });

  /// Whether panels draw their drop shadow (a blurred path, per panel per
  /// frame); a host on a tight frame budget turns it off.
  final bool shadows;

  /// Whether panels may use a per-frame BackdropFilter.
  final bool liveBlur;

  /// Pre-blurred frame of the room, if the host has one.
  final ui.Image? blurredRoom;

  /// The logical size [blurredRoom] covers (the overlay's size).
  final Size? roomSize;

  static GlassBackdropScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassBackdropScope>();

  @override
  bool updateShouldNotify(GlassBackdropScope oldWidget) =>
      oldWidget.liveBlur != liveBlur ||
      oldWidget.blurredRoom != blurredRoom ||
      oldWidget.roomSize != roomSize ||
      oldWidget.shadows != shadows;
}

/// A rounded rectangle whose corners are either circular arcs or visionOS
/// continuous corners.
///
/// [smoothing] 0 draws circular corners (the ornaments, tab bars, rows and
/// buttons, whose captured corners fit circles). 1 draws the window corner
/// traced on Apple's straight-on Hello World capture: each corner is a
/// superellipse quadrant |x/a|^n + |y/a|^n = 1 with n = 2.9 that leaves the
/// straight edge at a = 1.375 x [radius] from the corner, so it eases into
/// the edge over a longer run than a circle but crosses the diagonal where a
/// circle of [radius] would. [radius] >=
/// half the short side gives a capsule, always with circular ends.
///
/// The curve is built as a path, not with RSuperellipse, which the Skia
/// backend (the test renderer, older GPUs) draws as a plain RRect.
@immutable
class GlassShape {
  const GlassShape(this.radius, {this.smoothing = 0});

  const GlassShape.capsule()
      : radius = 9999,
        smoothing = 0;

  /// A visionOS continuous corner of the given circle-equivalent radius.
  const GlassShape.continuous(this.radius) : smoothing = 1;

  final double radius;

  /// 0 circular, 1 the visionOS window corner; values between blend the
  /// exponent and the span.
  final double smoothing;

  /// Superellipse exponent of a fully smoothed corner (measured n 2.84 and
  /// 2.96 on the two clean corners of hig_window_2d.png).
  static const double continuousExponent = 2.9;

  /// Where a fully smoothed corner meets the straight edge, in radii from
  /// the corner (measured 1.35 and 1.40).
  static const double continuousSpan = 1.375;

  bool _isCapsule(Rect rect) => radius >= rect.shortestSide / 2 - 0.01;

  RRect rrect(Rect rect) {
    final r = radius.clamp(0.0, rect.shortestSide / 2);
    return RRect.fromRectAndRadius(rect, Radius.circular(r));
  }

  /// Kept for callers that used the superellipse form.
  RRect rsuperellipse(Rect rect) => rrect(rect);

  /// The superellipse exponent and the span of each corner for [rect].
  (double, double) cornerFor(Rect rect) {
    final s = smoothing.clamp(0.0, 1.0);
    final r = radius.clamp(0.0, rect.shortestSide / 2);
    final n = 2 + (continuousExponent - 2) * s;
    final span = math.min(r * (1 + (continuousSpan - 1) * s), rect.shortestSide / 2);
    return (n, span);
  }

  Path path(Rect rect) {
    if (smoothing <= 0 || radius <= 0 || _isCapsule(rect)) return Path()..addRRect(rrect(rect));
    final (n, a) = cornerFor(rect);
    const steps = 24;
    final path = Path();
    // One quadrant of |x|^n + |y|^n = 1, from the top edge to the side edge,
    // as (dx, dy) offsets from the corner's centre (a, a) inward.
    final pts = <Offset>[];
    for (var i = 0; i <= steps; i++) {
      final t = i / steps * math.pi / 2;
      final c = math.cos(t), sn = math.sin(t);
      pts.add(Offset(a * math.pow(c, 2 / n).toDouble(), a * math.pow(sn, 2 / n).toDouble()));
    }
    // Top-right corner: centre (right - a, top + a); walk from the top edge (t = 90 deg) down to the right edge.
    void corner(Offset centre, double sx, double sy, bool reverse) {
      final seq = reverse ? pts.reversed : pts;
      for (final p in seq) {
        path.lineTo(centre.dx + sx * p.dx, centre.dy + sy * p.dy);
      }
    }

    path.moveTo(rect.left + a, rect.top);
    path.lineTo(rect.right - a, rect.top);
    corner(Offset(rect.right - a, rect.top + a), 1, -1, true);
    path.lineTo(rect.right, rect.bottom - a);
    corner(Offset(rect.right - a, rect.bottom - a), 1, 1, false);
    path.lineTo(rect.left + a, rect.bottom);
    corner(Offset(rect.left + a, rect.bottom - a), -1, 1, true);
    path.lineTo(rect.left, rect.top + a);
    corner(Offset(rect.left + a, rect.top + a), -1, -1, false);
    path.close();
    return path;
  }

  @override
  bool operator ==(Object other) => other is GlassShape && other.radius == radius && other.smoothing == smoothing;

  @override
  int get hashCode => Object.hash(radius, smoothing);
}

/// The glass material. Paints shadow, backdrop blur, the grey tint, the
/// material layer and the rim around [child].
///
/// Interactive state is passed in as two floats so callers can animate them:
/// [raise] is the hover amount (0..1), [press] the pressed amount (0..1).
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    this.child,
    this.shape = const GlassShape(20),
    this.raise = 0,
    this.press = 0,
    this.elevation = 0,
    this.specular = true,
    this.padding = EdgeInsets.zero,
    this.backdrop = GlassBackdropMode.auto,
    this.tint,
    this.opacity = 1,
    this.repaintBoundary = true,
    this.dim = 0,
    this.material = GlassMaterial.glass,
    this.selected = false,
    this.disabled = false,
  });

  final Widget? child;
  final GlassShape shape;
  final double raise;
  final double press;

  /// Shadow strength, 0 for none, 1 for a floating window.
  final double elevation;

  /// Draw the rim (the 1 pt light edge).
  final bool specular;
  final EdgeInsets padding;
  final GlassBackdropMode backdrop;

  /// Optional extra wash over the fill.
  final Color? tint;

  /// Whole-panel opacity, used when windows fade in and out. Prefer [dim]
  /// for a resting state: an Opacity layer above a backdrop blur costs a
  /// saveLayer and can blend wrongly.
  final double opacity;

  /// 0..1 darkens the pane in the painter (a window under a sheet).
  final double dim;

  /// Which visionOS material this surface is.
  final GlassMaterial material;

  /// A toggled control: white fill (the thin material's selected state).
  final bool selected;

  /// An unavailable control: the thin fill drops to white 10%.
  final bool disabled;

  /// Wrap the chrome in a RepaintBoundary so moving the panel does not repaint
  /// it. Turn off for tiny panels where the layer costs more than the paint.
  final bool repaintBoundary;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final scope = GlassBackdropScope.maybeOf(context);
    final liveBlur = material == GlassMaterial.glass &&
        switch (backdrop) {
          GlassBackdropMode.tintOnly => false,
          GlassBackdropMode.blur => true,
          GlassBackdropMode.auto => scope?.liveBlur ?? true,
        };
    final sampled = scope?.blurredRoom;

    Widget content = Padding(padding: padding, child: child);

    if (material != GlassMaterial.none) {
      content = CustomPaint(
        painter: _GlassFillPainter(
          theme: theme,
          shape: shape,
          raise: raise,
          press: press,
          dim: dim,
          tint: tint,
          material: material,
          selected: selected,
          disabled: disabled,
          // The blurred room is only painted by the base glass; layers on
          // top of it (thin, regular, thick) sit on their window's blur.
          room: liveBlur || material != GlassMaterial.glass ? null : sampled,
          roomSize: scope?.roomSize,
        ),
        foregroundPainter: specular
            ? _GlassRimPainter(theme: theme, shape: shape, raise: raise, material: material, dim: dim)
            : null,
        child: content,
      );
    }

    if (dim > 0) {
      // A sheet's parent dims as a whole, its content too: lum x 0.70 in
      // hig_sheet frames 1 and 3 (six points, 0.70 to 0.71).
      content = CustomPaint(foregroundPainter: _DimPainter(shape, dim), child: content);
    }

    if (liveBlur && sampled == null) {
      final filter = ui.ImageFilter.blur(
        sigmaX: theme.blurSigma,
        sigmaY: theme.blurSigma,
        tileMode: TileMode.mirror,
      );
      final grouped = BackdropGroup.of(context) != null;
      content = ClipPath(
        clipper: _ShapeClipper(shape),
        clipBehavior: Clip.antiAlias,
        child: grouped ? BackdropFilter.grouped(filter: filter, child: content) : BackdropFilter(filter: filter, child: content),
      );
    }

    if (elevation > 0 && (scope?.shadows ?? true)) {
      content = CustomPaint(
        painter: _GlassShadowPainter(theme: theme, shape: shape, elevation: elevation, raise: raise),
        child: content,
      );
    }

    if (opacity < 1) {
      content = Opacity(opacity: opacity.clamp(0, 1), child: content);
    }

    return repaintBoundary ? RepaintBoundary(child: content) : content;
  }
}

class _DimPainter extends CustomPainter {
  _DimPainter(this.shape, this.dim);
  final GlassShape shape;
  final double dim;

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawPath(shape.path(Offset.zero & size), Paint()..color = Color.fromRGBO(0, 0, 0, 0.30 * dim));

  @override
  bool shouldRepaint(_DimPainter old) => old.dim != dim || old.shape != shape;
}

class _ShapeClipper extends CustomClipper<Path> {
  const _ShapeClipper(this.shape);
  final GlassShape shape;

  @override
  Path getClip(Size size) => shape.path(Offset.zero & size);

  @override
  bool shouldReclip(_ShapeClipper old) => old.shape != shape;
}

class _GlassShadowPainter extends CustomPainter {
  _GlassShadowPainter({required this.theme, required this.shape, required this.elevation, required this.raise});

  final GlassThemeData theme;
  final GlassShape shape;
  final double elevation;
  final double raise;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // Spec: offset 12 down, blur 30, black 35% for a window (elevation 1).
    final lift = 12.0 * elevation + 4.0 * raise;
    final sigma = 15.0 * elevation + 4.0 * raise;
    final shadowRect = rect.shift(Offset(0, lift)).deflate(6);
    final paint = Paint()
      ..color = theme.palette.shadow.withValues(alpha: theme.palette.shadow.a * (0.6 + 0.4 * elevation))
      ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, sigma);
    // Only outside the pane: the backdrop blur samples what is behind the
    // glass, and a shadow under it would darken the material itself.
    final outside = Path()
      ..addRect(rect.inflate(sigma * 4 + lift))
      ..addPath(shape.path(rect), Offset.zero)
      ..fillType = PathFillType.evenOdd;
    canvas.save();
    canvas.clipPath(outside);
    canvas.drawPath(shape.path(shadowRect), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlassShadowPainter old) =>
      old.elevation != elevation || old.raise != raise || old.theme != theme || old.shape != shape;
}

class _GlassFillPainter extends CustomPainter {
  _GlassFillPainter({
    required this.theme,
    required this.shape,
    required this.raise,
    required this.press,
    required this.dim,
    required this.tint,
    required this.material,
    required this.selected,
    required this.disabled,
    required this.room,
    required this.roomSize,
  });

  final GlassThemeData theme;
  final GlassShape shape;
  final double raise;
  final double press;
  final double dim;
  final Color? tint;
  final GlassMaterial material;
  final bool selected;
  final bool disabled;
  final ui.Image? room;
  final Size? roomSize;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final path = shape.path(rect);
    final p = theme.palette;

    if (room != null && roomSize != null) {
      // Sample the pre-blurred room at this panel's position on screen.
      canvas.save();
      canvas.clipPath(path);
      final m = canvas.getTransform();
      final origin = MatrixUtils.transformPoint(Matrix4.fromFloat64List(m), Offset.zero);
      final sx = room!.width / roomSize!.width;
      final sy = room!.height / roomSize!.height;
      final src = Rect.fromLTWH(origin.dx * sx, origin.dy * sy, size.width * sx, size.height * sy);
      canvas.drawImageRect(room!, src, rect, Paint()..filterQuality = FilterQuality.low);
      canvas.restore();
    }

    switch (material) {
      case GlassMaterial.glass:
        // The grey pull, then the light from above.
        canvas.drawPath(path, Paint()..color = p.fill);
        canvas.drawPath(
          path,
          Paint()
            ..shader = ui.Gradient.linear(
              rect.topCenter,
              Offset(rect.center.dx, rect.top + rect.height * 0.4),
              <Color>[p.fillTop, p.fillTop.withValues(alpha: 0)],
            ),
        );
      case GlassMaterial.regular:
        canvas.drawPath(path, Paint()..color = p.regular);
      case GlassMaterial.thick:
        canvas.drawPath(path, Paint()..color = p.thick);
      case GlassMaterial.thin:
        final base = selected
            ? p.selected
            : disabled
                ? p.thinDisabled
                : p.thin;
        canvas.drawPath(path, Paint()..color = Color.lerp(base, p.fillPressed, press * 0.5)!);
      case GlassMaterial.borderless:
        if (selected) {
          canvas.drawPath(path, Paint()..color = p.selected);
        } else if (raise > 0 || press > 0) {
          final hover = p.thin.withValues(alpha: p.thin.a * raise);
          canvas.drawPath(path, Paint()..color = Color.lerp(hover, p.fillPressed, press * 0.5)!);
        }
      case GlassMaterial.none:
        break;
    }

    if (raise > 0 && !selected && !disabled && material != GlassMaterial.none) {
      // The hover highlight: a soft white spot inside the element, centred
      // toward its lower right (hig_button_hover.png minus hig_button_idle.png:
      // +14 lum at 0.69 of the width, a Gaussian falloff of 0.61 of the
      // width, nothing outside the edge). Panels that are not buttons get the
      // same spot, wider.
      final small = material == GlassMaterial.thin || material == GlassMaterial.borderless;
      // The spot scales with both sides, so a wide capsule or a row lights
      // across its whole length, as a round button does.
      final c = Offset(rect.left + rect.width * 0.69, rect.top + rect.height * 0.69);
      final k = small ? 0.61 : 0.9;
      final peak = p.hoverGlow.a * raise * (small ? 1 : 0.6);
      const fall = <double>[1, 0.78, 0.37, 0.105, 0.018];
      canvas.save();
      canvas.clipPath(path);
      canvas.translate(c.dx, c.dy);
      canvas.scale(rect.width, rect.height);
      canvas.drawCircle(
        Offset.zero,
        2 * k,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset.zero,
            2 * k,
            <Color>[for (final f in fall) p.hoverGlow.withValues(alpha: peak * f)],
            const <double>[0, 0.25, 0.5, 0.75, 1],
          ),
      );
      canvas.restore();
    }

    if (tint != null) {
      canvas.drawPath(path, Paint()..color = tint!);
    }

  }

  @override
  bool shouldRepaint(_GlassFillPainter old) =>
      old.raise != raise ||
      old.press != press ||
      old.dim != dim ||
      old.theme != theme ||
      old.tint != tint ||
      old.material != material ||
      old.selected != selected ||
      old.disabled != disabled ||
      old.room != room ||
      old.roomSize != roomSize ||
      old.shape != shape;
}

/// The 1 pt rim: bright along the top, lighter at the sides, gone at the
/// bottom (spec section 7).
class _GlassRimPainter extends CustomPainter {
  _GlassRimPainter({required this.theme, required this.shape, required this.raise, required this.material, required this.dim});

  final GlassThemeData theme;
  final GlassShape shape;
  final double raise;
  final GlassMaterial material;
  final double dim;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final p = theme.palette;
    // Small controls (buttons, fields, rows) show no rim in the captures.
    if (material == GlassMaterial.borderless || material == GlassMaterial.thin || material == GlassMaterial.thick) return;
    final top = p.rimTop;
    final side = p.rimSide;
    final fade = 1 - 0.6 * dim;
    if (shape.radius >= size.shortestSide / 2 - 0.5) {
      // Glass capsules (ornaments, tab bars) catch the light on their round
      // ends, the long edges hardly at all (about +4 lum). A horizontal
      // capsule (hig_toolbar_notes.png): leading end +69 lum (white 45%),
      // trailing end +40 (25%). A vertical one (hig_tab_bar_collapsed.png):
      // top end +34 (23%), bottom end +11 (7%).
      final horizontal = size.width >= size.height;
      final end = Color.fromRGBO(255, 255, 255, (horizontal ? 0.45 : 0.23) * fade);
      final far = Color.fromRGBO(255, 255, 255, (horizontal ? 0.25 : 0.07) * fade);
      final mid = Color.fromRGBO(255, 255, 255, 0.04 * fade);
      final f = (horizontal ? size.height : size.width) / 2 / (horizontal ? size.width : size.height);
      canvas.drawPath(
        shape.path(rect.deflate(0.5)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..shader = ui.Gradient.linear(
            horizontal ? rect.centerLeft : rect.topCenter,
            horizontal ? rect.centerRight : rect.bottomCenter,
            <Color>[end, mid, mid, far],
            <double>[0, f, 1 - f, 1],
          ),
      );
      return;
    }
    // Lit from the upper left: the top edge and the left side carry the
    // rim, the right side and the bottom none (sheet clip frame 1: top +11
    // to +40 lum, left side +16, right side 0).
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = ui.Gradient.linear(
        rect.topLeft,
        rect.bottomRight,
        <Color>[
          top.withValues(alpha: (top.a + 0.1 * raise).clamp(0, 1) * fade),
          side.withValues(alpha: side.a * fade),
          side.withValues(alpha: 0),
        ],
        const <double>[0, 0.35, 0.8],
      );
    canvas.drawPath(shape.path(rect.deflate(0.5)), paint);
  }

  @override
  bool shouldRepaint(_GlassRimPainter old) =>
      old.raise != raise || old.theme != theme || old.material != material || old.dim != dim || old.shape != shape;
}
