import 'package:flutter/widgets.dart';

import '../input/stereo_scroll.dart';

import '../brand/glass_icons.dart';
import '../input/hover_target.dart';
import '../theme/glass_theme.dart';
import 'glass_text_field.dart';

/// The visionOS Settings layout, measured on hig_focus_settings_poster.png:
///
/// * sidebar: the regular material (the pane reads 0.70 of the glass beside
///   it), 320 pt wide on the 1017 pt window, a 44 pt search field 10 pt in,
///   then 60 pt rows at 61 pt pitch with a 32 pt coloured icon disc 16 pt
///   from the row's start and the label 18 pt after it; the selected row
///   white 15% (lum 91 on 62), radius 20; a 27 pt gap between sections;
/// * content: the title centred 40 pt from the top; grouped cards 567 pt
///   wide, radius 20, black 28% (lum 60 to 69 on a pane of 88 to 90), 60 pt
///   rows, 1 pt separators white 15% across the card, the label 20 pt in,
///   a chevron white 57% 28 pt from the right edge, 48 pt between cards.
///
/// The window can be any size (the wearer resizes it, the shell lays windows
/// out smaller than the capture): the sidebar keeps the capture's share of
/// the width (0.315) between 200 and 320 pt, and below 600 pt of window it
/// folds to its icon discs, as a visionOS sidebar does when its window is
/// narrow. Both columns scroll when their content is taller than the window.
class GlassSplitView extends StatelessWidget {
  const GlassSplitView({super.key, required this.sidebar, required this.content, this.sidebarWidth});

  final Widget sidebar;
  final Widget content;

  /// A fixed sidebar width; null follows the window (see the class comment).
  final double? sidebarWidth;

  /// Below this window width the sidebar shows its icon discs only.
  static const double compactBelow = 600;

  /// The sidebar width when folded: the 32 pt disc with 16 pt either side
  /// and the row's 10 pt inset.
  static const double compactWidth = 84;

  static double sidebarWidthFor(double width) {
    if (width < compactBelow) return compactWidth;
    return (width * 0.315).clamp(200.0, 320.0);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final w = sidebarWidth ?? sidebarWidthFor(c.maxWidth);
        final compact = w <= compactWidth;
        return GlassSplitScope(
          compact: compact,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SizedBox(
                width: w,
                child: ColoredBox(color: GlassTheme.of(context).palette.regular, child: sidebar),
              ),
              Expanded(child: content),
            ],
          ),
        );
      },
    );
  }
}

/// Tells the sidebar rows that the sidebar is folded to its icons.
class GlassSplitScope extends InheritedWidget {
  const GlassSplitScope({super.key, required this.compact, required super.child});

  final bool compact;

  static bool compactOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<GlassSplitScope>()?.compact ?? false;

  @override
  bool updateShouldNotify(GlassSplitScope old) => old.compact != compact;
}

/// The sidebar column: a search field and the rows, sections separated by
/// [GlassSidebar.gap]; it scrolls when the window is short.
class GlassSidebar extends StatelessWidget {
  const GlassSidebar({super.key, required this.children, this.searchController, this.showSearch = true});

  final List<Widget> children;
  final TextEditingController? searchController;
  final bool showSearch;

  /// Between two sections of rows.
  static const Widget gap = SizedBox(height: 27);

  @override
  Widget build(BuildContext context) {
    final compact = GlassSplitScope.compactOf(context);
    return StereoScroll(
      slot: 'sidebar',
      builder: (context, controller) => SingleChildScrollView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(10, 22, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (showSearch && !compact) ...<Widget>[
              GlassTextField(controller: searchController, placeholder: 'Search', leadingIcon: GlassIcons.mic),
              const SizedBox(height: 10),
            ],
            ...children,
          ],
        ),
      ),
    );
  }
}

/// A sidebar row: a coloured icon disc, the label (one line, an ellipsis
/// when it does not fit), the selected row lit. In a folded sidebar the
/// row is the disc alone.
class GlassSidebarRow extends StatelessWidget {
  const GlassSidebarRow({
    super.key,
    required this.label,
    this.icon,
    this.iconColor = const Color(0xFF8E8E93),
    this.selected = false,
    this.onTap,
    this.hoverKey,
  });

  final String label;
  final GlassIcons? icon;
  final Color iconColor;
  final bool selected;
  final VoidCallback? onTap;
  final Object? hoverKey;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    final compact = GlassSplitScope.compactOf(context) && icon != null;
    return HoverTarget(
      hoverKey: hoverKey,
      onTap: onTap,
      enabled: onTap != null,
      builder: (context, state, _) => HoverAnimator(
        state: state,
        builder: (context, raise, press, _) => SizedBox(
          height: 61,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 1),
            child: Semantics(
              label: label,
              selected: selected,
              button: onTap != null,
              child: CustomPaint(
                painter: _RowFill(selected: selected, raise: raise, color: const Color(0x26FFFFFF), hover: p.thin),
                child: compact
                    ? Center(child: _IconDisc(icon: icon!, color: iconColor))
                    : Padding(
                        padding: const EdgeInsets.only(left: 16, right: 12),
                        child: Row(
                          children: <Widget>[
                            if (icon != null) ...<Widget>[
                              _IconDisc(icon: icon!, color: iconColor),
                              const SizedBox(width: 18),
                            ],
                            Expanded(
                              child: Text(label, style: theme.typography.body, maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false),
                            ),
                          ],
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

class _IconDisc extends StatelessWidget {
  const _IconDisc({required this.icon, required this.color});
  final GlassIcons icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color.lerp(color, const Color(0xFFFFFFFF), 0.12)!, color],
          ),
        ),
        child: Center(child: GlassIcon(icon, size: 20, color: const Color(0xFFFFFFFF))),
      );
}

class _RowFill extends CustomPainter {
  _RowFill({required this.selected, required this.raise, required this.color, required this.hover});
  final bool selected;
  final double raise;
  final Color color;
  final Color hover;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(20));
    if (selected) canvas.drawRRect(r, Paint()..color = color);
    if (raise > 0) canvas.drawRRect(r, Paint()..color = hover.withValues(alpha: hover.a * 0.6 * raise));
  }

  @override
  bool shouldRepaint(_RowFill old) => old.selected != selected || old.raise != raise;
}

/// The content pane of a split view: the navigation title centred 40 pt
/// from the top (one line, an ellipsis when the pane is narrow), then the
/// grouped cards, scrolling. The side margins shrink with the pane.
class GlassListPane extends StatelessWidget {
  const GlassListPane({super.key, required this.title, required this.children, this.maxCardWidth = 567});

  final String title;
  final List<Widget> children;
  final double maxCardWidth;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final side = c.maxWidth < 420 ? 14.0 : 28.0;
        return Column(
          children: <Widget>[
            SizedBox(
              height: 82,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: side),
                child: Center(
                  child: Text(title, style: theme.typography.title2, maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false),
                ),
              ),
            ),
            Expanded(
              child: StereoScroll(
                slot: 'detail/$title',
                builder: (context, controller) => SingleChildScrollView(
                  controller: controller,
                  padding: EdgeInsets.fromLTRB(side, 4, side, 28),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxCardWidth),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// A grouped card of rows: radius 20, black 28%, full-width separators
/// white 15%, [spacing] below it.
class GlassListCard extends StatelessWidget {
  const GlassListCard({super.key, required this.rows, this.spacing = 48});

  final List<Widget> rows;
  final double spacing;

  static const Color fill = Color(0x47000000);
  static const Color separator = Color(0x26FFFFFF);

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: spacing),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: ColoredBox(
            color: fill,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (var i = 0; i < rows.length; i++) ...<Widget>[
                  if (i > 0) Container(height: 1, color: separator),
                  rows[i],
                ],
              ],
            ),
          ),
        ),
      );
}

/// A row in a grouped card, at least 60 pt tall and taller when its text
/// needs it. The label takes the space the trailing control leaves (two
/// lines at most, then an ellipsis); a [detail] goes under the label in the
/// secondary colour (three lines at most), or, with [detailTrailing] and no
/// [trailing], as the value at the row's end when it fits in a third of the
/// row. The trailing control (a switch, a button) keeps its own size at the
/// trailing edge and is never overlapped. The chevron shows when the row
/// leads somewhere and has no trailing control.
class GlassListRow extends StatelessWidget {
  const GlassListRow({
    super.key,
    required this.label,
    this.detail,
    this.trailing,
    this.chevron = true,
    this.detailTrailing = false,
    this.onTap,
    this.hoverKey,
    this.minHeight = 60,
  });

  final String label;
  final String? detail;
  final Widget? trailing;
  final bool chevron;
  final bool detailTrailing;
  final VoidCallback? onTap;
  final Object? hoverKey;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    Widget row(double raise) => CustomPaint(
          painter: _RowFill(selected: false, raise: raise, color: const Color(0x00000000), hover: p.thin),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 18, 10),
              child: LayoutBuilder(
                builder: (context, c) {
                  final valueAtEnd = detail != null && detailTrailing && trailing == null && _fits(detail!, theme.typography.body, c.maxWidth / 3);
                  return Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(label, style: theme.typography.body, maxLines: 2, overflow: TextOverflow.ellipsis),
                            if (detail != null && !valueAtEnd)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  detail!,
                                  style: theme.typography.footnote.copyWith(color: p.textSecondary),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (valueAtEnd) ...<Widget>[
                        const SizedBox(width: 12),
                        Text(detail!, style: theme.typography.body.copyWith(color: p.textSecondary), maxLines: 1, softWrap: false),
                      ],
                      if (trailing != null) ...<Widget>[const SizedBox(width: 12), trailing!],
                      if (chevron && trailing == null) ...<Widget>[
                        const SizedBox(width: 8),
                        GlassIcon(GlassIcons.chevronRight, size: 16, color: p.text.withValues(alpha: 0.57)),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        );
    if (onTap == null) return row(0);
    return HoverTarget(
      hoverKey: hoverKey,
      onTap: onTap,
      builder: (context, state, _) => HoverAnimator(state: state, builder: (context, raise, press, _) => row(raise)),
    );
  }

  static bool _fits(String text, TextStyle style, double width) {
    final tp = TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr, maxLines: 1)..layout();
    return tp.width <= width;
  }
}

/// Shortens a file path for a row's detail: the last [keep] parts after an
/// ellipsis ("…/files/settings.json"), the whole path when it is short.
String glassShortPath(String path, {int keep = 2}) {
  final parts = path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).toList();
  if (parts.length <= keep) return path;
  return '…/${parts.sublist(parts.length - keep).join('/')}';
}
