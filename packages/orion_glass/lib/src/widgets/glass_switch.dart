import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../input/hover_target.dart';
import '../theme/glass_theme.dart';

/// The visionOS switch: a 51 x 31 pt capsule with a 27 pt white knob 2 pt in
/// from the ends (the system switch size, documented for iOS and used
/// unchanged on visionOS; unverified on a visionOS capture). On: system
/// green; off: the thin material, white 16% on the card. The knob slides on
/// the theme spring; hover lights the track. It keeps its own size in a row
/// and is hit-tested over a 60 x 44 pt target.
class GlassSwitch extends StatelessWidget {
  const GlassSwitch({super.key, required this.value, this.onChanged, this.hoverKey});

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Object? hoverKey;

  static const Size size = Size(51, 31);
  static const double knob = 27;

  /// System green (dark appearance).
  static const Color green = Color(0xFF30D158);

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final enabled = onChanged != null;
    return HoverTarget(
      hoverKey: hoverKey,
      enabled: enabled,
      onTap: enabled ? () => onChanged!(!value) : null,
      builder: (context, state, _) => HoverAnimator(
        state: state,
        hoverScale: 1,
        builder: (context, raise, press, _) => SizedBox(
          width: 60,
          height: 44,
          child: Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: value ? 1 : 0),
              duration: theme.motion.medium,
              curve: Curves.easeOutCubic,
              builder: (context, t, _) => Opacity(
                opacity: enabled ? 1 : 0.5,
                child: CustomPaint(size: size, painter: _SwitchPainter(t: t, raise: raise)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SwitchPainter extends CustomPainter {
  _SwitchPainter({required this.t, required this.raise});
  final double t;
  final double raise;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(size.height / 2));
    final off = Color.fromRGBO(255, 255, 255, 0.16 + 0.08 * raise);
    final on = Color.lerp(GlassSwitch.green, const Color(0xFFFFFFFF), 0.08 * raise)!;
    canvas.drawRRect(r, Paint()..color = Color.lerp(off, on, t)!);
    const k = GlassSwitch.knob;
    final x = 2 + (size.width - k - 4) * t;
    final c = Offset(x + k / 2, size.height / 2);
    canvas.drawCircle(
      c + const Offset(0, 1.5),
      k / 2,
      Paint()
        ..color = const Color(0x40000000)
        ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 2.5),
    );
    canvas.drawCircle(c, k / 2, Paint()..color = const Color(0xFFFFFFFF));
  }

  @override
  bool shouldRepaint(_SwitchPainter old) => old.t != t || old.raise != raise;
}
