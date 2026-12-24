import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../theme/glass_theme.dart';

/// The headset's input, fed by the host every frame.
///
/// There is no touch in a headset. The host (the shell's hands and gaze code)
/// updates [position] with the gaze or fingertip cursor in the overlay's
/// logical coordinates, [pinched] when the thumb and index finger meet, and
/// optionally [pushDepth] in 0..1 for a push-through gesture on a key.
///
/// Mouse and touch still work everywhere for the desktop demo and the tests:
/// every [HoverTarget] also listens to ordinary pointer events. The shell
/// (PointerSynth) turns the hands into real pointer events in the left eye,
/// so in the app this controller is optional.
class GazeController extends ChangeNotifier {
  Offset? _position;
  bool _pinched = false;
  double _pushDepth = 0;

  /// Cursor position in the overlay's coordinate space, null when lost.
  Offset? get position => _position;

  /// Whether a pinch is held.
  bool get pinched => _pinched;

  /// Push-through depth 0..1 for a fingertip pressing into a surface.
  double get pushDepth => _pushDepth;

  static const Object _unset = Object();

  /// Update everything at once, once per tracking frame. A field left out is
  /// unchanged; pass `position: null` through [setPosition] to mark the
  /// cursor lost.
  void update({Object? position = _unset, bool? pinched, double? pushDepth}) {
    var changed = false;
    if (!identical(position, _unset) && position != _position) {
      _position = position as Offset?;
      changed = true;
    }
    if (pinched != null && pinched != _pinched) {
      _pinched = pinched;
      changed = true;
    }
    if (pushDepth != null && pushDepth != _pushDepth) {
      _pushDepth = pushDepth;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  void setPosition(Offset? p) => update(position: p);
  void setPinched(bool v) => update(pinched: v);
}

/// Supplies the [GazeController] to the tree.
class GazeScope extends InheritedNotifier<GazeController> {
  const GazeScope({super.key, required GazeController controller, required super.child})
      : super(notifier: controller);

  static GazeController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GazeScope>()?.notifier;
}

/// Interaction state handed to a [HoverTarget] builder.
class HoverState {
  const HoverState({required this.hovered, required this.pressed, required this.focused});
  final bool hovered;
  final bool pressed;
  final bool focused;

  static const HoverState none = HoverState(hovered: false, pressed: false, focused: false);

  @override
  bool operator ==(Object other) =>
      other is HoverState && other.hovered == hovered && other.pressed == pressed && other.focused == focused;

  @override
  int get hashCode => Object.hash(hovered, pressed, focused);
}

/// Shared hover and press state for stereo.
///
/// The shell builds the whole scene once per eye and
/// only the left eye receives pointer events. A [HoverTarget] with a
/// [HoverTarget.hoverKey] publishes its state here, and the copy in the other
/// eye mirrors it, so both eyes show the same glow and the same press. Only
/// the copy that received the event fires callbacks.
class HoverRegistry extends ChangeNotifier {
  HoverRegistry();

  /// The default registry, shared by every eye.
  static final HoverRegistry shared = HoverRegistry();

  final Map<Object, HoverState> _states = <Object, HoverState>{};

  HoverState? of(Object key) => _states[key];

  void set(Object key, HoverState state) {
    if (_states[key] == state) return;
    if (state == HoverState.none) {
      _states.remove(key);
    } else {
      _states[key] = state;
    }
    notifyListeners();
  }

  void clear() {
    _states.clear();
    notifyListeners();
  }
}

typedef HoverBuilder = Widget Function(BuildContext context, HoverState state, Widget? child);

/// Makes any widget a gaze and pointer target with hover, press and tap.
///
/// Hover comes from the [GazeController] cursor resting over the widget or
/// from a mouse. Press comes from a pinch that starts while hovered, from a
/// push-through deeper than [pushThreshold], or from a pointer down. [onTap]
/// fires on the release that completes a press started on this target.
class HoverTarget extends StatefulWidget {
  const HoverTarget({
    super.key,
    this.builder,
    this.child,
    this.onTap,
    this.onLongPress,
    this.onHoverChanged,
    this.onPressChanged,
    this.enabled = true,
    this.focused = false,
    this.pushThreshold = 0.6,
    this.repeatOnHold,
    this.cursor = SystemMouseCursors.click,
    this.behavior = HitTestBehavior.opaque,
    this.hoverKey,
    this.registry,
  }) : assert(builder != null || child != null);

  final HoverBuilder? builder;
  final Widget? child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final ValueChanged<bool>? onHoverChanged;
  final ValueChanged<bool>? onPressChanged;
  final bool enabled;
  final bool focused;
  final double pushThreshold;

  /// When set, [onTap] repeats at this interval while the press is held
  /// (after a 420 ms delay), the backspace behaviour.
  final Duration? repeatOnHold;
  final MouseCursor cursor;
  final HitTestBehavior behavior;

  /// Identifies this target across the two eye copies (see [HoverRegistry]).
  final Object? hoverKey;

  /// Registry for [hoverKey]; [HoverRegistry.shared] when null.
  final HoverRegistry? registry;

  @override
  State<HoverTarget> createState() => _HoverTargetState();
}

class _HoverTargetState extends State<HoverTarget> {
  GazeController? _gaze;
  bool _gazeHover = false;
  bool _gazePress = false;
  bool _lastWantPress = false;
  bool _pointerHover = false;
  bool _pointerPress = false;
  Ticker? _repeat;
  Duration? _pressStart;
  bool _longFired = false;
  Duration _lastRepeat = Duration.zero;
  HoverRegistry? _registry;
  HoverState _mirrored = HoverState.none;

  bool get _localHover => widget.enabled && (_gazeHover || _pointerHover);
  bool get _localPress => widget.enabled && (_gazePress || _pointerPress);

  HoverState get _state {
    final local = HoverState(hovered: _localHover, pressed: _localPress, focused: widget.focused);
    if (widget.hoverKey == null) return local;
    // Whichever copy saw the event wins; the other mirrors it.
    return HoverState(
      hovered: local.hovered || _mirrored.hovered,
      pressed: local.pressed || _mirrored.pressed,
      focused: widget.focused,
    );
  }

  @override
  void initState() {
    super.initState();
    _bindRegistry();
  }

  void _bindRegistry() {
    final r = widget.hoverKey == null ? null : (widget.registry ?? HoverRegistry.shared);
    if (r != _registry) {
      _registry?.removeListener(_onRegistry);
      _registry = r;
      _registry?.addListener(_onRegistry);
      _mirrored = _registry?.of(widget.hoverKey!) ?? HoverState.none;
    }
  }

  void _onRegistry() {
    final s = _registry!.of(widget.hoverKey!) ?? HoverState.none;
    if (s == _mirrored) return;
    final before = _state;
    _mirrored = s;
    if (before != _state && mounted) setState(() {});
  }

  @override
  void didUpdateWidget(HoverTarget old) {
    super.didUpdateWidget(old);
    if (old.hoverKey != widget.hoverKey || old.registry != widget.registry) _bindRegistry();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final g = GazeScope.maybeOf(context);
    if (g != _gaze) {
      _gaze?.removeListener(_onGaze);
      _gaze = g;
      _gaze?.addListener(_onGaze);
    }
  }

  @override
  void dispose() {
    _gaze?.removeListener(_onGaze);
    _registry?.removeListener(_onRegistry);
    _repeat?.dispose();
    super.dispose();
  }

  void _onGaze() {
    final g = _gaze!;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return;
    var inside = false;
    final p = g.position;
    if (p != null) {
      final local = box.globalToLocal(p);
      inside = (Offset.zero & box.size).contains(local);
    }
    final wasHover = _localHover;
    final wasPress = _localPress;
    _gazeHover = inside;
    final wantPress = g.pinched || g.pushDepth >= widget.pushThreshold;
    final pressEdge = wantPress && !_lastWantPress;
    _lastWantPress = wantPress;
    if (pressEdge && inside && !_gazePress) {
      // A pinch that starts while the cursor rests here. A pinch already held
      // and dragged onto the target does not press it.
      _gazePress = true;
      _beginPress();
    } else if (!wantPress && _gazePress) {
      _gazePress = false;
      _endPress(fire: inside);
    }
    _emit(wasHover, wasPress);
  }

  /// Callbacks follow this copy's own transitions (the mirrored state of the
  /// other eye never fires them); the registry is updated first so the
  /// mirror in the other eye and in this copy agree before the rebuild.
  void _emit(bool wasHover, bool wasPress) {
    if (!mounted) return;
    final nowHover = _localHover;
    final nowPress = _localPress;
    if (widget.hoverKey != null) {
      _registry?.set(widget.hoverKey!, HoverState(hovered: nowHover, pressed: nowPress, focused: false));
    }
    if (wasHover != nowHover) widget.onHoverChanged?.call(nowHover);
    if (wasPress != nowPress) widget.onPressChanged?.call(nowPress);
    if (wasHover != nowHover || wasPress != nowPress) setState(() {});
  }

  void _beginPress() {
    _longFired = false;
    _pressStart = null;
    if (widget.repeatOnHold != null || widget.onLongPress != null) {
      _repeat?.dispose();
      _repeat = Ticker(_tick)..start();
    }
  }

  void _tick(Duration elapsed) {
    _pressStart ??= elapsed;
    final held = elapsed - _pressStart!;
    if (!_longFired && held >= const Duration(milliseconds: 420)) {
      _longFired = true;
      widget.onLongPress?.call();
      _lastRepeat = held;
    }
    final r = widget.repeatOnHold;
    if (r != null && _longFired && held - _lastRepeat >= r) {
      _lastRepeat = held;
      widget.onTap?.call();
    }
  }

  void _endPress({required bool fire}) {
    final repeated = _longFired && widget.repeatOnHold != null;
    _repeat?.dispose();
    _repeat = null;
    if (fire && widget.enabled && !repeated) widget.onTap?.call();
  }

  void _pointerDown(PointerDownEvent e) {
    if (!widget.enabled) return;
    final wasHover = _localHover;
    final wasPress = _localPress;
    _pointerPress = true;
    _beginPress();
    _emit(wasHover, wasPress);
  }

  void _pointerUp(PointerUpEvent e) {
    if (!_pointerPress) return;
    final box = context.findRenderObject() as RenderBox;
    final inside = (Offset.zero & box.size).contains(box.globalToLocal(e.position));
    final wasHover = _localHover;
    final wasPress = _localPress;
    _pointerPress = false;
    _endPress(fire: inside);
    _emit(wasHover, wasPress);
  }

  void _pointerCancel(PointerCancelEvent e) {
    if (!_pointerPress) return;
    final wasHover = _localHover;
    final wasPress = _localPress;
    _pointerPress = false;
    _endPress(fire: false);
    _emit(wasHover, wasPress);
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final child = widget.builder?.call(context, state, widget.child) ?? widget.child!;
    return MouseRegion(
      cursor: widget.enabled ? widget.cursor : MouseCursor.defer,
      onEnter: (_) {
        final wasHover = _localHover;
        final wasPress = _localPress;
        _pointerHover = true;
        _emit(wasHover, wasPress);
      },
      onExit: (_) {
        final wasHover = _localHover;
        final wasPress = _localPress;
        _pointerHover = false;
        _emit(wasHover, wasPress);
      },
      child: Listener(
        behavior: widget.behavior,
        onPointerDown: _pointerDown,
        onPointerUp: _pointerUp,
        onPointerCancel: _pointerCancel,
        child: child,
      ),
    );
  }
}

/// Animates [HoverState] into smooth raise and press floats for painting.
///
/// Wrap a [GlassSurface] (or any painter) in this to get the visionOS feel:
/// hover brightens and lifts over 160 ms, press sinks in 90 ms and releases
/// with the theme spring.
class HoverAnimator extends StatefulWidget {
  const HoverAnimator({
    super.key,
    required this.state,
    required this.builder,
    this.hoverScale = 1.03,
    this.pressScale = 0.97,
  });

  final HoverState state;
  final Widget Function(BuildContext context, double raise, double press, double scale) builder;
  final double hoverScale;
  final double pressScale;

  @override
  State<HoverAnimator> createState() => _HoverAnimatorState();
}

class _HoverAnimatorState extends State<HoverAnimator> with TickerProviderStateMixin {
  late final AnimationController _raise = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 260),
  );
  late final AnimationController _press = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 90),
    reverseDuration: const Duration(milliseconds: 220),
  );

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(HoverAnimator old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.state.hovered || widget.state.pressed) {
      _raise.forward();
    } else {
      _raise.reverse();
    }
    if (widget.state.pressed) {
      _press.forward();
    } else {
      _press.reverse();
    }
  }

  @override
  void dispose() {
    _raise.dispose();
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final motion = GlassTheme.of(context).motion;
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[_raise, _press]),
      builder: (context, _) {
        final r = motion.curve.transform(_raise.value);
        final p = Curves.easeOutCubic.transform(_press.value);
        final scale = 1 + (widget.hoverScale - 1) * r + (widget.pressScale - 1) * p;
        return widget.builder(context, r, p, scale);
      },
    );
  }
}

/// A debug overlay that draws the gaze cursor as a soft dot.
class GazeCursor extends StatelessWidget {
  const GazeCursor({super.key, this.radius = 7});
  final double radius;

  @override
  Widget build(BuildContext context) {
    final g = GazeScope.maybeOf(context);
    if (g == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: g,
        builder: (context, _) => CustomPaint(
          painter: _CursorPainter(g.position, g.pinched, radius),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _CursorPainter extends CustomPainter {
  _CursorPainter(this.p, this.pinched, this.r);
  final Offset? p;
  final bool pinched;
  final double r;

  @override
  void paint(Canvas canvas, Size size) {
    if (p == null) return;
    final rr = pinched ? r * 0.7 : r;
    canvas.drawCircle(p!, rr + 4, Paint()..color = const Color(0x33000000));
    canvas.drawCircle(p!, rr, Paint()..color = const Color(0xE6FFFFFF));
  }

  @override
  bool shouldRepaint(_CursorPainter old) => old.p != p || old.pinched != pinched;
}
