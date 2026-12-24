import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../material/glass_surface.dart';
import '../theme/glass_spring.dart';
import '../theme/glass_theme.dart';
import 'glass_button.dart';

/// A sheet over a window: the same glass,
/// 48 pt corners, the close button in the top-left corner, centred in front
/// of its parent, which the host dims with `GlassWindow.dimmed`.
class GlassSheet extends StatefulWidget {
  const GlassSheet({
    super.key,
    required this.child,
    this.title,
    this.width = 380,
    this.onDismiss,
    this.actions = const <Widget>[],
    this.open = true,
    this.onClosed,
    this.padding = const EdgeInsets.fromLTRB(28, 20, 28, 24),
    this.minHeight = 0,
  });

  final Widget child;
  final String? title;
  final double width;

  /// A sheet keeps the reference's proportions: pass `sizeFor(parent).height`.
  final double minHeight;
  final VoidCallback? onDismiss;
  final List<Widget> actions;
  final bool open;
  final VoidCallback? onClosed;
  final EdgeInsets padding;

  /// The size visionOS gives a sheet on a parent of [parent] size.
  static Size sizeFor(Size parent) => Size(parent.width * 0.39, parent.height * 0.66);

  @override
  State<GlassSheet> createState() => _GlassSheetState();
}

class _GlassSheetState extends State<GlassSheet> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController.unbounded(vsync: this);

  @override
  void initState() {
    super.initState();
    _c.value = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) GlassSpring.animateTo(_c, widget.open ? 1 : 0, GlassTheme.of(context).motion.spring);
    });
  }

  @override
  void didUpdateWidget(GlassSheet old) {
    super.didUpdateWidget(old);
    if (old.open != widget.open) {
      GlassSpring.animateTo(_c, widget.open ? 1 : 0, GlassTheme.of(context).motion.spring).whenComplete(() {
        if (!widget.open && mounted) widget.onClosed?.call();
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final t = _c.value.clamp(0.0, 1.0);
        return Opacity(
          opacity: t,
          child: Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()..scaleByDouble(0.9 + 0.1 * t, 0.9 + 0.1 * t, 1, 1),
            child: child,
          ),
        );
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: widget.width, maxWidth: widget.width, minHeight: widget.minHeight),
        child: GlassSurface(
          shape: GlassShape.continuous(theme.radii.sheet),
          elevation: 1,
          child: Stack(
            children: <Widget>[
              Padding(
                padding: widget.padding.copyWith(top: widget.onDismiss != null ? 20 : widget.padding.top),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (widget.title != null)
                      Padding(
                        padding: EdgeInsets.only(left: widget.onDismiss != null ? 48 : 0, right: widget.onDismiss != null ? 48 : 0, top: 8),
                        child: Text(widget.title!, style: theme.typography.title2, textAlign: TextAlign.center),
                      ),
                    if (widget.title != null) const SizedBox(height: 20),
                    widget.child,
                    if (widget.actions.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 24),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: <Widget>[
                          for (var i = 0; i < widget.actions.length; i++) ...<Widget>[
                            if (i > 0) const SizedBox(width: 16),
                            widget.actions[i],
                          ],
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.onDismiss != null)
                Positioned(
                  left: 20,
                  top: 20,
                  child: GlassIconButton(icon: GlassIcons.close, iconSize: 18, onPressed: widget.onDismiss),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
