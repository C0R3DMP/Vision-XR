import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../input/hover_target.dart';
import '../theme/glass_theme.dart';
import '../widgets/glass_tab_bar.dart';
import 'app_icons.dart';

/// The Home View: round app icons in a
/// honeycomb floating in the room, labels beneath, page dots below, and the
/// Apps / People / Environments tab bar at the left. No plate, no shadow.
///
/// Every length is a multiple of the icon diameter D, measured on
/// guide_apps_view.png (D = 60 px there): rows of 4, 5 and 4 icons, the
/// short rows centred under the long one; column pitch 1.87 D, row pitch
/// 1.61 D; label caps 0.098 D tall with their centre 0.158 D below the
/// icon; page dots 0.058 D at 0.137 D pitch, 1.23 D below the last row; the
/// tab bar (68 pt wide, 0.53 D) centred 1.71 D left of the long row's first
/// icon and on the middle row. With the tab bar at its 68 pt the icon is
/// D = 128 pt, the default here. The view scales itself down to fit the
/// box it is given.
///
/// [parallax] is the head offset from the view's centre in -1..1 on each
/// axis; icons on nearer depth layers move more, which gives the grid depth.
class HomeView extends StatelessWidget {
  const HomeView({
    super.key,
    this.apps = OrionApp.values,
    this.onOpen,
    this.parallax = Offset.zero,
    this.iconSize = 128,
    this.rowPattern = const <int>[4, 5, 4],
    this.showLabels = true,
    this.hoverKeyPrefix = 'home',
    this.showTabBar = true,
    this.selectedTab = 0,
    this.onTab,
    this.pages = 1,
    this.page = 0,
    this.tabBarExpanded,
  });

  final List<OrionApp> apps;
  final ValueChanged<OrionApp>? onOpen;
  final Offset parallax;

  /// The icon diameter D, in the view's own points.
  final double iconSize;

  /// Icons per row, repeated for longer lists (the honeycomb 4, 5, 4).
  final List<int> rowPattern;
  final bool showLabels;

  /// Shares each icon's hover between the two eye copies.
  final Object? hoverKeyPrefix;

  /// The Apps / People / Environments ornament.
  final bool showTabBar;
  final int selectedTab;
  final ValueChanged<int>? onTab;

  /// Page dots beneath the grid.
  final int pages;
  final int page;
  final bool? tabBarExpanded;

  static const List<GlassTab> tabs = <GlassTab>[
    GlassTab(icon: GlassIcons.apps, label: 'Apps'),
    GlassTab(icon: GlassIcons.people, label: 'People'),
    GlassTab(icon: GlassIcons.environments, label: 'Environments'),
  ];

  // Ratios to D, measured (spec section 5).
  static const double pitchRatio = 1.87;
  static const double rowPitchRatio = 1.61;
  static const double labelCapRatio = 0.098;
  static const double labelGapRatio = 0.158;
  static const double dotRatio = 0.058;
  static const double dotPitchRatio = 0.137;
  static const double dotsBelowRatio = 1.23;
  static const double tabBarLeftRatio = 1.71;

  List<List<OrionApp>> _rows() {
    final rows = <List<OrionApp>>[];
    var i = 0;
    var k = 0;
    while (i < apps.length) {
      final n = rowPattern[k % rowPattern.length];
      rows.add(apps.sublist(i, math.min(i + n, apps.length)));
      i += n;
      k++;
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final d = iconSize;
    final pitch = pitchRatio * d;
    final rowPitch = rowPitchRatio * d;
    final rows = _rows();
    final widest = rowPattern.fold<int>(0, math.max);
    // Centres in the grid's frame: the long row's first icon centre is x = 0,
    // the first row's centre is y = 0.
    final gridCx = (widest - 1) * pitch / 2;
    final lastY = (rows.length - 1) * rowPitch;
    const tabW = GlassTabBar.collapsedWidth;
    final tabH = GlassTabBar.heightFor(tabs.length);
    final tabCx = -tabBarLeftRatio * d;
    final tabCy = lastY / 2;
    final dotsY = lastY + dotsBelowRatio * d;
    final dot = dotRatio * d;

    // The natural box: from the tab bar (or the first icon) to the last
    // icon, from the first row's top to the page dots.
    final left = showTabBar ? math.min(tabCx - tabW / 2, -d / 2) : -d / 2;
    final right = (widest - 1) * pitch + d / 2;
    final top = math.min(-d / 2, showTabBar ? tabCy - tabH / 2 : -d / 2);
    final labelBottom = lastY + d / 2 + (showLabels ? labelGapRatio * d + 0.12 * d : 0);
    final bottom = math.max(dotsY + dot, labelBottom);
    Offset at(double x, double y) => Offset(x - left, y - top);

    final children = <Widget>[];
    for (var r = 0; r < rows.length; r++) {
      final row = rows[r];
      for (var c = 0; c < row.length; c++) {
        final app = row[c];
        final cx = gridCx + (c - (row.length - 1) / 2) * pitch;
        final cy = r * rowPitch;
        final o = at(cx - d, cy - d / 2);
        children.add(
          Positioned(
            left: o.dx,
            top: o.dy,
            child: HomeAppIcon(
              app: app,
              size: d,
              onOpen: onOpen,
              showLabel: showLabels,
              hoverKey: hoverKeyPrefix == null ? null : '$hoverKeyPrefix/${app.name}',
              // Depth: the grid is on a gentle sphere, outer icons are
              // nearer the eye and move more with the head.
              parallax: parallax * _depth(r, c, rows.length, row.length),
            ),
          ),
        );
      }
    }
    if (showTabBar) {
      final o = at(tabCx - tabW / 2, tabCy - tabH / 2);
      children.add(
        Positioned(
          left: o.dx,
          top: o.dy,
          child: GlassTabBar(
            tabs: tabs,
            selected: selectedTab,
            onSelected: onTab,
            expanded: tabBarExpanded,
            hoverKeyPrefix: hoverKeyPrefix == null ? null : '$hoverKeyPrefix/tabs',
          ),
        ),
      );
    }
    final dotPitch = dotPitchRatio * d;
    for (var i = 0; i < pages; i++) {
      final o = at(gridCx + (i - (pages - 1) / 2) * dotPitch - dot / 2, dotsY - dot / 2);
      children.add(
        Positioned(
          left: o.dx,
          top: o.dy,
          child: Container(
            width: dot,
            height: dot,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Color.fromRGBO(255, 255, 255, i == page ? 1 : 0.4),
            ),
          ),
        ),
      );
    }

    final natural = SizedBox(
      width: right - left,
      height: bottom - top,
      child: Stack(clipBehavior: Clip.none, children: children),
    );
    return FittedBox(fit: BoxFit.scaleDown, child: natural);
  }

  static double _depth(int r, int c, int rows, int cols) {
    final dr = rows == 1 ? 0.0 : (r - (rows - 1) / 2).abs() / ((rows - 1) / 2);
    final dc = cols == 1 ? 0.0 : (c - (cols - 1) / 2).abs() / ((cols - 1) / 2);
    return 10 + 10 * (dr + dc) / 2;
  }
}

/// One round app icon with its label. The widget's box is 2 D wide (the
/// label may be wider than the icon) with the icon centred at the top;
/// hover lifts and grows it a little and brightens the label.
class HomeAppIcon extends StatelessWidget {
  const HomeAppIcon({
    super.key,
    required this.app,
    this.size = 128,
    this.onOpen,
    this.parallax = Offset.zero,
    this.showLabel = true,
    this.hoverKey,
  });

  final OrionApp app;
  final double size;
  final ValueChanged<OrionApp>? onOpen;
  final Offset parallax;
  final bool showLabel;
  final Object? hoverKey;

  /// Label opacity at rest (raised to 100% on hover).
  static const double labelOpacity = 0.85;

  /// The label's text style for an icon of diameter [d]: caps 0.098 D tall,
  /// white with a soft shadow (guide_apps_view.png).
  static TextStyle labelStyle(GlassThemeData theme, double d) => theme.typography.body.copyWith(
        fontSize: HomeView.labelCapRatio * d / OrionBrand.uiCapHeight,
        letterSpacing: GlassTypography.rowTracking * HomeView.labelCapRatio * d / OrionBrand.uiCapHeight,
        height: 1.0,
        color: const Color(0xFFFFFFFF),
        shadows: <Shadow>[Shadow(color: const Color(0x40000000), blurRadius: 0.05 * d, offset: Offset(0, 0.01 * d))],
      );

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final d = size;
    final labelBox = (HomeView.labelGapRatio + 0.12) * d;
    return HoverTarget(
      hoverKey: hoverKey,
      onTap: onOpen == null ? null : () => onOpen!(app),
      enabled: onOpen != null,
      behavior: HitTestBehavior.deferToChild,
      builder: (context, state, _) => HoverAnimator(
        state: state,
        hoverScale: 1.1,
        pressScale: 0.95,
        builder: (context, raise, press, scale) => Transform.translate(
          offset: parallax,
          child: SizedBox(
            width: 2 * d,
            height: d + (showLabel ? labelBox : 0),
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned(
                  left: d / 2,
                  top: -0.04 * d * raise,
                  child: Transform.scale(
                    scale: scale,
                    child: Semantics(
                      button: true,
                      label: app.label,
                      child: SizedBox(
                        width: d,
                        height: d,
                        child: CustomPaint(painter: AppIconPainter(app, raise: raise)),
                      ),
                    ),
                  ),
                ),
                if (showLabel)
                  Positioned(
                    left: 0,
                    top: d,
                    width: 2 * d,
                    height: labelBox,
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _LabelPainter(
                          app.label,
                          labelStyle(theme, d).copyWith(color: Color.fromRGBO(255, 255, 255, labelOpacity + (1 - labelOpacity) * raise)),
                          capCentre: HomeView.labelGapRatio * d,
                          capHeight: HomeView.labelCapRatio * d,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Draws a label centred horizontally with its cap centre at [capCentre].
class _LabelPainter extends CustomPainter {
  _LabelPainter(this.text, this.style, {required this.capCentre, required this.capHeight});

  final String text;
  final TextStyle style;
  final double capCentre;
  final double capHeight;

  @override
  void paint(Canvas canvas, Size size) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    tp.paint(canvas, Offset((size.width - tp.width) / 2, capCentre + capHeight / 2 - baseline));
  }

  @override
  bool shouldRepaint(_LabelPainter old) => old.text != text || old.style != style || old.capCentre != capCentre;
}
