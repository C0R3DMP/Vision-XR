import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// Spring helpers shared by windows, sheets and the home view.
abstract final class GlassSpring {
  /// Drives [controller] from its current value and velocity to [target]
  /// with [spring]. The controller must be unbounded.
  static TickerFuture animateTo(
    AnimationController controller,
    double target,
    SpringDescription spring, {
    double velocity = 0,
  }) {
    final sim = SpringSimulation(spring, controller.value, target, velocity);
    return controller.animateWith(sim);
  }
}

/// Animates an [Offset] with a spring whenever [target] changes.
///
/// Used for window moves: the window follows the hand directly during the
/// drag and settles with the gentle spring when released.
class SpringOffset extends StatefulWidget {
  const SpringOffset({
    super.key,
    required this.target,
    required this.spring,
    required this.builder,
    this.immediate = false,
  });

  final Offset target;
  final SpringDescription spring;

  /// When true, jump to the target without animating (during a drag).
  final bool immediate;
  final Widget Function(BuildContext context, Offset value) builder;

  @override
  State<SpringOffset> createState() => _SpringOffsetState();
}

class _SpringOffsetState extends State<SpringOffset> with TickerProviderStateMixin {
  late final AnimationController _x = AnimationController.unbounded(vsync: this);
  late final AnimationController _y = AnimationController.unbounded(vsync: this);

  @override
  void initState() {
    super.initState();
    _x.value = widget.target.dx;
    _y.value = widget.target.dy;
  }

  @override
  void didUpdateWidget(SpringOffset old) {
    super.didUpdateWidget(old);
    if (old.target != widget.target || old.immediate != widget.immediate) {
      if (widget.immediate) {
        _x.stop();
        _y.stop();
        _x.value = widget.target.dx;
        _y.value = widget.target.dy;
      } else {
        GlassSpring.animateTo(_x, widget.target.dx, widget.spring, velocity: _x.velocity);
        GlassSpring.animateTo(_y, widget.target.dy, widget.spring, velocity: _y.velocity);
      }
    }
  }

  @override
  void dispose() {
    _x.dispose();
    _y.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[_x, _y]),
        builder: (context, _) => widget.builder(context, Offset(_x.value, _y.value)),
      );
}

/// Animates a [Size] with a spring whenever [target] changes.
class SpringSize extends StatefulWidget {
  const SpringSize({
    super.key,
    required this.target,
    required this.spring,
    required this.builder,
    this.immediate = false,
  });

  final Size target;
  final SpringDescription spring;
  final bool immediate;
  final Widget Function(BuildContext context, Size value) builder;

  @override
  State<SpringSize> createState() => _SpringSizeState();
}

class _SpringSizeState extends State<SpringSize> with TickerProviderStateMixin {
  late final AnimationController _w = AnimationController.unbounded(vsync: this);
  late final AnimationController _h = AnimationController.unbounded(vsync: this);

  @override
  void initState() {
    super.initState();
    _w.value = widget.target.width;
    _h.value = widget.target.height;
  }

  @override
  void didUpdateWidget(SpringSize old) {
    super.didUpdateWidget(old);
    if (old.target != widget.target || old.immediate != widget.immediate) {
      if (widget.immediate) {
        _w.stop();
        _h.stop();
        _w.value = widget.target.width;
        _h.value = widget.target.height;
      } else {
        GlassSpring.animateTo(_w, widget.target.width, widget.spring, velocity: _w.velocity);
        GlassSpring.animateTo(_h, widget.target.height, widget.spring, velocity: _h.velocity);
      }
    }
  }

  @override
  void dispose() {
    _w.dispose();
    _h.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[_w, _h]),
        builder: (context, _) => widget.builder(
          context,
          Size(_w.value.clamp(1, double.infinity), _h.value.clamp(1, double.infinity)),
        ),
      );
}
