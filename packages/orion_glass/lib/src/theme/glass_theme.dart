import 'dart:ui' show lerpDouble;

import 'package:flutter/widgets.dart';

/// Brand constants that never change with the room.
abstract final class OrionBrand {
  /// The accent light. Only the Orion mark and the wordmark use it; no
  /// control is tinted with it.
  static const Color cyan = Color(0xFFA8CCD8);

  /// The cooler glow cyan from the brand kit.
  static const Color glowCyan = Color(0xFFA0D2E6);

  /// Softer accent for labels and secondary emphasis.
  static const Color cyanSoft = Color(0xFF7CB8CE);

  static const String uiFont = 'Inter';

  /// Cap height of [uiFont] in em (Inter 1490 / 2048). Text placed by its
  /// measured cap height (the Home View labels) divides by this.
  static const double uiCapHeight = 0.7275;
  static const String displayFont = 'Playfair Display';
  static const String arabicFont = 'Noto Sans Arabic';
  static const String fontPackage = 'orion_glass';
}

/// Colour tokens of the glass material.
///
/// visionOS has one material for every room: a heavy blur of the backdrop
/// pulled toward a mid grey, white text on top. The two named palettes exist
/// for API stability; [dark] is the material, [light] only lifts the tint a
/// little for a very bright room so the white text keeps its contrast.
class GlassPalette {
  const GlassPalette({
    required this.fill,
    required this.fillTop,
    required this.fillRaised,
    required this.fillPressed,
    required this.stroke,
    required this.specular,
    required this.shadow,
    required this.text,
    required this.textSecondary,
    required this.textTertiary,
    required this.hoverGlow,
    required this.divider,
    required this.keyFill,
    required this.keyFillSpecial,
    required this.isLight,
    this.thin = const Color(0x33FFFFFF),
    this.thinHover = const Color(0x47FFFFFF),
    this.thinDisabled = const Color(0x1AFFFFFF),
    this.selected = const Color(0xF5FFFFFF),
    this.onSelected = const Color(0xFF1C1C1E),
    this.regular = const Color(0x40000000),
    this.thick = const Color(0x73000000),
    this.rimTop = const Color(0x26FFFFFF),
    this.rimSide = const Color(0x14FFFFFF),
    this.bar = const Color(0x59FFFFFF),
    this.barHover = const Color(0xF2FFFFFF),
    this.blue = const Color(0xFF4DA2FF),
  });

  /// The grey the blurred room is pulled toward (rgb 92 at 35%).
  final Color fill;

  /// Extra light at the top of a pane (white 6%, fading by 40% of the height).
  final Color fillTop;

  /// Fill of a hovered control (thin material, hover).
  final Color fillRaised;

  /// Fill of a pressed control.
  final Color fillPressed;

  /// One-pixel rim along the sides.
  final Color stroke;

  /// The rim along the top edge.
  final Color specular;

  /// Shadow cast into the room.
  final Color shadow;

  final Color text;
  final Color textSecondary;
  final Color textTertiary;

  /// Soft glow painted around a hovered control.
  final Color hoverGlow;

  final Color divider;

  /// Keyboard key fill and the dark special key fill.
  final Color keyFill;
  final Color keyFillSpecial;

  /// True for the bright-room variant.
  final bool isLight;

  /// Thin material: buttons and selected rows on glass (white 20%).
  final Color thin;
  final Color thinHover;
  final Color thinDisabled;

  /// A toggled (selected) control: white fill, dark glyph.
  final Color selected;
  final Color onSelected;

  /// Regular material: sidebars (black 25% over the glass).
  final Color regular;

  /// Thick material: text fields, grouped cards, the keyboard's preview strip.
  final Color thick;

  /// The rim: top edge and sides.
  final Color rimTop;
  final Color rimSide;

  /// The window bar's pill and close dot.
  final Color bar;
  final Color barHover;

  /// System blue, for Control Center toggles and selected rows.
  final Color blue;

  static const GlassPalette dark = GlassPalette(
    // The blurred room pulled 28% toward a warm grey rgb(144, 139, 126):
    // glass = 0.72 room + 39 in lum (day and night plateau pairs) plus a warm
    // offset, +1.3 red and -3.7 blue against green, fitted per channel on 892
    // day and night edge pairs of the glass transition clip.
    fill: Color(0x47908B7E),
    fillTop: Color(0x0FFFFFFF),
    fillRaised: Color(0x47FFFFFF),
    fillPressed: Color(0xD9FFFFFF),
    stroke: Color(0x33FFFFFF),
    specular: Color(0x73FFFFFF),
    shadow: Color(0x59000000),
    text: Color(0xFFFFFFFF),
    textSecondary: Color(0xB3FFFFFF),
    textTertiary: Color(0x80FFFFFF),
    hoverGlow: Color(0x2EFFFFFF),
    divider: Color(0x1FFFFFFF),
    keyFill: Color(0x2EFFFFFF),
    keyFillSpecial: Color(0x59000000),
    isLight: false,
  );

  static const GlassPalette light = GlassPalette(
    fill: Color(0x47908B7E),
    fillTop: Color(0x0FFFFFFF),
    fillRaised: Color(0x47FFFFFF),
    fillPressed: Color(0xD9FFFFFF),
    stroke: Color(0x3DFFFFFF),
    specular: Color(0x80FFFFFF),
    shadow: Color(0x40000000),
    text: Color(0xFFFFFFFF),
    textSecondary: Color(0xB3FFFFFF),
    textTertiary: Color(0x80FFFFFF),
    hoverGlow: Color(0x2EFFFFFF),
    divider: Color(0x1FFFFFFF),
    keyFill: Color(0x2EFFFFFF),
    keyFillSpecial: Color(0x59000000),
    isLight: true,
    regular: Color(0x4D000000),
    thick: Color(0x80000000),
  );

  @override
  bool operator ==(Object other) =>
      other is GlassPalette &&
      other.fill == fill &&
      other.fillTop == fillTop &&
      other.fillRaised == fillRaised &&
      other.fillPressed == fillPressed &&
      other.stroke == stroke &&
      other.specular == specular &&
      other.shadow == shadow &&
      other.text == text &&
      other.textSecondary == textSecondary &&
      other.textTertiary == textTertiary &&
      other.hoverGlow == hoverGlow &&
      other.divider == divider &&
      other.keyFill == keyFill &&
      other.keyFillSpecial == keyFillSpecial &&
      other.isLight == isLight &&
      other.thin == thin &&
      other.regular == regular &&
      other.thick == thick &&
      other.selected == selected &&
      other.bar == bar &&
      other.barHover == barHover;

  @override
  int get hashCode => Object.hashAll(<Object>[fill, fillTop, fillRaised, fillPressed, stroke, specular, shadow, text,
      textSecondary, textTertiary, hoverGlow, divider, keyFill, keyFillSpecial, isLight, thin, regular, thick, selected, bar, barHover]);

  /// Every colour token through [f] (a host's comfort cap on the whites, for
  /// example). The kit's own palettes never change.
  GlassPalette map(Color Function(Color c) f) => GlassPalette(
        fill: f(fill),
        fillTop: f(fillTop),
        fillRaised: f(fillRaised),
        fillPressed: f(fillPressed),
        stroke: f(stroke),
        specular: f(specular),
        shadow: f(shadow),
        text: f(text),
        textSecondary: f(textSecondary),
        textTertiary: f(textTertiary),
        hoverGlow: f(hoverGlow),
        divider: f(divider),
        keyFill: f(keyFill),
        keyFillSpecial: f(keyFillSpecial),
        isLight: isLight,
        thin: f(thin),
        thinHover: f(thinHover),
        thinDisabled: f(thinDisabled),
        selected: f(selected),
        onSelected: onSelected,
        regular: f(regular),
        thick: f(thick),
        rimTop: f(rimTop),
        rimSide: f(rimSide),
        bar: f(bar),
        barHover: f(barHover),
        blue: f(blue),
      );

  static GlassPalette lerp(GlassPalette a, GlassPalette b, double t) {
    Color c(Color x, Color y) => Color.lerp(x, y, t)!;
    return GlassPalette(
      fill: c(a.fill, b.fill),
      fillTop: c(a.fillTop, b.fillTop),
      fillRaised: c(a.fillRaised, b.fillRaised),
      fillPressed: c(a.fillPressed, b.fillPressed),
      stroke: c(a.stroke, b.stroke),
      specular: c(a.specular, b.specular),
      shadow: c(a.shadow, b.shadow),
      text: c(a.text, b.text),
      textSecondary: c(a.textSecondary, b.textSecondary),
      textTertiary: c(a.textTertiary, b.textTertiary),
      hoverGlow: c(a.hoverGlow, b.hoverGlow),
      divider: c(a.divider, b.divider),
      keyFill: c(a.keyFill, b.keyFill),
      keyFillSpecial: c(a.keyFillSpecial, b.keyFillSpecial),
      isLight: t >= 0.5,
      thin: c(a.thin, b.thin),
      thinHover: c(a.thinHover, b.thinHover),
      thinDisabled: c(a.thinDisabled, b.thinDisabled),
      selected: c(a.selected, b.selected),
      onSelected: c(a.onSelected, b.onSelected),
      regular: c(a.regular, b.regular),
      thick: c(a.thick, b.thick),
      rimTop: c(a.rimTop, b.rimTop),
      rimSide: c(a.rimSide, b.rimSide),
      bar: c(a.bar, b.bar),
      barHover: c(a.barHover, b.barHover),
      blue: c(a.blue, b.blue),
    );
  }
}

/// Shape tokens. Windows, sheets and the keyboard
/// plate use continuous corners ([GlassShape.continuous]): on the straight-on
/// Hello World capture the window corner fits a superellipse (n 2.9) better
/// than a circle, at a circle-equivalent 46 pt. Ornaments, tab bars, rows
/// and buttons keep circular corners: the 2x tab bar capture fits a circle.
class GlassRadii {
  const GlassRadii({
    this.window = 46,
    this.sheet = 48,
    this.card = 20,
    this.key = 22,
    this.capsule = 999,
    this.menu = 40,
  });

  final double window;
  final double sheet;
  final double card;

  /// Half a 44 pt key: the keys are circles.
  final double key;
  final double capsule;

  /// Control Center panels and popovers.
  final double menu;
}

/// Motion tokens (spec section 12). Springs are well damped; nothing bounces.
class GlassMotion {
  const GlassMotion({
    this.fast = const Duration(milliseconds: 150),
    this.medium = const Duration(milliseconds: 250),
    this.slow = const Duration(milliseconds: 400),
    this.curve = Curves.easeOutCubic,
    this.spring = const SpringDescription(mass: 1, stiffness: 420, damping: 36),
    this.gentleSpring = const SpringDescription(mass: 1, stiffness: 220, damping: 28),
  });

  final Duration fast;
  final Duration medium;
  final Duration slow;
  final Curve curve;

  /// Spring for open, close and focus changes.
  final SpringDescription spring;

  /// Spring for move and resize settling.
  final SpringDescription gentleSpring;
}

/// Type scale (spec section 11): the visionOS text styles at their default
/// sizes, set in Inter at its Display optical size (opsz 32) with the weight
/// and tracking of each role fitted to the captures:
///
/// * titles (20 pt and up): weight 600, tracking -0.009 em
///   (the straight-on Settings window title "General");
/// * rows and body (17 pt): weight 500, tracking +0.0346 em (seventeen
///   Settings rows); smaller sizes follow SF Pro's own tracking table from
///   there;
/// * keyboard labels: weight 400, no tracking ("return", "123").
///
/// Sizes are scaled by SF Pro's cap height over Inter's (0.705 / 0.7275), so
/// the caps of a 17 pt label are as tall as SF Pro's.
class GlassTypography {
  const GlassTypography({required this.textColor, required this.secondary, this.optical = opticalSize, this.weightBoost = 0});

  /// Inter's optical size for every style ([opticalSize] by default). A host
  /// drawing text very small on screen can choose the Text design (14 to
  /// 20), whose letters are wider and more open.
  final double optical;

  /// Added to every weight (0 by default): sturdier strokes for text drawn
  /// at a few px.
  final double weightBoost;

  final Color textColor;
  final Color secondary;

  /// Inter's optical size axis: the Display design throughout.
  static const double opticalSize = 32;

  /// Font size factor that gives SF Pro's cap height at the nominal size.
  static const double sizeScale = 0.705 / OrionBrand.uiCapHeight;

  static const double titleTracking = -0.009;
  static const double rowTracking = 0.0346;
  static const double keyTracking = 0.0;

  /// SF Pro's tracking table (points) for the sizes below 20.
  static double _sfTracking(double size) {
    if (size >= 17) return -0.43;
    if (size >= 16) return -0.31;
    if (size >= 15) return -0.23;
    if (size >= 14) return -0.15;
    if (size >= 13) return -0.08;
    if (size >= 12) return 0;
    return 0.06;
  }

  /// Tracking in em for [size]: the fitted title value from 20 pt, the
  /// fitted row value at 17 pt and SF Pro's steps around it below.
  static double trackingEm(double size) {
    if (size >= 20) return titleTracking;
    return rowTracking + _sfTracking(size) / size - _sfTracking(17) / 17;
  }

  /// Kept for hosts: the tracking in logical px at [size].
  static double trackingFor(double size) => trackingEm(size) * size * sizeScale;

  TextStyle _sf(double size, double weight, {Color? color, double? em, double height = 1.25}) {
    final px = size * sizeScale;
    weight = (weight + weightBoost).clamp(100, 900).toDouble();
    return TextStyle(
      fontFamily: OrionBrand.uiFont,
      package: OrionBrand.fontPackage,
      fontFamilyFallback: const <String>[OrionBrand.arabicFont],
      fontSize: px,
      fontWeight: FontWeight.values[((weight / 100).round() - 1).clamp(0, 8)],
      fontVariations: <FontVariation>[FontVariation.weight(weight), FontVariation('opsz', optical)],
      letterSpacing: (em ?? trackingEm(size)) * px,
      color: color ?? textColor,
      height: height / sizeScale,
      decoration: TextDecoration.none,
    );
  }

  // The visionOS styles.
  TextStyle get extraLargeTitle2 => _sf(48, 600, height: 1.15);
  TextStyle get largeTitle => _sf(34, 600, height: 1.2);
  TextStyle get title1 => _sf(28, 600);
  TextStyle get title2 => _sf(22, 600);
  TextStyle get title3 => _sf(20, 600);
  TextStyle get headline => _sf(17, 600);
  TextStyle get callout => _sf(16, 500);
  TextStyle get subheadline => _sf(15, 500);
  TextStyle get footnote => _sf(13, 500);
  TextStyle get caption1 => _sf(12, 500);
  TextStyle get caption2 => _sf(11, 500);

  // Roles used across the kit (names kept for the hosts).
  TextStyle get title => title2;

  /// Headline: hosts use it for card headings (the window's own navigation
  /// title is [title2]).
  TextStyle get windowTitle => headline;
  TextStyle get body => _sf(17, 500);
  TextStyle get button => headline;
  TextStyle get caption => footnote.copyWith(color: secondary);
  TextStyle get label => _sf(12, 500, color: secondary);
  TextStyle get key => _sf(22, 400, em: keyTracking, height: 1.0);
  TextStyle get keySmall => _sf(15, 400, em: keyTracking, height: 1.0);
  TextStyle get clock => headline;

  /// The Orion wordmark, Playfair Display.
  TextStyle get wordmark => TextStyle(
        fontFamily: OrionBrand.displayFont,
        package: OrionBrand.fontPackage,
        fontSize: 22,
        fontWeight: FontWeight.w500,
        letterSpacing: -0.6,
        color: textColor,
        decoration: TextDecoration.none,
      );
}

/// The full token set, resolved for a room brightness.
class GlassThemeData {
  GlassThemeData({
    required this.palette,
    this.radii = const GlassRadii(),
    this.motion = const GlassMotion(),
    this.blurSigma = 40,
    this.roomBrightness = 0,
    this.minTargetPx = 56,
    this.textOpticalSize = GlassTypography.opticalSize,
    this.textWeightBoost = 0,
  }) : typography = GlassTypography(
          textColor: palette.text,
          secondary: palette.textSecondary,
          optical: textOpticalSize,
          weightBoost: textWeightBoost,
        );

  /// The typography's optical size and weight boost (see [GlassTypography]).
  final double textOpticalSize;
  final double textWeightBoost;

  static final GlassThemeData _dark = GlassThemeData(palette: GlassPalette.dark);
  static final GlassThemeData _light = GlassThemeData(palette: GlassPalette.light, roomBrightness: 1, blurSigma: 48);
  static final Map<int, GlassThemeData> _adaptive = <int, GlassThemeData>{};

  /// The material (visionOS has one). One shared instance.
  factory GlassThemeData.dark() => _dark;

  /// The material in a very bright room: the tint is a little denser.
  factory GlassThemeData.light() => _light;

  /// Tokens blended for a measured room brightness in 0..1.
  factory GlassThemeData.adaptive(double roomBrightness) {
    // Quantised to 1/40 steps and cached: the room brightness jitters every
    // frame and a new theme per frame would repaint every glass layer.
    final t = (roomBrightness.clamp(0.0, 1.0) * 40).round() / 40;
    if (t == 0) return _dark;
    if (t == 1) return _light;
    return _adaptive.putIfAbsent((t * 40).round(), () => _build(t));
  }

  static GlassThemeData _build(double t) => GlassThemeData(
        palette: GlassPalette.lerp(GlassPalette.dark, GlassPalette.light, t),
        roomBrightness: t,
        blurSigma: lerpDouble(40, 48, t)!,
      );

  final GlassPalette palette;
  final GlassRadii radii;
  final GlassMotion motion;
  final GlassTypography typography;

  /// Gaussian sigma of the backdrop blur in logical pixels. visionOS blurs
  /// the room until only broad colour fields remain.
  final double blurSigma;

  /// The measured room brightness this theme was resolved for, 0..1.
  final double roomBrightness;

  /// Smallest hit target in logical pixels. For hand tracking my
  /// rule is about 1.6 cm at the window distance; the host app maps that to
  /// pixels from its projection and passes it here.
  final double minTargetPx;

  Color get accent => OrionBrand.cyan;

  @override
  bool operator ==(Object other) =>
      other is GlassThemeData &&
      other.palette == palette &&
      other.blurSigma == blurSigma &&
      other.roomBrightness == roomBrightness &&
      other.minTargetPx == minTargetPx &&
      other.textOpticalSize == textOpticalSize &&
      other.textWeightBoost == textWeightBoost &&
      identical(other.radii, radii) &&
      identical(other.motion, motion);

  @override
  int get hashCode => Object.hash(palette, blurSigma, roomBrightness, minTargetPx, textOpticalSize, textWeightBoost);

  GlassThemeData copyWith({
    GlassPalette? palette,
    GlassRadii? radii,
    GlassMotion? motion,
    double? blurSigma,
    double? roomBrightness,
    double? minTargetPx,
    double? textOpticalSize,
    double? textWeightBoost,
  }) =>
      GlassThemeData(
        palette: palette ?? this.palette,
        radii: radii ?? this.radii,
        motion: motion ?? this.motion,
        blurSigma: blurSigma ?? this.blurSigma,
        roomBrightness: roomBrightness ?? this.roomBrightness,
        minTargetPx: minTargetPx ?? this.minTargetPx,
        textOpticalSize: textOpticalSize ?? this.textOpticalSize,
        textWeightBoost: textWeightBoost ?? this.textWeightBoost,
      );
}

/// Supplies [GlassThemeData] to the tree.
class GlassTheme extends InheritedWidget {
  const GlassTheme({super.key, required this.data, required super.child});

  final GlassThemeData data;

  static GlassThemeData of(BuildContext context) {
    final t = context.dependOnInheritedWidgetOfExactType<GlassTheme>();
    return t?.data ?? _fallback;
  }

  static final GlassThemeData _fallback = GlassThemeData.dark();

  @override
  bool updateShouldNotify(GlassTheme oldWidget) => oldWidget.data != data;
}

/// Wraps a tree with the glass theme, default text style and directionality
/// so the kit works without any Material or Cupertino app.
class GlassApp extends StatelessWidget {
  const GlassApp({
    super.key,
    required this.child,
    this.theme,
    this.textDirection = TextDirection.ltr,
  });

  final Widget child;
  final GlassThemeData? theme;
  final TextDirection textDirection;

  @override
  Widget build(BuildContext context) {
    final data = theme ?? GlassThemeData.dark();
    return GlassTheme(
      data: data,
      child: Directionality(
        textDirection: textDirection,
        child: DefaultTextStyle(
          style: data.typography.body,
          child: child,
        ),
      ),
    );
  }
}
