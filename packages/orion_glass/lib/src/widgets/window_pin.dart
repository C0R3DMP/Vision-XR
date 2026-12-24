import 'package:flutter/widgets.dart';

import '../input/hover_target.dart';
import '../material/glass_surface.dart';
import '../theme/glass_theme.dart';

/// How a window holds its place: in the room, following the wearer, or
/// fixed to the view. The host owns the mode; the window bar's pin shows it
/// and asks for the next one.
enum GlassAnchorMode {
  world('Stays here'),
  follow('Follows you'),
  screen('Fixed to view');

  const GlassAnchorMode(this.label);

  /// The short line shown under the bar after a change.
  final String label;

  /// The mode one tap on the pin moves to: World, Follow, Screen, World.
  GlassAnchorMode get next => GlassAnchorMode.values[(index + 1) % GlassAnchorMode.values.length];
}

/// The pin glyph for a mode, drawn on a 24-unit box: a map pin outline
/// (stays in the room), the same pin filled (follows you), a smaller pin
/// inside a rounded frame (fixed to the view).
class AnchorModePainter extends CustomPainter {
  const AnchorModePainter(this.mode, this.color);

  final GlassAnchorMode mode;
  final Color color;

  static Path _pin(double cx, double top, double r) {
    // A circle of radius r whose lower sides run down to a point 1.55 r
    // below its centre: the map pin.
    final cy = top + r;
    final tip = Offset(cx, cy + 1.55 * r);
    return Path()
      ..moveTo(tip.dx, tip.dy)
      ..cubicTo(cx - 0.35 * r, cy + 1.05 * r, cx - r, cy + 0.6 * r, cx - r, cy)
      ..arcToPoint(Offset(cx + r, cy), radius: Radius.circular(r))
      ..cubicTo(cx + r, cy + 0.6 * r, cx + 0.35 * r, cy + 1.05 * r, tip.dx, tip.dy)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.shortestSide / 24;
    canvas.save();
    canvas.translate((size.width - 24 * u) / 2, (size.height - 24 * u) / 2);
    canvas.scale(u);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.9
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color;
    switch (mode) {
      case GlassAnchorMode.world:
        canvas.drawPath(_pin(12, 3, 6.2), stroke);
        canvas.drawCircle(const Offset(12, 9.2), 2.1, fill);
      case GlassAnchorMode.follow:
        final hole = Path()..addOval(Rect.fromCircle(center: const Offset(12, 9.2), radius: 2.3));
        canvas.drawPath(Path.combine(PathOperation.difference, _pin(12, 3, 6.2), hole), fill);
      case GlassAnchorMode.screen:
        canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(3, 3, 18, 18), const Radius.circular(4.5)), stroke);
        final hole = Path()..addOval(Rect.fromCircle(center: const Offset(12, 9.9), radius: 1.5));
        canvas.drawPath(Path.combine(PathOperation.difference, _pin(12, 6, 3.9), hole), fill);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(AnchorModePainter old) => old.mode != mode || old.color != color;
}

/// The pin on the window bar: the close dot's twin (15 pt, the bar's white),
/// growing on hover into a 44 pt circle that shows the mode's glyph. A
/// window that is not in the room (Follow, Screen) shows a small glyph in
/// the dot at rest, so the state reads without a hover. A tap asks for the
/// next mode ([onTap]); the host changes it and the bar shows the new
/// mode's line ([GlassAnchorMode.label]) under the bar for 1.5 s.
class WindowPinButton extends StatelessWidget {
  const WindowPinButton({super.key, required this.mode, this.onTap, this.hoverKey, this.dot = 15});

  final GlassAnchorMode mode;
  final VoidCallback? onTap;
  final Object? hoverKey;
  final double dot;

  @override
  Widget build(BuildContext context) {
    final p = GlassTheme.of(context).palette;
    return HoverTarget(
      hoverKey: hoverKey,
      onTap: onTap,
      builder: (context, state, _) => HoverAnimator(
        state: state,
        hoverScale: 1,
        pressScale: 0.92,
        builder: (context, raise, press, scale) {
          final d = dot + (44 - dot) * raise;
          final rest = mode == GlassAnchorMode.world ? 0.0 : 1.0;
          // At rest the glyph is only drawn for Follow and Screen; on hover
          // it fades in for every mode.
          final glyph = (rest * (1 - raise) + ((raise - 0.3) / 0.7).clamp(0.0, 1.0) * raise).clamp(0.0, 1.0);
          final glyphSize = d * (0.66 + 0.06 * raise);
          return Center(
            child: Transform.scale(
              scale: scale,
              child: Container(
                width: d,
                height: d,
                decoration: BoxDecoration(shape: BoxShape.circle, color: Color.lerp(p.bar, p.barHover, raise)),
                child: glyph <= 0.01
                    ? null
                    : Center(
                        child: Opacity(
                          opacity: glyph,
                          child: CustomPaint(size: Size.square(glyphSize), painter: AnchorModePainter(mode, p.onSelected)),
                        ),
                      ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The line under the bar after a mode change: a small glass capsule that
/// fades in, holds and fades out over [duration]. Keyed by the change, so a
/// new change restarts it.
class AnchorModeToast extends StatefulWidget {
  const AnchorModeToast({super.key, required this.mode, this.duration = const Duration(milliseconds: 1500)});

  final GlassAnchorMode mode;
  final Duration duration;

  @override
  State<AnchorModeToast> createState() => _AnchorModeToastState();
}

class _AnchorModeToastState extends State<AnchorModeToast> with SingleTickerProviderStateMixin {
  late final AnimationController _t = AnimationController(vsync: this, duration: widget.duration)..forward();

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  /// In for the first 12 percent, held, out over the last 30 percent.
  static double opacityAt(double t) => t < 0.12 ? t / 0.12 : (t > 0.7 ? ((1 - t) / 0.3).clamp(0.0, 1.0) : 1.0);

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _t,
        builder: (context, child) {
          final o = opacityAt(_t.value);
          if (o <= 0) return const SizedBox.shrink();
          return Opacity(opacity: o, child: Transform.translate(offset: Offset(0, 4 * (1 - o)), child: child));
        },
        child: GlassSurface(
          shape: const GlassShape.capsule(),
          elevation: 0.2,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CustomPaint(size: const Size.square(16), painter: AnchorModePainter(widget.mode, theme.palette.text)),
              const SizedBox(width: 6),
              Flexible(child: Text(widget.mode.label, style: theme.typography.footnote, maxLines: 1, softWrap: false, overflow: TextOverflow.fade)),
            ],
          ),
        ),
      ),
    );
  }
}
