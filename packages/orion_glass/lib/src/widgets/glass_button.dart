import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../input/hover_target.dart';
import '../material/glass_surface.dart';
import '../theme/glass_theme.dart';

/// Button looks.
enum GlassButtonStyle {
  /// Bordered: the thin material capsule (white 20%, hover 28%).
  glass,

  /// Prominent: the white fill with dark text, visionOS's selected look.
  prominent,

  /// Borderless: no fill until hovered; for ornaments and toolbars.
  plain,
}

/// A capsule button with a label and an optional leading icon: 44 pt tall,
/// 20 pt horizontal padding, Headline label.
class GlassButton extends StatelessWidget {
  const GlassButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.style = GlassButtonStyle.glass,
    this.minWidth = 0,
    this.height,
    this.padding,
    this.hoverKey,
  });

  final String label;
  final VoidCallback? onPressed;
  final GlassIcons? icon;
  final GlassButtonStyle style;
  final double minWidth;
  final double? height;
  final EdgeInsets? padding;

  /// Shares hover and press between the two eye copies.
  final Object? hoverKey;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    final h = height ?? 44.0;
    final enabled = onPressed != null;
    final selected = style == GlassButtonStyle.prominent;
    return HoverTarget(
      hoverKey: hoverKey,
      enabled: enabled,
      onTap: onPressed,
      builder: (context, state, _) => HoverAnimator(
        state: state,
        hoverScale: 1,
        pressScale: 0.92,
        builder: (context, raise, press, scale) {
          final textColor = selected ? p.onSelected : (enabled ? p.text : p.textTertiary);
          final content = Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                GlassIcon(icon!, size: 18, color: textColor),
                const SizedBox(width: 8),
              ],
              Text(label, style: theme.typography.headline.copyWith(color: textColor)),
            ],
          );
          return Transform.scale(
            scale: scale,
            child: Semantics(
              button: true,
              enabled: enabled,
              label: label,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: minWidth, minHeight: h),
                child: GlassSurface(
                  shape: const GlassShape.capsule(),
                  material: style == GlassButtonStyle.plain ? GlassMaterial.borderless : GlassMaterial.thin,
                  selected: selected,
                  raise: raise,
                  press: press,
                  specular: style != GlassButtonStyle.plain || raise > 0,
                  repaintBoundary: false,
                  backdrop: GlassBackdropMode.tintOnly,
                  disabled: !enabled,
                  padding: padding ?? const EdgeInsets.symmetric(horizontal: 20),
                  child: SizedBox(height: h, child: Center(child: content)),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// A circular button with one glyph: 44 pt with a 20 pt glyph by default.
class GlassIconButton extends StatelessWidget {
  const GlassIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.size = 44,
    this.iconSize,
    this.tooltip,
    this.active = false,
    this.color,
    this.repeatOnHold,
    this.onLongPress,
    this.hoverKey,
    this.hoverRegistry,
    this.style = GlassButtonStyle.glass,
  });

  final GlassIcons icon;
  final VoidCallback? onPressed;
  final double size;
  final double? iconSize;
  final String? tooltip;

  /// The toggled state: white fill, dark glyph.
  final bool active;
  final Color? color;
  final Duration? repeatOnHold;
  final VoidCallback? onLongPress;
  final Object? hoverKey;

  /// Where [hoverKey]'s state is mirrored ([HoverRegistry.shared] when null).
  final HoverRegistry? hoverRegistry;

  /// Bordered (thin material) or borderless (ornaments, toolbars).
  final GlassButtonStyle style;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    final enabled = onPressed != null;
    return HoverTarget(
      hoverKey: hoverKey,
      registry: hoverRegistry,
      enabled: enabled,
      onTap: onPressed,
      onLongPress: onLongPress,
      repeatOnHold: repeatOnHold,
      builder: (context, state, _) => HoverAnimator(
        state: state,
        hoverScale: 1,
        pressScale: 0.92,
        builder: (context, raise, press, scale) => Transform.scale(
          scale: scale,
          child: Semantics(
            button: true,
            enabled: enabled,
            label: tooltip,
            child: GlassSurface(
              shape: const GlassShape.capsule(),
              material: style == GlassButtonStyle.plain ? GlassMaterial.borderless : GlassMaterial.thin,
              selected: active,
              raise: raise,
              press: press,
              specular: style != GlassButtonStyle.plain || raise > 0,
              repaintBoundary: false,
              backdrop: GlassBackdropMode.tintOnly,
              // Unavailable: the fill drops to white 10% (spec section 6).
              disabled: !enabled,
              child: SizedBox(
                width: size,
                height: size,
                child: Center(
                  child: GlassIcon(
                    icon,
                    // A symbol's box is half the button: 22 pt in a 44 pt button.
                    size: iconSize ?? size * 0.5,
                    color: color ?? (active ? p.onSelected : (enabled ? p.text : p.textTertiary)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
