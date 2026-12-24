import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../input/hover_target.dart';
import '../material/glass_surface.dart';
import '../theme/glass_theme.dart';

/// One tab of a [GlassTabBar].
class GlassTab {
  const GlassTab({required this.icon, required this.label});
  final GlassIcons icon;
  final String label;
}

/// The vertical tab bar ornament: a 68 pt
/// glass capsule with 44 pt items at a 56 pt pitch; when the gaze rests on
/// it, it widens to 200 pt and shows the labels.
class GlassTabBar extends StatefulWidget {
  const GlassTabBar({
    super.key,
    required this.tabs,
    this.selected = 0,
    this.onSelected,
    this.expanded,
    this.hoverKeyPrefix,
  });

  final List<GlassTab> tabs;
  final int selected;
  final ValueChanged<int>? onSelected;

  /// Forces the expanded or collapsed look; null expands while hovered.
  final bool? expanded;

  /// Shares hover between the two eye copies.
  final Object? hoverKeyPrefix;

  static const double collapsedWidth = 68;
  static const double expandedWidth = 200;
  static const double item = 44;
  static const double pitch = 56;
  static const double padding = 12;

  /// Height of the capsule for [n] tabs.
  static double heightFor(int n) => padding * 2 + item * n + (pitch - item) * (n - 1);

  @override
  State<GlassTabBar> createState() => _GlassTabBarState();
}

class _GlassTabBarState extends State<GlassTabBar> {
  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    return HoverTarget(
      // The bar's hover is shared through the registry, so the right eye's
      // copy expands with the left one.
      hoverKey: widget.hoverKeyPrefix == null ? null : '${widget.hoverKeyPrefix}/bar',
      cursor: SystemMouseCursors.basic,
      behavior: HitTestBehavior.deferToChild,
      builder: (context, state, _) {
        final expanded = widget.expanded ?? state.hovered;
        final width = expanded ? GlassTabBar.expandedWidth : GlassTabBar.collapsedWidth;
        return AnimatedContainer(
        duration: theme.motion.medium,
        curve: theme.motion.curve,
        width: width,
        height: GlassTabBar.heightFor(widget.tabs.length),
        child: GlassSurface(
          shape: GlassShape(expanded ? 30 : GlassTabBar.collapsedWidth / 2),
          elevation: 0.35,
          padding: const EdgeInsets.all(GlassTabBar.padding),
          child: Column(
            children: <Widget>[
              for (var i = 0; i < widget.tabs.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(height: GlassTabBar.pitch - GlassTabBar.item),
                _TabItem(
                  tab: widget.tabs[i],
                  selected: i == widget.selected,
                  expanded: expanded,
                  onTap: widget.onSelected == null ? null : () => widget.onSelected!(i),
                  hoverKey: widget.hoverKeyPrefix == null ? null : '${widget.hoverKeyPrefix}/$i',
                  textColor: p.text,
                ),
              ],
            ],
          ),
        ),
      );
      },
    );
  }
}

class _TabItem extends StatelessWidget {
  const _TabItem({
    required this.tab,
    required this.selected,
    required this.expanded,
    required this.onTap,
    required this.hoverKey,
    required this.textColor,
  });

  final GlassTab tab;
  final bool selected;
  final bool expanded;
  final VoidCallback? onTap;
  final Object? hoverKey;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    return HoverTarget(
      hoverKey: hoverKey,
      onTap: onTap,
      enabled: onTap != null,
      builder: (context, state, _) => HoverAnimator(
        state: state,
        hoverScale: 1,
        pressScale: 0.94,
        builder: (context, raise, press, scale) => Transform.scale(
          scale: scale,
          child: GlassSurface(
            shape: const GlassShape.capsule(),
            material: GlassMaterial.borderless,
            // The selected item is the thin fill (white 17%), not the white
            // toggled look: it is a selection, not a toggle.
            tint: selected ? p.thin.withValues(alpha: 0.17 + 0.08 * raise) : null,
            raise: selected ? 0 : raise,
            press: press,
            specular: false,
            repaintBoundary: false,
            backdrop: GlassBackdropMode.tintOnly,
            child: SizedBox(
              height: GlassTabBar.item,
              child: Row(
                mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
                children: <Widget>[
                  SizedBox(
                    width: GlassTabBar.item,
                    height: GlassTabBar.item,
                    child: Center(
                      child: GlassIcon(tab.icon, size: 22, color: selected ? p.text : p.text.withValues(alpha: 0.8)),
                    ),
                  ),
                  if (expanded)
                    Expanded(
                      child: Text(
                        tab.label,
                        style: theme.typography.headline.copyWith(color: selected ? p.text : p.text.withValues(alpha: 0.85)),
                        maxLines: 1,
                        overflow: TextOverflow.clip,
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
