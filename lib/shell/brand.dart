import 'package:flutter/material.dart';

/// Orion brand tokens for the shell's own widgets (the glass widgets of
/// orion_glass carry their own). Dark only; one pale cyan accent used as
/// light, never as fill.
class Orion {
  static const bg = Color(0xff09090b);
  static const bgCard = Color(0xff111115);
  static const bgElevated = Color(0xff16161c);
  static const bgHighlight = Color(0xff1a2535);
  static const textWhite = Color(0xfff4f4f5);
  static const textMuted = Color(0xff71717a);
  static const textFaint = Color(0xff3f3f46);
  static const cyan = Color(0xffa8ccd8);
  static const cyanSoft = Color(0xff7cb8ce);
  static Color borderSubtle = Colors.white.withValues(alpha: 0.06);
  static Color borderSoft = Colors.white.withValues(alpha: 0.10);
  static Color borderCyan = const Color(0xffa0d2e6).withValues(alpha: 0.20);
  static Color glow(double a) => const Color(0xffa8ccd8).withValues(alpha: a);

  static const display = 'Playfair Display';
  static const body = 'Inter';
  static const mono = 'DM Mono';

  static ThemeData theme() => ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: bg,
        colorScheme: const ColorScheme.dark(primary: cyan, secondary: cyanSoft, surface: bgCard, onSurface: textWhite),
        fontFamily: body,
        useMaterial3: true,
        textTheme: const TextTheme(
          displayLarge: TextStyle(fontFamily: display, color: textWhite),
          headlineMedium: TextStyle(fontFamily: display, color: textWhite),
          bodyMedium: TextStyle(fontFamily: body, color: textWhite),
          labelSmall: TextStyle(fontFamily: mono, color: cyanSoft, letterSpacing: 1.5),
        ),
      );
}

/// The four-point star mark.
class OrionStar extends StatelessWidget {
  const OrionStar({super.key, this.size = 24, this.color = Orion.textWhite, this.glow = true});
  final double size;
  final Color color;
  final bool glow;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _StarPainter(color, glow));
}

class _StarPainter extends CustomPainter {
  _StarPainter(this.color, this.glow);
  final Color color;
  final bool glow;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 240;
    final path = Path()
      ..moveTo(120 * s, 84 * s)
      ..lineTo(127.2 * s, 112.8 * s)
      ..lineTo(156 * s, 120 * s)
      ..lineTo(127.2 * s, 127.2 * s)
      ..lineTo(120 * s, 156 * s)
      ..lineTo(112.8 * s, 127.2 * s)
      ..lineTo(84 * s, 120 * s)
      ..lineTo(112.8 * s, 112.8 * s)
      ..close();
    if (glow) {
      canvas.drawCircle(Offset(120 * s, 120 * s), 48 * s, Paint()..color = Orion.glow(0.12)..maskFilter = MaskFilter.blur(BlurStyle.normal, 18 * s));
    }
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _StarPainter old) => old.color != color || old.glow != glow;
}
