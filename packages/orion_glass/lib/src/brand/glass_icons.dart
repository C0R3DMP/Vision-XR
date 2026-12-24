import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../theme/glass_theme.dart';
import 'glyph_data.dart';

/// The kit's glyphs. Most are Framework7 Icons (MIT), an open-source set drawn
/// in the style of Apple's SF Symbols, chosen over Lucide, Iconoir and
/// Phosphor because it is the closest to the visionOS symbols in the
/// reference captures. Their path data is in
/// glyph_data.dart; each is painted on a 56-unit box the size of the glyph's
/// point size (a toolbar symbol is a 22 pt box in a 44 pt button), filled and
/// outlined by one unit, which brings the weight to the medium symbols
/// visionOS uses on glass. The Orion sparkle, the resize arc and the HIG's
/// dashed placeholder square stay drawn by hand. None of Apple's symbol
/// artwork is shipped.
enum GlassIcons {
  close,
  chevronLeft,
  chevronRight,
  chevronUp,
  chevronDown,
  plus,
  minus,
  search,
  mic,
  micOff,
  keyboard,
  globe,
  shift,
  shiftLock,
  backspace,
  enter,
  battery,
  wifi,
  sparkle,
  home,
  grid,
  check,
  more,
  resize,
  eye,
  eyeOff,
  send,
  star,
  apps,
  people,
  environments,
  emoji,
  share,
  compose,
  gear,
  folder,
  photo,
  compass,
  musicNote,
  bell,
  speaker,
  moon,
  hourglass,
  video,
  person,
  undo,
  redo,
  textFormat,
  checklist,
  table,
  paperclip,
  markup,

  /// A five-point star and a dashed rounded square: the placeholder glyphs
  /// of the HIG's tab bar and button illustrations, for the side-by-side
  /// pictures.
  star5,
  dashedSquare,
}

/// Paints one [GlassIcons] glyph in [color] at [size].
class GlassIcon extends StatelessWidget {
  const GlassIcon(this.icon, {super.key, this.size = 20, this.color, this.strokeWidth});

  final GlassIcons icon;
  final double size;
  final Color? color;
  final double? strokeWidth;

  @override
  Widget build(BuildContext context) {
    final c = color ?? GlassTheme.of(context).palette.text;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: GlassIconPainter(icon, c, strokeWidth ?? size * 0.1),
      ),
    );
  }
}

/// The painter behind [GlassIcon], usable directly from other painters.
class GlassIconPainter extends CustomPainter {
  GlassIconPainter(this.icon, this.color, this.stroke);

  final GlassIcons icon;
  final Color color;
  final double stroke;

  /// Paints [icon] centred in [rect] on [canvas].
  static void paintIn(Canvas canvas, Rect rect, GlassIcons icon, Color color, {double? stroke}) {
    canvas.save();
    canvas.translate(rect.left, rect.top);
    GlassIconPainter(icon, color, stroke ?? rect.shortestSide * 0.1).paint(canvas, rect.size);
    canvas.restore();
  }

  static final Map<String, Path> _glyphs = <String, Path>{};

  /// The parsed path of [icon] on its 56-unit box, or null when the glyph
  /// is drawn by hand.
  static Path? glyphPath(GlassIcons icon) {
    final d = glyphPathData[icon.name];
    if (d == null) return null;
    return _glyphs.putIfAbsent(
      icon.name,
      () => parseSvgPath(d)..fillType = glyphEvenOdd.contains(icon.name) ? PathFillType.evenOdd : PathFillType.nonZero,
    );
  }

  /// Parses SVG path data: every command of the SVG 1.1 path grammar
  /// (M L H V C S Q T A Z, absolute and relative, implicit repeats, packed
  /// numbers and arc flags as written by minifiers).
  static Path parseSvgPath(String d) => _SvgPathParser(d).parse();

  /// One unit of outline on the 56 box (see the class comment).
  static const double glyphOutline = 1.0;

  void _paintGlyph(Canvas canvas, Size size, Path glyph) {
    final s = size.shortestSide;
    final k = s / 56;
    canvas.save();
    canvas.translate((size.width - s) / 2, (size.height - s) / 2);
    canvas.scale(k);
    final translucent = color.a < 1;
    final opaque = color.withValues(alpha: 1);
    if (translucent) {
      canvas.saveLayer(const Rect.fromLTWH(-4, -4, 64, 64), Paint()..color = Color.fromRGBO(0, 0, 0, color.a));
    }
    canvas.drawPath(glyph, Paint()..color = opaque);
    canvas.drawPath(
      glyph,
      Paint()
        ..color = opaque
        ..style = PaintingStyle.stroke
        ..strokeWidth = glyphOutline
        ..strokeJoin = StrokeJoin.round,
    );
    if (translucent) canvas.restore();
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final glyph = glyphPath(icon);
    if (glyph != null) {
      _paintGlyph(canvas, size, glyph);
      return;
    }
    final s = size.shortestSide;
    final c = Offset(size.width / 2, size.height / 2);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color;
    // Unit helpers: u(x) maps 0..1 across the glyph box.
    double u(double v) => c.dx - s / 2 + v * s;
    double v(double y) => c.dy - s / 2 + y * s;
    Offset p(double x, double y) => Offset(u(x), v(y));

    switch (icon) {
      case GlassIcons.gear:
      case GlassIcons.folder:
      case GlassIcons.photo:
      case GlassIcons.compass:
      case GlassIcons.musicNote:
      case GlassIcons.bell:
      case GlassIcons.speaker:
      case GlassIcons.moon:
      case GlassIcons.hourglass:
      case GlassIcons.video:
      case GlassIcons.person:
      case GlassIcons.undo:
      case GlassIcons.redo:
      case GlassIcons.textFormat:
      case GlassIcons.checklist:
      case GlassIcons.table:
      case GlassIcons.paperclip:
      case GlassIcons.markup:
        // Path glyphs only (Framework7); no hand-drawn fallback.
        break;
      case GlassIcons.close:
        canvas.drawLine(p(0.28, 0.28), p(0.72, 0.72), line);
        canvas.drawLine(p(0.72, 0.28), p(0.28, 0.72), line);
      case GlassIcons.chevronLeft:
        canvas.drawPath(Path()..moveTo(u(0.6), v(0.25))..lineTo(u(0.38), v(0.5))..lineTo(u(0.6), v(0.75)), line);
      case GlassIcons.chevronRight:
        canvas.drawPath(Path()..moveTo(u(0.4), v(0.25))..lineTo(u(0.62), v(0.5))..lineTo(u(0.4), v(0.75)), line);
      case GlassIcons.chevronUp:
        canvas.drawPath(Path()..moveTo(u(0.25), v(0.6))..lineTo(u(0.5), v(0.38))..lineTo(u(0.75), v(0.6)), line);
      case GlassIcons.chevronDown:
        canvas.drawPath(Path()..moveTo(u(0.25), v(0.4))..lineTo(u(0.5), v(0.62))..lineTo(u(0.75), v(0.4)), line);
      case GlassIcons.plus:
        canvas.drawLine(p(0.5, 0.22), p(0.5, 0.78), line);
        canvas.drawLine(p(0.22, 0.5), p(0.78, 0.5), line);
      case GlassIcons.minus:
        canvas.drawLine(p(0.25, 0.5), p(0.75, 0.5), line);
      case GlassIcons.search:
        canvas.drawCircle(p(0.44, 0.44), s * 0.24, line);
        canvas.drawLine(p(0.62, 0.62), p(0.82, 0.82), line..strokeWidth = stroke * 1.2);
      case GlassIcons.mic:
      case GlassIcons.micOff:
        final body = RRect.fromRectAndRadius(
          Rect.fromCenter(center: p(0.5, 0.38), width: s * 0.26, height: s * 0.48),
          Radius.circular(s * 0.13),
        );
        canvas.drawRRect(body, fill);
        canvas.drawArc(Rect.fromCenter(center: p(0.5, 0.44), width: s * 0.5, height: s * 0.5), 0, math.pi, false, line);
        canvas.drawLine(p(0.5, 0.69), p(0.5, 0.82), line);
        canvas.drawLine(p(0.36, 0.82), p(0.64, 0.82), line);
        if (icon == GlassIcons.micOff) {
          canvas.drawLine(p(0.22, 0.2), p(0.78, 0.8), line..strokeWidth = stroke * 1.2);
        }
      case GlassIcons.keyboard:
        final r = RRect.fromRectAndRadius(Rect.fromLTRB(u(0.1), v(0.28), u(0.9), v(0.72)), Radius.circular(s * 0.07));
        canvas.drawRRect(r, line);
        for (var row = 0; row < 2; row++) {
          for (var i = 0; i < 4; i++) {
            canvas.drawCircle(p(0.26 + i * 0.16, 0.41 + row * 0.12), stroke * 0.55, fill);
          }
        }
        canvas.drawLine(p(0.32, 0.62), p(0.68, 0.62), line..strokeWidth = stroke * 0.9);
      case GlassIcons.globe:
        canvas.drawCircle(c, s * 0.36, line);
        canvas.drawOval(Rect.fromCenter(center: c, width: s * 0.32, height: s * 0.72), line);
        canvas.drawLine(p(0.14, 0.5), p(0.86, 0.5), line);
        canvas.drawLine(p(0.2, 0.33), p(0.8, 0.33), line..strokeWidth = stroke * 0.7);
        canvas.drawLine(p(0.2, 0.67), p(0.8, 0.67), line..strokeWidth = stroke * 0.7);
      case GlassIcons.shift:
      case GlassIcons.shiftLock:
        final path = Path()
          ..moveTo(u(0.5), v(0.16))
          ..lineTo(u(0.86), v(0.52))
          ..lineTo(u(0.65), v(0.52))
          ..lineTo(u(0.65), v(0.76))
          ..lineTo(u(0.35), v(0.76))
          ..lineTo(u(0.35), v(0.52))
          ..lineTo(u(0.14), v(0.52))
          ..close();
        canvas.drawPath(path, icon == GlassIcons.shiftLock ? fill : line);
        if (icon == GlassIcons.shiftLock) {
          canvas.drawLine(p(0.35, 0.88), p(0.65, 0.88), line);
        }
      case GlassIcons.backspace:
        final path = Path()
          ..moveTo(u(0.34), v(0.24))
          ..lineTo(u(0.9), v(0.24))
          ..lineTo(u(0.9), v(0.76))
          ..lineTo(u(0.34), v(0.76))
          ..lineTo(u(0.08), v(0.5))
          ..close();
        canvas.drawPath(path, line);
        canvas.drawLine(p(0.5, 0.4), p(0.7, 0.6), line);
        canvas.drawLine(p(0.7, 0.4), p(0.5, 0.6), line);
      case GlassIcons.enter:
        final path = Path()
          ..moveTo(u(0.82), v(0.26))
          ..lineTo(u(0.82), v(0.56))
          ..lineTo(u(0.22), v(0.56));
        canvas.drawPath(path, line);
        canvas.drawPath(Path()..moveTo(u(0.38), v(0.4))..lineTo(u(0.2), v(0.56))..lineTo(u(0.38), v(0.72)), line);
      case GlassIcons.battery:
        final body = RRect.fromRectAndRadius(Rect.fromLTRB(u(0.06), v(0.3), u(0.82), v(0.7)), Radius.circular(s * 0.1));
        canvas.drawRRect(body, line..strokeWidth = stroke * 0.8);
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTRB(u(0.86), v(0.42), u(0.94), v(0.58)), Radius.circular(s * 0.03)),
          fill,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTRB(u(0.12), v(0.37), u(0.62), v(0.63)), Radius.circular(s * 0.05)),
          fill,
        );
      case GlassIcons.wifi:
        for (var i = 0; i < 3; i++) {
          final r = s * (0.18 + i * 0.17);
          canvas.drawArc(Rect.fromCircle(center: p(0.5, 0.74), radius: r), -math.pi * 0.78, math.pi * 0.56, false, line);
        }
        canvas.drawCircle(p(0.5, 0.74), stroke * 0.8, fill);
      case GlassIcons.sparkle:
      case GlassIcons.star:
        canvas.drawPath(orionStarPath(Rect.fromCircle(center: c, radius: s * 0.38)), fill);
      case GlassIcons.home:
        final path = Path()
          ..moveTo(u(0.14), v(0.5))
          ..lineTo(u(0.5), v(0.18))
          ..lineTo(u(0.86), v(0.5))
          ..moveTo(u(0.26), v(0.42))
          ..lineTo(u(0.26), v(0.8))
          ..lineTo(u(0.74), v(0.8))
          ..lineTo(u(0.74), v(0.42));
        canvas.drawPath(path, line);
      case GlassIcons.grid:
        for (var r = 0; r < 2; r++) {
          for (var col = 0; col < 2; col++) {
            canvas.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTWH(u(0.16 + col * 0.38), v(0.16 + r * 0.38), s * 0.3, s * 0.3),
                Radius.circular(s * 0.08),
              ),
              fill,
            );
          }
        }
      case GlassIcons.apps:
        // The Apps tab: nine small circles.
        for (var r = 0; r < 3; r++) {
          for (var col = 0; col < 3; col++) {
            canvas.drawCircle(p(0.22 + col * 0.28, 0.22 + r * 0.28), s * 0.085, fill);
          }
        }
      case GlassIcons.people:
        // Two figures, the front one lower and to the right.
        canvas.drawCircle(p(0.36, 0.33), s * 0.13, fill);
        canvas.drawPath(
          Path()..addArc(Rect.fromCircle(center: p(0.36, 0.78), radius: s * 0.27), math.pi, math.pi),
          fill,
        );
        canvas.drawCircle(p(0.68, 0.3), s * 0.11, fill);
        canvas.drawPath(
          Path()..addArc(Rect.fromCircle(center: p(0.7, 0.72), radius: s * 0.22), math.pi, math.pi),
          fill,
        );
      case GlassIcons.environments:
        // Two mountains and a sun.
        canvas.drawCircle(p(0.72, 0.3), s * 0.09, fill);
        canvas.drawPath(
          Path()
            ..moveTo(u(0.08), v(0.82))
            ..lineTo(u(0.38), v(0.36))
            ..lineTo(u(0.56), v(0.62))
            ..lineTo(u(0.66), v(0.5))
            ..lineTo(u(0.92), v(0.82))
            ..close(),
          fill,
        );
      case GlassIcons.emoji:
        canvas.drawCircle(c, s * 0.38, line);
        canvas.drawCircle(p(0.37, 0.4), stroke * 0.8, fill);
        canvas.drawCircle(p(0.63, 0.4), stroke * 0.8, fill);
        canvas.drawArc(Rect.fromCircle(center: c, radius: s * 0.22), 0.25, math.pi - 0.5, false, line);
      case GlassIcons.share:
        canvas.drawPath(
          Path()
            ..moveTo(u(0.36), v(0.42))
            ..lineTo(u(0.22), v(0.42))
            ..lineTo(u(0.22), v(0.84))
            ..lineTo(u(0.78), v(0.84))
            ..lineTo(u(0.78), v(0.42))
            ..lineTo(u(0.64), v(0.42)),
          line,
        );
        canvas.drawLine(p(0.5, 0.12), p(0.5, 0.6), line);
        canvas.drawPath(Path()..moveTo(u(0.36), v(0.26))..lineTo(u(0.5), v(0.12))..lineTo(u(0.64), v(0.26)), line);
      case GlassIcons.compose:
        canvas.drawPath(
          Path()
            ..moveTo(u(0.5), v(0.22))
            ..lineTo(u(0.2), v(0.22))
            ..lineTo(u(0.2), v(0.8))
            ..lineTo(u(0.78), v(0.8))
            ..lineTo(u(0.78), v(0.5)),
          line,
        );
        canvas.drawLine(p(0.42, 0.58), p(0.84, 0.16), line..strokeWidth = stroke * 1.3);
      case GlassIcons.star5:
        final star = Path();
        for (var i = 0; i < 10; i++) {
          final a = -math.pi / 2 + i * math.pi / 5;
          final rr = i.isEven ? 0.46 : 0.2;
          final pt = p(0.5 + rr * math.cos(a), 0.53 + rr * math.sin(a));
          if (i == 0) {
            star.moveTo(pt.dx, pt.dy);
          } else {
            star.lineTo(pt.dx, pt.dy);
          }
        }
        canvas.drawPath(star..close(), fill);
      case GlassIcons.dashedSquare:
        // The HIG's placeholder: a rounded square of eight dashes (an L at
        // each corner, one dash mid-side), 0.88 of the box, 0.12 stroke
        // (hig_button_idle.png, 25.5 pt in a 64 pt button).
        final side = s * 0.88;
        final r = RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: side, height: side), Radius.circular(side * 0.2));
        final dashed = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = side * 0.12
          ..strokeCap = StrokeCap.butt;
        // Start mid-top, clockwise; each quarter runs mid-side to mid-side.
        final outline = Path()
          ..moveTo(c.dx, r.top)
          ..lineTo(r.right - r.tlRadiusX, r.top)
          ..arcToPoint(Offset(r.right, r.top + r.tlRadiusX), radius: Radius.circular(r.tlRadiusX))
          ..lineTo(r.right, r.bottom - r.tlRadiusX)
          ..arcToPoint(Offset(r.right - r.tlRadiusX, r.bottom), radius: Radius.circular(r.tlRadiusX))
          ..lineTo(r.left + r.tlRadiusX, r.bottom)
          ..arcToPoint(Offset(r.left, r.bottom - r.tlRadiusX), radius: Radius.circular(r.tlRadiusX))
          ..lineTo(r.left, r.top + r.tlRadiusX)
          ..arcToPoint(Offset(r.left + r.tlRadiusX, r.top), radius: Radius.circular(r.tlRadiusX))
          ..close();
        final metric = outline.computeMetrics().first;
        final q = metric.length / 4;
        final a = side * 0.12, b = side * 0.22;
        for (var k = 0; k < 4; k++) {
          final o = k * q;
          canvas.drawPath(metric.extractPath(o, o + a), dashed);
          canvas.drawPath(metric.extractPath(o + q / 2 - b, o + q / 2 + b), dashed);
          canvas.drawPath(metric.extractPath(o + q - a, o + q), dashed);
        }
      case GlassIcons.check:
        canvas.drawPath(Path()..moveTo(u(0.22), v(0.52))..lineTo(u(0.42), v(0.72))..lineTo(u(0.78), v(0.3)), line);
      case GlassIcons.more:
        for (var i = 0; i < 3; i++) {
          canvas.drawCircle(p(0.24 + i * 0.26, 0.5), stroke * 0.9, fill);
        }
      case GlassIcons.resize:
        canvas.drawArc(Rect.fromLTRB(u(0.3), v(0.3), u(1.3), v(1.3)), math.pi, math.pi / 2, false, line..strokeWidth = stroke * 1.4);
      case GlassIcons.eye:
      case GlassIcons.eyeOff:
        final eye = Path()
          ..moveTo(u(0.1), v(0.5))
          ..quadraticBezierTo(u(0.5), v(0.1), u(0.9), v(0.5))
          ..quadraticBezierTo(u(0.5), v(0.9), u(0.1), v(0.5));
        canvas.drawPath(eye, line);
        canvas.drawCircle(c, s * 0.13, fill);
        if (icon == GlassIcons.eyeOff) {
          canvas.drawLine(p(0.2, 0.2), p(0.8, 0.8), line..strokeWidth = stroke * 1.2);
        }
      case GlassIcons.send:
        final path = Path()
          ..moveTo(u(0.5), v(0.78))
          ..lineTo(u(0.5), v(0.24))
          ..moveTo(u(0.28), v(0.46))
          ..lineTo(u(0.5), v(0.24))
          ..lineTo(u(0.72), v(0.46));
        canvas.drawPath(path, line);
    }
  }

  @override
  bool shouldRepaint(GlassIconPainter old) => old.icon != icon || old.color != color || old.stroke != stroke;
}

/// The Orion four-point star in [rect], the geometry of the brand kit's
/// logo.svg (primary star only, as the arcs and satellites are retired).
Path orionStarPath(Rect rect) {
  // Brand geometry on a 72 unit span: tips at 0 and 72, waist at +-7.2 from
  // the centre on each axis.
  final cx = rect.center.dx;
  final cy = rect.center.dy;
  final half = rect.shortestSide / 2;
  final waist = half * (7.2 / 36);
  return Path()
    ..moveTo(cx, cy - half)
    ..lineTo(cx + waist, cy - waist)
    ..lineTo(cx + half, cy)
    ..lineTo(cx + waist, cy + waist)
    ..lineTo(cx, cy + half)
    ..lineTo(cx - waist, cy + waist)
    ..lineTo(cx - half, cy)
    ..lineTo(cx - waist, cy - waist)
    ..close();
}

/// The Orion mark: white four-point star with the accent glow around it.
class OrionMark extends StatelessWidget {
  const OrionMark({super.key, this.size = 28, this.glow = true, this.color});

  final double size;
  final bool glow;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: OrionMarkPainter(glow: glow, color: color ?? const Color(0xFFFFFFFF))),
      );
}

class OrionMarkPainter extends CustomPainter {
  OrionMarkPainter({this.glow = true, this.color = const Color(0xFFFFFFFF), this.pulse = 0});

  final bool glow;
  final Color color;

  /// 0..1 breathing amount for the listening state.
  final double pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final star = rect.deflate(size.shortestSide * 0.14);
    if (glow) {
      final g = Paint()
        ..shader = RadialGradient(colors: <Color>[
          OrionBrand.glowCyan.withValues(alpha: 0.28 + 0.3 * pulse),
          OrionBrand.glowCyan.withValues(alpha: 0),
        ]).createShader(rect.inflate(rect.shortestSide * 0.2));
      canvas.drawCircle(rect.center, rect.shortestSide * 0.7, g);
    }
    canvas.drawPath(orionStarPath(star), Paint()..color = color);
  }

  @override
  bool shouldRepaint(OrionMarkPainter old) => old.glow != glow || old.color != color || old.pulse != pulse;
}

class _SvgPathParser {
  _SvgPathParser(this.d);
  final String d;
  int _i = 0;
  final Path _p = Path();

  bool get _end => _i >= d.length;

  void _skip() {
    while (!_end && ' ,\n\t\r'.contains(d[_i])) {
      _i++;
    }
  }

  bool _atNumber() {
    _skip();
    if (_end) return false;
    final c = d.codeUnitAt(_i);
    return (c >= 48 && c <= 57) || c == 45 || c == 43 || c == 46;
  }

  double _num() {
    _skip();
    final start = _i;
    if (d[_i] == '-' || d[_i] == '+') _i++;
    var dot = false;
    while (!_end) {
      final ch = d[_i];
      if (ch == '.') {
        if (dot) break;
        dot = true;
      } else if (ch.codeUnitAt(0) < 48 || ch.codeUnitAt(0) > 57) {
        break;
      }
      _i++;
    }
    if (!_end && (d[_i] == 'e' || d[_i] == 'E')) {
      _i++;
      if (!_end && (d[_i] == '-' || d[_i] == '+')) _i++;
      while (!_end && d.codeUnitAt(_i) >= 48 && d.codeUnitAt(_i) <= 57) {
        _i++;
      }
    }
    return double.parse(d.substring(start, _i));
  }

  bool _flag() {
    _skip();
    final f = d[_i] == '1';
    _i++;
    return f;
  }

  Path parse() {
    var cx = 0.0, cy = 0.0; // current point
    var sx = 0.0, sy = 0.0; // subpath start
    var lcx = 0.0, lcy = 0.0; // last control point (for S and T)
    var last = '';
    while (true) {
      _skip();
      if (_end) break;
      String cmd;
      if (_atNumber()) {
        if (last.isEmpty) break;
        cmd = last == 'M' ? 'L' : (last == 'm' ? 'l' : last);
      } else {
        cmd = d[_i++];
      }
      final rel = cmd.toLowerCase() == cmd;
      final ox = rel ? cx : 0.0, oy = rel ? cy : 0.0;
      switch (cmd.toUpperCase()) {
        case 'M':
          cx = ox + _num();
          cy = oy + _num();
          sx = cx;
          sy = cy;
          _p.moveTo(cx, cy);
          lcx = cx;
          lcy = cy;
        case 'L':
          cx = ox + _num();
          cy = oy + _num();
          _p.lineTo(cx, cy);
          lcx = cx;
          lcy = cy;
        case 'H':
          cx = ox + _num();
          _p.lineTo(cx, cy);
          lcx = cx;
          lcy = cy;
        case 'V':
          cy = oy + _num();
          _p.lineTo(cx, cy);
          lcx = cx;
          lcy = cy;
        case 'C':
          final x1 = ox + _num(), y1 = oy + _num(), x2 = ox + _num(), y2 = oy + _num();
          cx = ox + _num();
          cy = oy + _num();
          _p.cubicTo(x1, y1, x2, y2, cx, cy);
          lcx = x2;
          lcy = y2;
        case 'S':
          final up = last.toUpperCase();
          final x1 = (up == 'C' || up == 'S') ? 2 * cx - lcx : cx;
          final y1 = (up == 'C' || up == 'S') ? 2 * cy - lcy : cy;
          final x2 = ox + _num(), y2 = oy + _num();
          cx = ox + _num();
          cy = oy + _num();
          _p.cubicTo(x1, y1, x2, y2, cx, cy);
          lcx = x2;
          lcy = y2;
        case 'Q':
          final x1 = ox + _num(), y1 = oy + _num();
          cx = ox + _num();
          cy = oy + _num();
          _p.quadraticBezierTo(x1, y1, cx, cy);
          lcx = x1;
          lcy = y1;
        case 'T':
          final up = last.toUpperCase();
          final x1 = (up == 'Q' || up == 'T') ? 2 * cx - lcx : cx;
          final y1 = (up == 'Q' || up == 'T') ? 2 * cy - lcy : cy;
          cx = ox + _num();
          cy = oy + _num();
          _p.quadraticBezierTo(x1, y1, cx, cy);
          lcx = x1;
          lcy = y1;
        case 'A':
          final rx = _num(), ry = _num(), rot = _num();
          final large = _flag(), sweep = _flag();
          cx = ox + _num();
          cy = oy + _num();
          _p.arcToPoint(Offset(cx, cy), radius: Radius.elliptical(rx, ry), rotation: rot, largeArc: large, clockwise: sweep);
          lcx = cx;
          lcy = cy;
        case 'Z':
          _p.close();
          cx = sx;
          cy = sy;
          lcx = cx;
          lcy = cy;
        default:
          return _p;
      }
      last = cmd;
    }
    return _p;
  }
}
