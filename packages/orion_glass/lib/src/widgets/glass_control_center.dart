import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../input/hover_target.dart';
import '../material/glass_surface.dart';
import '../theme/glass_theme.dart';

/// A toggle in the Control Center's top row.
class GlassToggle {
  const GlassToggle({required this.icon, this.on = false, this.onChanged});
  final GlassIcons icon;
  final bool on;
  final ValueChanged<bool>? onChanged;
}

/// A row in the Control Center's list card.
class GlassControlRow {
  const GlassControlRow({required this.icon, required this.label, this.onTap});
  final GlassIcons icon;
  final String label;
  final VoidCallback? onTap;
}

/// The Control Center panel: a 284 x 439
/// pt glass panel with 24 pt corners, a row of 44 pt circular toggles (system
/// blue when on) at a 60 pt pitch, a thick-material card of 60 pt rows with
/// 20 pt corners (the selected row in system blue with white text), and a
/// white capsule at the bottom.
class GlassControlCenter extends StatelessWidget {
  const GlassControlCenter({
    super.key,
    this.toggles = const <GlassToggle>[],
    this.rows = const <GlassControlRow>[],
    this.selectedRow,
    this.footer,
    this.width = 284,
    this.minHeight = 439,
    this.hoverKeyPrefix,
  });

  final List<GlassToggle> toggles;
  final List<GlassControlRow> rows;
  final int? selectedRow;

  /// Content of the white capsule at the bottom (a glyph, drawn dark).
  final Widget? footer;
  final double width;
  final double minHeight;
  final Object? hoverKeyPrefix;

  static const double radius = 24;
  static const double padding = 12;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: width,
        maxWidth: width,
        minHeight: minHeight,
      ),
      child: GlassSurface(
        shape: const GlassShape(radius),
        elevation: 1,
        padding: const EdgeInsets.all(padding),
        child: Stack(
          children: <Widget>[
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (toggles.isNotEmpty)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      for (var i = 0; i < toggles.length; i++)
                        _Toggle(
                          toggle: toggles[i],
                          hoverKey: hoverKeyPrefix == null
                              ? null
                              : '$hoverKeyPrefix/t$i',
                        ),
                    ],
                  ),
                if (rows.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 12),
                  GlassSurface(
                    shape: GlassShape(theme.radii.card),
                    material: GlassMaterial.thick,
                    backdrop: GlassBackdropMode.tintOnly,
                    repaintBoundary: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        for (var i = 0; i < rows.length; i++)
                          _Row(
                            row: rows[i],
                            selected: i == selectedRow,
                            hoverKey: hoverKeyPrefix == null
                                ? null
                                : '$hoverKeyPrefix/r$i',
                          ),
                      ],
                    ),
                  ),
                ],
                // Room for the capsule pinned at the bottom.
                if (footer != null)
                  SizedBox(
                    height:
                        minHeight -
                                2 * padding -
                                (toggles.isEmpty ? 0 : 44) -
                                (rows.isEmpty ? 0 : 12 + 60.0 * rows.length) <
                            68
                        ? 68
                        : 0,
                  ),
              ],
            ),
            if (footer != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  height: 44,
                  decoration: BoxDecoration(
                    color: p.selected.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: footer,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  const _Toggle({required this.toggle, required this.hoverKey});
  final GlassToggle toggle;
  final Object? hoverKey;

  @override
  Widget build(BuildContext context) {
    final p = GlassTheme.of(context).palette;
    return HoverTarget(
      hoverKey: hoverKey,
      onTap: toggle.onChanged == null
          ? null
          : () => toggle.onChanged!(!toggle.on),
      enabled: toggle.onChanged != null,
      builder: (context, state, _) => HoverAnimator(
        state: state,
        hoverScale: 1,
        pressScale: 0.92,
        builder: (context, raise, press, scale) => Transform.scale(
          scale: scale,
          child: GlassSurface(
            shape: const GlassShape.capsule(),
            // Borderless carries the blue tint; thin is the "off" look.
            material: toggle.on ? GlassMaterial.borderless : GlassMaterial.thin,
            raise: raise,
            press: press,
            repaintBoundary: false,
            backdrop: GlassBackdropMode.tintOnly,
            specular: !toggle.on,
            tint: toggle.on
                ? Color.lerp(p.blue, const Color(0xFFFFFFFF), 0.12 * raise)
                : null,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: GlassIcon(toggle.icon, size: 20, color: p.text),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.row,
    required this.selected,
    required this.hoverKey,
  });
  final GlassControlRow row;
  final bool selected;
  final Object? hoverKey;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    return HoverTarget(
      hoverKey: hoverKey,
      onTap: row.onTap,
      enabled: row.onTap != null,
      builder: (context, state, _) => HoverAnimator(
        state: state,
        hoverScale: 1,
        pressScale: 0.98,
        builder: (context, raise, press, scale) => Transform.scale(
          scale: scale,
          child: GlassSurface(
            shape: GlassShape(theme.radii.card),
            material: GlassMaterial.borderless,
            raise: raise,
            press: press,
            specular: false,
            repaintBoundary: false,
            backdrop: GlassBackdropMode.tintOnly,
            tint: selected ? p.blue : null,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SizedBox(
              height: 60,
              child: Row(
                children: <Widget>[
                  GlassIcon(row.icon, size: 22, color: p.text),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      row.label,
                      style: theme.typography.body,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
