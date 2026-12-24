import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../input/hover_target.dart';
import '../material/glass_surface.dart';
import '../theme/glass_spring.dart';
import '../theme/glass_theme.dart';
import 'window_pin.dart';

/// Where an ornament hangs off the window.
enum OrnamentEdge { top, bottom, leading, trailing }

/// The parts of a window the host's window manager wants to know about when
/// a pointer hits them (the contract's WindowRegion kinds).
enum GlassWindowRegion { content, bar, close, grab, resize, pin }

/// The window's background.
enum GlassWindowStyle {
  /// The glass pane with its rim and shadow.
  glass,

  /// No pane at all (the Home View floats its icons in the room).
  plain,
}

/// Wraps a part of the window so the host can tag it, for example with the
/// contract's `WindowRegion(kind: ..., child: ...)`.
typedef GlassRegionBuilder = Widget Function(GlassWindowRegion region, Widget child);

/// A control strip attached to a window edge, floating just outside it on
/// its own glass: the visionOS ornament.
class GlassOrnament {
  const GlassOrnament({
    required this.child,
    this.edge = OrnamentEdge.bottom,
    this.gap = 0,
    this.glass = true,
    this.alignment = 0,
    this.padding = const EdgeInsets.all(12),
  });

  final Widget child;
  final OrnamentEdge edge;

  /// Extra distance from the window edge. At 0 a bottom ornament overlaps
  /// the window's bottom edge by 20 pt (its bottom 20 pt outside the pane)
  /// and the other edges float 12 pt outside, as on visionOS.
  final double gap;

  /// Paint the ornament on its own glass capsule.
  final bool glass;

  /// -1 start, 0 centre, 1 end along the edge.
  final double alignment;

  /// Space between the capsule and the controls: 12 pt around 44 pt buttons
  /// gives the 68 pt toolbar.
  final EdgeInsets padding;

  /// How far a bottom ornament's bottom edge sits outside the window.
  static const double bottomOverlap = 20;

  /// How far side and top ornaments float outside the window.
  static const double sideGap = 12;
}

/// Callbacks for the window bar's grab handle and the resize corner. Deltas
/// are in the overlay's logical pixels; the host owns the window's actual
/// position and size and passes them back in.
class GlassWindowGestures {
  const GlassWindowGestures({this.onMoveStart, this.onMove, this.onMoveEnd, this.onResize, this.onResizeEnd});

  final VoidCallback? onMoveStart;
  final ValueChanged<Offset>? onMove;
  final VoidCallback? onMoveEnd;
  final ValueChanged<Offset>? onResize;
  final VoidCallback? onResizeEnd;
}

/// A visionOS window: the glass pane with 44 pt circular corners, the light
/// rim, a soft shadow into the room, and the window bar beneath with the
/// close dot and the grab pill.
///
/// The widget's box is [size] plus the bar strip below it when [showBar] is
/// on, so the bar is inside the box and pinches on it hit (Flutter hit-tests
/// only inside a render box). Side and top ornaments still overflow the box;
/// put the window in a Stack with `clipBehavior: Clip.none` and give it a hit
/// box that is a little wider (the shell does: 80 px either side).
class GlassWindow extends StatefulWidget {
  const GlassWindow({
    super.key,
    required this.child,
    required this.size,
    this.title,
    this.onClose,
    this.onFocus,
    this.ornaments = const <GlassOrnament>[],
    this.focused = true,
    this.open = true,
    this.onClosed,
    this.showBar = true,
    this.resizable = true,
    this.gestures,
    this.headerTrailing,
    this.contentPadding = EdgeInsets.zero,
    this.clipContent = true,
    this.regionBuilder,
    this.hoverKeyPrefix,
    this.style = GlassWindowStyle.glass,
    this.dimmed = 0,
    this.anchorMode,
    this.onAnchorModeTap,
    this.barScale = 1,
  });

  /// The bar under the pane (the pill, the close dot, the pin) and the resize
  /// corner drawn this many times their size, for a host that shows small
  /// windows far away; the pane and the content keep [size].
  final double barScale;

  /// The window's anchor mode, shown by the pin beside the close dot. No
  /// pin when this or [onAnchorModeTap] is null.
  final GlassAnchorMode? anchorMode;

  /// A tap on the pin: the host moves the window to [GlassAnchorMode.next].
  final VoidCallback? onAnchorModeTap;

  final Widget child;
  final Size size;

  /// The navigation title, centred at the top of the content as visionOS
  /// apps draw theirs. Null for no title row.
  final String? title;

  /// Called when the close dot is pressed. The host then sets [open] to
  /// false and removes the window when [onClosed] fires.
  final VoidCallback? onClose;

  /// Called when anything in the window is pressed or grabbed.
  final VoidCallback? onFocus;
  final List<GlassOrnament> ornaments;

  /// Kept for the hosts; visionOS does not dim unfocused windows, so the
  /// pane looks the same either way.
  final bool focused;

  /// True animates the window in; false animates it out and then calls
  /// [onClosed].
  final bool open;
  final VoidCallback? onClosed;
  final bool showBar;
  final bool resizable;
  final GlassWindowGestures? gestures;

  /// Optional widgets at the end of the title row.
  final Widget? headerTrailing;
  final EdgeInsets contentPadding;
  final bool clipContent;

  /// Tags the content, bar, close circle, grab handle and resize corner for
  /// the host's hit testing. Identity when null.
  final GlassRegionBuilder? regionBuilder;

  /// Shares the hover and press state of the close circle, the grab handle
  /// and the resize corner between the two eye copies (the window id).
  final Object? hoverKeyPrefix;

  /// Glass pane or nothing.
  final GlassWindowStyle style;

  /// 0..1 darkens the pane, as visionOS does to a window under a sheet.
  final double dimmed;

  /// Height of the title row when [title] is set (the title's centre sits
  /// 38 pt below the top edge; Settings measures 40).
  static const double headerHeight = 76;

  /// The bar strip under the pane: 44 pt tall, the pill centred in it, so
  /// the pill's centre is 22 pt below the window.
  static const double barHeight = 44;
  static const double barGap = 0;

  /// Extra height under the content that holds the bar.
  static const double barExtent = barGap + barHeight;

  /// The pill, the dot and their gap.
  static const double pillWidth = 136;
  static const double pillHeight = 12;
  static const double closeDot = 15;
  static const double closeGap = 24;

  /// Centre to centre, the pin and the close dot: their 44 pt targets touch.
  static const double pinPitch = 44;

  /// The full box the widget occupies for a content [size]. With a bottom
  /// ornament the bar moves below the ornament, 20 pt further down.
  static Size boxFor(Size size, {bool showBar = true, bool bottomOrnament = false, double barScale = 1}) =>
      Size(size.width, size.height + (showBar ? barExtent * barScale + (bottomOrnament ? GlassOrnament.bottomOverlap : 0) : 0));

  @override
  State<GlassWindow> createState() => _GlassWindowState();
}

class _GlassWindowState extends State<GlassWindow> with SingleTickerProviderStateMixin {
  late final AnimationController _open = AnimationController.unbounded(vsync: this);
  bool _cornerHover = false;

  @override
  void initState() {
    super.initState();
    _open.value = widget.open ? 0 : 1;
    if (widget.open) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) GlassSpring.animateTo(_open, 1, GlassTheme.of(context).motion.spring);
      });
    }
    _open.addStatusListener((status) {
      if (!widget.open && _open.value <= 0.02) widget.onClosed?.call();
    });
  }

  @override
  void didUpdateWidget(GlassWindow old) {
    super.didUpdateWidget(old);
    if (old.open != widget.open) {
      final spring = GlassTheme.of(context).motion.spring;
      GlassSpring.animateTo(_open, widget.open ? 1 : 0, spring).whenComplete(() {
        if (!widget.open && mounted) widget.onClosed?.call();
      });
    }
  }

  @override
  void dispose() {
    _open.dispose();
    super.dispose();
  }

  bool get _hasBottomOrnament => widget.ornaments.any((o) => o.edge == OrnamentEdge.bottom);

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final size = widget.size;
    final plain = widget.style == GlassWindowStyle.plain;

    Widget content = widget.child;
    if (widget.title != null) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: GlassWindow.headerHeight,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                Text(
                  widget.title!,
                  style: theme.typography.title2,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (widget.headerTrailing != null) Positioned(right: 16, child: widget.headerTrailing!),
              ],
            ),
          ),
          Expanded(child: content),
        ],
      );
    }
    content = Padding(padding: widget.contentPadding, child: content);
    if (widget.clipContent && !plain) {
      content = ClipPath(clipper: _WindowClipper(GlassShape.continuous(theme.radii.window)), child: content);
    }

    final region = widget.regionBuilder ?? (GlassWindowRegion r, Widget c) => c;
    final body = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => widget.onFocus?.call(),
      child: GlassSurface(
        shape: GlassShape.continuous(theme.radii.window),
        material: plain ? GlassMaterial.none : GlassMaterial.glass,
        elevation: plain ? 0 : 1,
        specular: !plain,
        dim: widget.dimmed,
        child: SizedBox.fromSize(size: size, child: region(GlassWindowRegion.content, content)),
      ),
    );

    final bottomOrnament = _hasBottomOrnament;
    final barTop = size.height + (bottomOrnament ? GlassOrnament.bottomOverlap : 0);
    final bs = widget.barScale;
    final extent = widget.showBar ? GlassWindow.barExtent * bs + (bottomOrnament ? GlassOrnament.bottomOverlap : 0) : 0.0;
    final children = <Widget>[
      Positioned(left: 0, top: 0, width: size.width, height: size.height, child: body),
      if (widget.resizable && !plain)
        Positioned(
          right: -6 * bs,
          top: size.height - 38 * bs,
          child: _scaled(
            bs,
            region(
              GlassWindowRegion.resize,
              _ResizeCorner(
                hover: _cornerHover,
                onHover: (h) => setState(() => _cornerHover = h),
                gestures: widget.gestures,
                onFocus: widget.onFocus,
                hoverKey: widget.hoverKeyPrefix == null ? null : '${widget.hoverKeyPrefix}/resize',
              ),
            ),
          ),
        ),
      if (widget.showBar)
        Positioned(
          left: 0,
          width: size.width,
          top: barTop,
          height: GlassWindow.barHeight * bs,
          // The bar laid out at its own size over 1 / [barScale] of the
          // width, then scaled up: the pill, the dot and the pin grow, their
          // spacing with them, and the hit boxes follow the transform.
          child: FittedBox(
            fit: BoxFit.fill,
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: size.width / bs,
              height: GlassWindow.barHeight,
              child: region(
                GlassWindowRegion.bar,
                _WindowBar(
                  onClose: widget.onClose,
                  gestures: widget.gestures,
                  onFocus: widget.onFocus,
                  width: size.width / bs,
                  region: region,
                  hoverKeyPrefix: widget.hoverKeyPrefix,
                  anchorMode: widget.onAnchorModeTap == null ? null : widget.anchorMode,
                  onAnchorModeTap: widget.onAnchorModeTap,
                ),
              ),
            ),
          ),
        ),
      for (final o in widget.ornaments) _positionOrnament(o, size, theme),
    ];

    return AnimatedBuilder(
      animation: _open,
      builder: (context, child) {
        final t = _open.value.clamp(0.0, 1.0);
        final scale = 0.9 + 0.1 * t;
        return Opacity(
          opacity: t,
          child: Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()..scaleByDouble(scale, scale, 1, 1),
            child: child,
          ),
        );
      },
      child: SizedBox(
        width: size.width,
        height: size.height + extent,
        child: Stack(clipBehavior: Clip.none, children: children),
      ),
    );
  }

  /// [child] drawn [s] times its size (its layout box too).
  static Widget _scaled(double s, Widget child) => s == 1
      ? child
      : _ScaledBox(scale: s, child: child);

  Widget _positionOrnament(GlassOrnament o, Size size, GlassThemeData theme) {
    final child = o.glass
        ? GlassSurface(
            shape: const GlassShape.capsule(),
            elevation: 0.35,
            padding: o.padding,
            child: o.child,
          )
        : o.child;
    switch (o.edge) {
      case OrnamentEdge.bottom:
        return Positioned(
          left: 0,
          right: 0,
          top: size.height + GlassOrnament.bottomOverlap + o.gap,
          child: FractionalTranslation(
            translation: const Offset(0, -1),
            child: Align(alignment: Alignment(o.alignment, 0), child: child),
          ),
        );
      case OrnamentEdge.top:
        return Positioned(
          left: 0,
          right: 0,
          top: -(o.gap + GlassOrnament.sideGap),
          child: FractionalTranslation(
            translation: const Offset(0, -1),
            child: Align(alignment: Alignment(o.alignment, 0), child: child),
          ),
        );
      case OrnamentEdge.leading:
        return Positioned(
          top: 0,
          height: size.height,
          left: -(o.gap + GlassOrnament.sideGap),
          child: FractionalTranslation(
            translation: const Offset(-1, 0),
            child: Align(alignment: Alignment(0, o.alignment), child: child),
          ),
        );
      case OrnamentEdge.trailing:
        return Positioned(
          top: 0,
          height: size.height,
          right: -(o.gap + GlassOrnament.sideGap),
          child: FractionalTranslation(
            translation: const Offset(1, 0),
            child: Align(alignment: Alignment(0, o.alignment), child: child),
          ),
        );
    }
  }
}

class _WindowClipper extends CustomClipper<Path> {
  const _WindowClipper(this.shape);
  final GlassShape shape;
  @override
  Path getClip(Size size) => shape.path(Offset.zero & size);
  @override
  bool shouldReclip(_WindowClipper old) => old.shape != shape;
}

/// The strip beneath a window: the close dot and the grab pill, centred.
class _WindowBar extends StatefulWidget {
  const _WindowBar({
    required this.onClose,
    required this.gestures,
    required this.onFocus,
    required this.width,
    required this.region,
    required this.hoverKeyPrefix,
    this.anchorMode,
    this.onAnchorModeTap,
  });
  final GlassAnchorMode? anchorMode;
  final VoidCallback? onAnchorModeTap;
  final VoidCallback? onClose;
  final GlassWindowGestures? gestures;
  final VoidCallback? onFocus;
  final double width;
  final GlassRegionBuilder region;
  final Object? hoverKeyPrefix;

  @override
  State<_WindowBar> createState() => _WindowBarState();
}

class _WindowBarState extends State<_WindowBar> {
  bool _dragging = false;

  /// Bumped on every mode change: the line under the bar restarts.
  int _changes = 0;

  @override
  void didUpdateWidget(_WindowBar old) {
    super.didUpdateWidget(old);
    final m = widget.anchorMode;
    if (m != null && old.anchorMode != null && m != old.anchorMode) _changes++;
  }

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    final pillWidth = widget.width < GlassWindow.pillWidth / 0.6 ? widget.width * 0.6 : GlassWindow.pillWidth;
    // The pill is centred under the window; the dot sits to its left.
    final closeLeft = (widget.width - pillWidth) / 2 - GlassWindow.closeGap - GlassWindow.closeDot;
    // The pin sits beside the close dot on its left, one 44 pt target
    // further, so the two targets touch and never overlap.
    final pinCentre = closeLeft + GlassWindow.closeDot / 2 - GlassWindow.pinPitch;
    final mode = widget.anchorMode;
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        if (mode != null)
          Positioned(
            left: pinCentre - 22,
            top: 0,
            width: 44,
            height: GlassWindow.barHeight,
            child: widget.region(
              GlassWindowRegion.pin,
              WindowPinButton(
                key: const ValueKey('window-pin'),
                mode: mode,
                onTap: widget.onAnchorModeTap,
                hoverKey: widget.hoverKeyPrefix == null ? null : '${widget.hoverKeyPrefix}/pin',
              ),
            ),
          ),
        if (mode != null && _changes > 0)
          Positioned(
            left: pinCentre - 160,
            width: 320,
            top: GlassWindow.barHeight - 2,
            child: Center(child: AnchorModeToast(key: ValueKey(_changes), mode: mode)),
          ),
        if (widget.onClose != null)
          Positioned(
            left: closeLeft + GlassWindow.closeDot / 2 - 22,
            top: 0,
            width: 44,
            height: GlassWindow.barHeight,
            child: widget.region(
              GlassWindowRegion.close,
              HoverTarget(
                hoverKey: widget.hoverKeyPrefix == null ? null : '${widget.hoverKeyPrefix}/close',
                onTap: widget.onClose,
                builder: (context, state, _) => HoverAnimator(
                  state: state,
                  hoverScale: 1,
                  pressScale: 0.92,
                  builder: (context, raise, press, scale) {
                    // The dot grows into a 44 pt circle with the x glyph.
                    final d = GlassWindow.closeDot + (44 - GlassWindow.closeDot) * raise;
                    return Center(
                      child: Transform.scale(
                        scale: scale,
                        child: Container(
                          width: d,
                          height: d,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color.lerp(p.bar, p.barHover, raise),
                          ),
                          child: raise > 0.3
                              ? Center(
                                  child: Opacity(
                                    opacity: ((raise - 0.3) / 0.7).clamp(0, 1),
                                    child: GlassIcon(GlassIcons.close, size: 16, color: p.onSelected, strokeWidth: 2.2),
                                  ),
                                )
                              : null,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        Positioned(
          left: (widget.width - pillWidth) / 2,
          top: 0,
          width: pillWidth,
          height: GlassWindow.barHeight,
          child: widget.region(
            GlassWindowRegion.grab,
            HoverTarget(
              hoverKey: widget.hoverKeyPrefix == null ? null : '${widget.hoverKeyPrefix}/grab',
              cursor: SystemMouseCursors.grab,
              onPressChanged: (pressed) {
                if (pressed) {
                  widget.onFocus?.call();
                  widget.gestures?.onMoveStart?.call();
                } else {
                  widget.gestures?.onMoveEnd?.call();
                }
                setState(() => _dragging = pressed);
              },
              builder: (context, state, _) => HoverAnimator(
                state: HoverState(hovered: state.hovered || _dragging, pressed: false, focused: false),
                hoverScale: 1,
                builder: (context, raise, press, scale) => Listener(
                  onPointerMove: (e) {
                    if (_dragging) widget.gestures?.onMove?.call(e.delta);
                  },
                  child: Center(
                    child: Container(
                      width: pillWidth,
                      height: GlassWindow.pillHeight + 2 * raise,
                      decoration: BoxDecoration(
                        color: Color.lerp(p.bar, p.barHover, raise),
                        borderRadius: BorderRadius.circular(GlassWindow.pillHeight),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ResizeCorner extends StatelessWidget {
  const _ResizeCorner({
    required this.hover,
    required this.onHover,
    required this.gestures,
    required this.onFocus,
    required this.hoverKey,
  });
  final bool hover;
  final ValueChanged<bool> onHover;
  final GlassWindowGestures? gestures;
  final VoidCallback? onFocus;
  final Object? hoverKey;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    return HoverTarget(
      hoverKey: hoverKey,
      cursor: SystemMouseCursors.resizeDownRight,
      behavior: HitTestBehavior.translucent,
      onHoverChanged: onHover,
      onPressChanged: (pressed) {
        if (pressed) onFocus?.call();
        if (!pressed) gestures?.onResizeEnd?.call();
      },
      builder: (context, state, _) => Listener(
        onPointerMove: (e) {
          if (state.pressed) gestures?.onResize?.call(e.delta);
        },
        child: AnimatedOpacity(
          duration: theme.motion.fast,
          opacity: state.hovered || state.pressed ? 1 : 0,
          child: SizedBox(
            width: 44,
            height: 44,
            child: CustomPaint(painter: _CornerPainter(theme.palette.bar, theme.radii.window)),
          ),
        ),
      ),
    );
  }
}

class _CornerPainter extends CustomPainter {
  _CornerPainter(this.color, this.radius);
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    // An arc following the window corner, drawn just outside it.
    final r = radius + 4;
    final rect = Rect.fromLTWH(size.width - 6 - 2 * r, size.height - 6 - 2 * r, 2 * r, 2 * r);
    canvas.drawArc(
      rect,
      0.08,
      1.41,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_CornerPainter old) => old.color != color || old.radius != radius;
}

/// Lays [child] out at its own size and draws it [scale] times larger, with
/// a layout box of the scaled size (so a Positioned edge stays put).
class _ScaledBox extends SingleChildRenderObjectWidget {
  const _ScaledBox({required this.scale, required super.child});
  final double scale;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderScaledBox(scale);

  @override
  void updateRenderObject(BuildContext context, _RenderScaledBox renderObject) => renderObject.scale = scale;
}

class _RenderScaledBox extends RenderProxyBox {
  _RenderScaledBox(this._scale);
  double _scale;
  set scale(double v) {
    if (v == _scale) return;
    _scale = v;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final c = child;
    if (c == null) {
      size = constraints.smallest;
      return;
    }
    c.layout(const BoxConstraints(), parentUsesSize: true);
    size = constraints.constrain(c.size * _scale);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = child;
    if (c == null) return;
    context.pushTransform(needsCompositing, offset, Matrix4.diagonal3Values(_scale, _scale, 1), (context, o) => context.paintChild(c, o));
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.scaleByDouble(_scale, _scale, 1, 1);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    return hitTestChildren(result, position: position);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final c = child;
    if (c == null) return false;
    return result.addWithPaintTransform(
      transform: Matrix4.diagonal3Values(_scale, _scale, 1),
      position: position,
      hitTest: (result, p) => c.hitTest(result, position: p),
    );
  }
}
