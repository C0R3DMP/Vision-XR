import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../input/hover_target.dart';
import '../material/glass_surface.dart';
import '../theme/glass_spring.dart';
import '../theme/glass_theme.dart';
import '../widgets/glass_window.dart';
import 'keyboard_controller.dart';
import 'keyboard_layouts.dart';

/// A laid-out key.
class KeySlot {
  KeySlot(this.def, this.rect, this.row, this.index);
  final KeyDef def;
  final Rect rect;
  final int row;
  final int index;
}

/// The geometry of a keyboard page at one width. Everything scales with the plate width: at 592 pt wide the
/// keys are 44 pt circles at a 52 pt pitch.
class KeyboardMetrics {
  KeyboardMetrics(this.width, KeyboardPage page) {
    s = width / referenceWidth;
    final minMargin = 12 * s;
    unit = (52 * s).clamp(0.0, (width - 2 * minMargin) / page.maxUnits);
    final gapKey = unit * 0.846;
    // Never under the minimum target: tighten the gap before the keys.
    key = gapKey >= minKey ? gapKey : (unit - 4).clamp(0.0, minKey);
    gap = unit - key;
    strip = 44 * s;
    suggestionTop = 54 * s;
    suggestionHeight = 29 * s;
    firstRow = 117 * s;
    rowPitch = 52 * s;
    bottomPitch = 56 * s;
    rows = page.rows.length;
    final lastCentre = firstRow + rowPitch * (rows - 2) + bottomPitch;
    plateHeight = lastCentre + 22 * s + 23 * s;
    barExtent = GlassWindow.barExtent * s;
    radius = 44 * s;
  }

  static const double referenceWidth = 592;
  static const double minKey = 56;

  final double width;
  late final double s;
  late final double unit;
  late final double key;
  late final double gap;
  late final double strip;
  late final double suggestionTop;
  late final double suggestionHeight;
  late final double firstRow;
  late final double rowPitch;
  late final double bottomPitch;
  late final int rows;
  late final double plateHeight;
  late final double barExtent;
  late final double radius;

  double get totalHeight => plateHeight + barExtent;

  double rowCentre(int r) => r == rows - 1 ? firstRow + rowPitch * (r - 1) + bottomPitch : firstRow + rowPitch * r;
}

/// The floating visionOS keyboard, typed with the hands.
///
/// One CustomPainter paints every key, so a hover or a press repaints one
/// layer and never rebuilds key widgets. Hover comes from the gaze cursor
/// ([GazeScope]) or a mouse; a press is a pinch that starts on a key, a
/// push-through deeper than the threshold, or a pointer down. The visual
/// state (page, shift, hover, press, the typed preview) lives in the
/// [GlassKeyboardController], so the two eye copies paint the same thing.
///
/// The keyboard shows itself when the controller has a target and hides with
/// a spring when it loses it. The host positions the widget, normally centred
/// below the focused window. The widget is the plate plus its own window
/// bar beneath; [KeyboardMetrics] gives the sizes.
class GlassKeyboard extends StatefulWidget {
  const GlassKeyboard({
    super.key,
    this.controller,
    this.width = 760,
    this.keyHeight = 56,
    this.sound = true,
    this.alwaysVisible = false,
    this.initialLanguage,
  });

  /// Explicit controller; otherwise the nearest [GlassKeyboardScope].
  final GlassKeyboardController? controller;
  final double width;

  /// Kept for the hosts; the key size follows the width (44 pt of a 52 pt
  /// pitch at the 592 pt reference width).
  final double keyHeight;

  /// Play the system click on each key.
  final bool sound;

  /// For demos and screenshots: show without a target.
  final bool alwaysVisible;
  final String? initialLanguage;

  /// Total height (plate and bar) for a page of [rows] rows at the default
  /// width; [keyHeight] is ignored.
  static double heightFor(int rows, double keyHeight, {double width = 760}) =>
      KeyboardMetrics(width, KeyboardPage(List<List<KeyDef>>.filled(rows, const <KeyDef>[KeyDef('a')]))).totalHeight;

  /// Lays out [page] in a keyboard of [width], for tests and hosts that need
  /// the key rectangles.
  static List<KeySlot> layoutSlots(KeyboardPage page, double width, double keyHeight) {
    final m = KeyboardMetrics(width, page);
    final slots = <KeySlot>[];
    var index = 0;
    for (var r = 0; r < page.rows.length; r++) {
      final row = page.rows[r];
      final units = row.fold<double>(0, (s, k) => s + k.width);
      final rowWidth = units * m.unit - m.gap;
      var x = (width - rowWidth) / 2;
      final cy = m.rowCentre(r);
      for (final k in row) {
        final w = k.width * m.unit - m.gap;
        if (!k.isGap) {
          slots.add(KeySlot(k, Rect.fromLTWH(x, cy - m.key / 2, w, m.key), r, index++));
        }
        x += k.width * m.unit;
      }
    }
    return slots;
  }

  @override
  State<GlassKeyboard> createState() => _GlassKeyboardState();
}

class _GlassKeyboardState extends State<GlassKeyboard> with TickerProviderStateMixin {
  GlassKeyboardController? _bound;
  GlassKeyboardController? _own;
  GazeController? _gaze;
  late final AnimationController _show = AnimationController.unbounded(vsync: this);
  late final AnimationController _press = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 70),
    reverseDuration: const Duration(milliseconds: 200),
  );
  SpringDescription _spring = const SpringDescription(mass: 1, stiffness: 420, damping: 36);

  Duration? _lastShiftTap;
  Ticker? _repeat;
  Duration _repeatStart = Duration.zero;
  Duration _lastRepeat = Duration.zero;
  bool _lastWantPress = false;
  bool _gazePressing = false;
  bool _pointerDown = false;
  int? _seenPressed;
  bool? _seenVisible;
  List<KeySlot> _slots = const <KeySlot>[];
  KeyboardMetrics? _metrics;
  double _lastWidth = 0;
  KeyboardLayout? _lastLayout;
  bool? _lastSymbols;

  GlassKeyboardController get _controller => _bound ?? (_own ??= GlassKeyboardController());
  KeyboardVisual get _v => _controller.visual;
  KeyboardLayout get _layout =>
      keyboardLayouts[_v.language ?? _controller.language] ?? keyboardLayouts[widget.initialLanguage ?? 'en'] ?? englishLayout;
  KeyboardPage get _page => _v.symbols ? _layout.symbols : _layout.letters;
  bool get _visible => widget.alwaysVisible || _controller.visible;
  bool get _secure => _controller.target?.secure ?? false;

  @override
  void initState() {
    super.initState();
    _show.value = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _seenVisible = _visible;
      if (_visible) GlassSpring.animateTo(_show, 1, _spring);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final c = widget.controller ?? GlassKeyboardScope.maybeOf(context);
    if (c != _bound) {
      _controller.removeListener(_onController);
      _bound = c;
      if (widget.initialLanguage != null && _controller.visual.language == null) {
        _controller.visual.language = widget.initialLanguage;
      }
      _controller.addListener(_onController);
    }
    final g = GazeScope.maybeOf(context);
    if (g != _gaze) {
      _gaze?.removeListener(_onGaze);
      _gaze = g;
      _gaze?.addListener(_onGaze);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onController);
    _gaze?.removeListener(_onGaze);
    _repeat?.dispose();
    _show.dispose();
    _press.dispose();
    _own?.dispose();
    super.dispose();
  }

  void _onController() {
    if (!mounted) return;
    final c = _controller;
    if (c.target?.language != null && c.language != _v.language) _v.language = c.language;
    if (_seenVisible != _visible) {
      _seenVisible = _visible;
      GlassSpring.animateTo(_show, _visible ? 1 : 0, _spring);
    }
    if (!_visible && (_v.pressed != null || _v.symbols || _v.shift != KeyboardShift.off)) {
      _v.reset();
    }
    // The press animation follows the shared state, in every copy.
    if (_v.pressed != _seenPressed) {
      _seenPressed = _v.pressed;
      if (_v.pressed != null) {
        _press.forward(from: 0);
      } else {
        _press.reverse();
      }
    }
    setState(() {});
  }

  // Layout -------------------------------------------------------------

  void _ensureLayout() {
    if (widget.width == _lastWidth && _lastLayout == _layout && _lastSymbols == _v.symbols) return;
    _lastWidth = widget.width;
    _lastLayout = _layout;
    _lastSymbols = _v.symbols;
    _metrics = KeyboardMetrics(widget.width, _page);
    _slots = GlassKeyboard.layoutSlots(_page, widget.width, widget.keyHeight);
  }

  int? _hit(Offset local) {
    final m = _metrics!;
    for (final s in _slots) {
      if (s.rect.inflate(m.gap / 2).contains(local)) return s.index;
    }
    return null;
  }

  // Input --------------------------------------------------------------

  void _setHover(int? hit) {
    if (_v.hovered == hit) return;
    _v.hovered = hit;
    _controller.touch();
  }

  void _onGaze() {
    if (!_visible) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final g = _gaze!;
    int? hit;
    if (g.position != null) {
      final local = box.globalToLocal(g.position!);
      if ((Offset.zero & box.size).contains(local)) hit = _hit(local);
    }
    final wantPress = g.pinched || g.pushDepth >= 0.6;
    final edge = wantPress && !_lastWantPress;
    _lastWantPress = wantPress;
    _setHover(hit);
    if (edge && !_gazePressing && hit != null) {
      _gazePressing = true;
      _down(hit);
    } else if (!wantPress && _gazePressing) {
      _gazePressing = false;
      _up();
    }
  }

  void _pointer(PointerEvent e) {
    final box = context.findRenderObject() as RenderBox;
    final local = box.globalToLocal(e.position);
    final hit = _hit(local);
    if (e is PointerHoverEvent || e is PointerMoveEvent) _setHover(hit);
    if (e is PointerDownEvent && hit != null) {
      _pointerDown = true;
      _down(hit);
    } else if ((e is PointerUpEvent || e is PointerCancelEvent) && _pointerDown) {
      _pointerDown = false;
      _up();
    }
  }

  void _down(int index) {
    final slot = _slots[index];
    _v.pressed = index;
    if (slot.def.isChar && !_secure) {
      _v.previewKey = index;
      _v.previewText = _labelFor(slot.def);
    } else {
      _v.previewKey = null;
      _v.previewText = null;
    }
    if (widget.sound) SystemSound.play(SystemSoundType.click);
    _fire(slot);
    _controller.touch();
    if (slot.def.role == KeyRole.backspace) {
      _repeat?.dispose();
      _repeatStart = Duration.zero;
      _lastRepeat = Duration.zero;
      _repeat = Ticker((t) {
        if (_repeatStart == Duration.zero) _repeatStart = t;
        final held = t - _repeatStart;
        if (held > const Duration(milliseconds: 420) && t - _lastRepeat > const Duration(milliseconds: 55)) {
          _lastRepeat = t;
          _backspace();
        }
      })..start();
    }
  }

  void _up() {
    _repeat?.dispose();
    _repeat = null;
    _v.pressed = null;
    _controller.touch();
  }

  String get _targetId => _controller.target?.id ?? 'demo';

  String _labelFor(KeyDef k) {
    if (!k.isChar) return '';
    final shifted = _v.shift != KeyboardShift.off;
    return shifted && k.shifted != null ? k.shifted! : k.base;
  }

  void _record(String text) {
    if (_secure) return;
    _v.typed = (_v.typed + text);
    if (_v.typed.length > 80) _v.typed = _v.typed.substring(_v.typed.length - 80);
  }

  void _backspace() {
    _controller.dispatch(GlassKeyEvent.control(_targetId, GlassControlKey.backspace));
    if (!_secure && _v.typed.isNotEmpty) {
      final chars = _v.typed.characters;
      _v.typed = chars.skipLast(1).toString();
    }
    _controller.touch();
  }

  void _fire(KeySlot slot) {
    final k = slot.def;
    final c = _controller;
    switch (k.role) {
      case KeyRole.char:
        final t = _labelFor(k);
        c.dispatch(GlassKeyEvent.text(_targetId, t));
        _record(t);
        if (_v.shift == KeyboardShift.once) _v.shift = KeyboardShift.off;
      case KeyRole.shift:
        final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
        final doubleTap = _lastShiftTap != null && now - _lastShiftTap! < const Duration(milliseconds: 380);
        _lastShiftTap = now;
        _v.shift = switch (_v.shift) {
          KeyboardShift.off => KeyboardShift.once,
          KeyboardShift.once => doubleTap ? KeyboardShift.locked : KeyboardShift.off,
          KeyboardShift.locked => KeyboardShift.off,
        };
      case KeyRole.backspace:
        _backspace();
      case KeyRole.enter:
        c.dispatch(GlassKeyEvent.control(_targetId, GlassControlKey.enter));
        _v.typed = '';
      case KeyRole.space:
        c.dispatch(GlassKeyEvent.control(_targetId, GlassControlKey.space));
        _record(' ');
      case KeyRole.symbols:
        _v.symbols = true;
        _v.shift = KeyboardShift.off;
      case KeyRole.letters:
        _v.symbols = false;
        _v.shift = KeyboardShift.off;
      case KeyRole.language:
        final codes = keyboardLayouts.keys.toList();
        final i = codes.indexOf(_layout.code);
        final next = codes[(i + 1) % codes.length];
        _v.language = next;
        _v.symbols = false;
        _v.shift = KeyboardShift.off;
        c.language = next;
      case KeyRole.dismiss:
        c.dispatch(GlassKeyEvent.control(_targetId, GlassControlKey.dismiss));
      case KeyRole.left:
        c.dispatch(GlassKeyEvent.control(_targetId, GlassControlKey.left));
      case KeyRole.right:
        c.dispatch(GlassKeyEvent.control(_targetId, GlassControlKey.right));
    }
  }

  // Build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    _spring = theme.motion.spring;
    _ensureLayout();
    final m = _metrics!;
    final size = Size(widget.width, m.totalHeight);

    final board = Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _pointer,
      onPointerMove: _pointer,
      onPointerUp: _pointer,
      onPointerCancel: _pointer,
      onPointerHover: _pointer,
      child: MouseRegion(
        onExit: (_) => _setHover(null),
        child: SizedBox.fromSize(
          size: size,
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              Positioned(
                left: 0,
                top: 0,
                width: widget.width,
                height: m.plateHeight,
                child: GlassSurface(
                  shape: GlassShape.continuous(m.radius),
                  elevation: 1,
                  // The plate is the glass darkened (black 30%; the strip
                  // and the dark keys darken it further).
                  tint: const Color(0x4D000000),
                  child: AnimatedBuilder(
                    animation: _press,
                    builder: (context, _) => CustomPaint(
                      painter: _KeyboardPainter(
                        theme: theme,
                        metrics: m,
                        slots: _slots,
                        layout: _layout,
                        symbols: _v.symbols,
                        shift: _v.shift,
                        hovered: _v.hovered,
                        pressed: _v.pressed,
                        press: _press.value,
                        typed: _secure ? '' : _v.typed,
                        secure: _secure,
                      ),
                    ),
                  ),
                ),
              ),
              // The keyboard's own window bar: the grab pill, centred.
              Positioned(
                left: (widget.width - GlassWindow.pillWidth * m.s) / 2,
                top: m.plateHeight + (GlassWindow.barHeight - GlassWindow.pillHeight) / 2 * m.s,
                child: Container(
                  width: GlassWindow.pillWidth * m.s,
                  height: GlassWindow.pillHeight * m.s,
                  decoration: BoxDecoration(
                    color: theme.palette.bar,
                    borderRadius: BorderRadius.circular(GlassWindow.pillHeight * m.s),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return AnimatedBuilder(
      animation: _show,
      builder: (context, child) {
        final t = _show.value.clamp(0.0, 1.0);
        if (t <= 0.001) return SizedBox.fromSize(size: size);
        return Opacity(
          opacity: t,
          child: Transform(
            alignment: Alignment.topCenter,
            transform: Matrix4.identity()
              ..translateByDouble(0, (1 - t) * 40, 0, 1)
              ..scaleByDouble(0.96 + 0.04 * t, 0.96 + 0.04 * t, 1, 1),
            child: child,
          ),
        );
      },
      child: board,
    );
  }
}

class _KeyboardPainter extends CustomPainter {
  _KeyboardPainter({
    required this.theme,
    required this.metrics,
    required this.slots,
    required this.layout,
    required this.symbols,
    required this.shift,
    required this.hovered,
    required this.pressed,
    required this.press,
    required this.typed,
    required this.secure,
  });

  final GlassThemeData theme;
  final KeyboardMetrics metrics;
  final List<KeySlot> slots;
  final KeyboardLayout layout;
  final bool symbols;
  final KeyboardShift shift;
  final int? hovered;
  final int? pressed;
  final double press;
  final String typed;
  final bool secure;

  /// Laid-out labels, keyed by text and style (no animated values in the key).
  static final Map<String, TextPainter> _cache = <String, TextPainter>{};

  TextPainter _text(String s, TextStyle style, {String? family}) {
    final key = '${style.fontSize}|${style.fontWeight}|${style.color?.toARGB32()}|$family|$s';
    return _cache.putIfAbsent(key, () {
      if (_cache.length > 600) _cache.clear();
      return TextPainter(
        text: TextSpan(text: s, style: family != null ? style.copyWith(fontFamily: family) : style),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout();
    });
  }

  @override
  void paint(Canvas canvas, Size size) {
    final p = theme.palette;
    final m = metrics;
    final s = m.s;
    final white = p.text;
    final shiftOn = shift != KeyboardShift.off;

    // The preview strip: thick dark, rounded with the plate at the top.
    final stripRect = Rect.fromLTWH(0, 0, size.width, m.strip);
    // The strip follows the plate's continuous top corners.
    canvas.save();
    canvas.clipRect(stripRect);
    canvas.drawPath(GlassShape.continuous(m.radius).path(Offset.zero & size), Paint()..color = const Color(0x73000000));
    canvas.restore();
    // Mic and globe circles at the ends of the strip.
    final micR = 16.5 * s;
    final micC = Offset(16 * s + micR, m.strip / 2);
    canvas.drawCircle(micC, micR, Paint()..color = p.thin.withValues(alpha: 0.1));
    GlassIconPainter.paintIn(canvas, Rect.fromCircle(center: micC, radius: 8 * s), GlassIcons.mic, white);
    final globeC = Offset(size.width - 16 * s - micR, m.strip / 2);
    canvas.drawCircle(globeC, micR, Paint()..color = p.thin.withValues(alpha: 0.1));
    GlassIconPainter.paintIn(canvas, Rect.fromCircle(center: globeC, radius: 8 * s), GlassIcons.globe, white);
    // The preview text, or the placeholder.
    final previewStyle = theme.typography.subheadline.copyWith(fontSize: 15 * s * GlassTypography.sizeScale, letterSpacing: GlassTypography.trackingFor(15) * s, color: typed.isEmpty ? p.textTertiary : white);
    final preview = secure ? 'Secure' : (typed.isEmpty ? 'Text preview' : typed);
    final tp = _text(preview, previewStyle, family: layout.rtl ? layout.fontFamily : null);
    final maxW = size.width - 2 * (16 * s + 2 * micR + 12 * s);
    canvas.save();
    canvas.clipRect(Rect.fromCenter(center: stripRect.center, width: maxW, height: m.strip));
    // Starts right after the mic (guide_notes_keyboard.png: 26 px after the
    // mic circle), or before the globe for a right-to-left layout; once it
    // is wider than the strip the end stays visible, like the caret end of
    // a text field.
    final left = stripRect.center.dx - maxW / 2;
    final right = stripRect.center.dx + maxW / 2;
    final tx = tp.width <= maxW
        ? (layout.rtl ? right - tp.width : left)
        : (layout.rtl ? left : right - tp.width - 2 * s);
    tp.paint(canvas, Offset(tx, stripRect.center.dy - tp.height / 2));
    if (typed.isNotEmpty) {
      canvas.drawRect(Rect.fromLTWH(tx + tp.width + 1, stripRect.center.dy - 9 * s, 1.5 * s, 18 * s), Paint()..color = white);
    }
    canvas.restore();

    // Suggestions: three capsules; the first holds the current word in quotes.
    final sugW = 155 * s;
    final sugGap = 14 * s;
    final sugLeft = (size.width - 3 * sugW - 2 * sugGap) / 2;
    final word = typed.isEmpty ? '' : typed.split(' ').last;
    for (var i = 0; i < 3; i++) {
      final r = Rect.fromLTWH(sugLeft + i * (sugW + sugGap), m.suggestionTop, sugW, m.suggestionHeight);
      canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(m.suggestionHeight / 2)), Paint()..color = p.keyFill);
      if (i == 0 && word.isNotEmpty) {
        final lp = _text('“$word”', theme.typography.footnote.copyWith(fontSize: 13 * s * GlassTypography.sizeScale, letterSpacing: GlassTypography.trackingFor(13) * s, color: white.withValues(alpha: 0.85)), family: layout.rtl ? layout.fontFamily : null);
        lp.paint(canvas, r.center - Offset(lp.width / 2, lp.height / 2));
      }
    }

    // The keys.
    final keyStyle = theme.typography.key.copyWith(fontSize: 22 * s * GlassTypography.sizeScale, letterSpacing: GlassTypography.keyTracking * 22 * s * GlassTypography.sizeScale, color: white);
    final smallStyle = theme.typography.keySmall.copyWith(fontSize: 17 * s * GlassTypography.sizeScale, letterSpacing: GlassTypography.keyTracking * 17 * s * GlassTypography.sizeScale, color: white);
    for (final slot in slots) {
      final k = slot.def;
      final isHover = slot.index == hovered;
      final isPressed = slot.index == pressed;
      final dark = !k.isChar && k.role != KeyRole.space;
      var rect = slot.rect;
      if (isPressed) rect = rect.inflate(2 * s * press);
      final rr = RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2));

      var fill = dark ? p.keyFillSpecial : p.keyFill;
      if (k.role == KeyRole.shift && shiftOn) fill = p.thinHover;
      // hig_keyboard frame 1: over a lum 75 plate the keys read 104 (white
      // 16%), the hovered key 140 (white 36%, even across the key, the plate
      // beside it only +2.5); frame 4: a pressed key 210 to 220 (white 80%).
      if (isHover) fill = const Color(0x5CFFFFFF);
      final pressedFill = Color.lerp(fill, const Color(0xCCFFFFFF), press)!;
      if (isHover && !isPressed) {
        canvas.drawRRect(
          rr.inflate(2 * s),
          Paint()
            ..color = const Color(0x0DFFFFFF)
            ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 3 * s),
        );
      }
      // Each key stands a little off the plate and casts a soft shadow
      // below it (hig_keyboard_poster.png).
      // Clipped out of the key itself, whose fill is translucent.
      canvas.save();
      canvas.clipPath(Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rr.outerRect.inflate(12 * s))
        ..addRRect(rr));
      canvas.drawRRect(
        rr.shift(Offset(0, 2.5 * s)),
        Paint()
          ..color = const Color(0x33000000)
          ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 3 * s),
      );
      canvas.restore();
      canvas.drawRRect(rr, Paint()..color = isPressed ? pressedFill : fill);
      // The rim: a light arc along the top.
      canvas.drawRRect(
        rr.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, <Color>[
            p.rimTop.withValues(alpha: p.rimTop.a * (isHover ? 0.6 : 0.3)),
            const Color(0x00FFFFFF),
          ], const <double>[0, 0.6]),
      );

      final labelColor = isPressed ? Color.lerp(white, p.onSelected, press)! : white;
      if (k.isChar) {
        final label = shiftOn && k.shifted != null ? k.shifted! : k.base;
        final tp = _text(label, keyStyle.copyWith(color: labelColor), family: layout.fontFamily);
        tp.paint(canvas, rect.center - Offset(tp.width / 2, tp.height / 2));
        if (k.hint != null && !shiftOn) {
          final hp = _text(k.hint!, smallStyle.copyWith(fontSize: 11 * s, color: p.textTertiary), family: layout.fontFamily);
          hp.paint(canvas, Offset(rect.right - hp.width - 7 * s, rect.top + 5 * s));
        }
      } else {
        _paintSpecial(canvas, rect, k, labelColor, smallStyle);
      }
    }
  }

  void _paintSpecial(Canvas canvas, Rect rect, KeyDef k, Color color, TextStyle smallStyle) {
    final s = metrics.s;
    final iconSize = 20 * s;
    final iconRect = Rect.fromCenter(center: rect.center, width: iconSize, height: iconSize);
    void label(String t, {Color? c}) {
      final tp = _text(t, smallStyle.copyWith(color: c ?? color), family: layout.fontFamily);
      tp.paint(canvas, rect.center - Offset(tp.width / 2, tp.height / 2));
    }

    switch (k.role) {
      case KeyRole.shift:
        final icon = shift == KeyboardShift.off ? GlassIcons.shift : GlassIcons.shiftLock;
        GlassIconPainter.paintIn(canvas, iconRect, icon, color);
      case KeyRole.backspace:
        GlassIconPainter.paintIn(canvas, iconRect, GlassIcons.backspace, color);
      case KeyRole.enter:
        label(layout.enterLabel);
      case KeyRole.space:
        label(layout.spaceLabel, c: color.withValues(alpha: color.a * 0.85));
      case KeyRole.symbols:
        label(layout.symbolsLabel);
      case KeyRole.letters:
        label(layout.lettersLabel);
      case KeyRole.language:
        GlassIconPainter.paintIn(canvas, iconRect.inflate(1 * s), GlassIcons.globe, color);
      case KeyRole.dismiss:
        GlassIconPainter.paintIn(canvas, iconRect, GlassIcons.chevronDown, color);
      case KeyRole.left:
        GlassIconPainter.paintIn(canvas, iconRect, GlassIcons.chevronLeft, color);
      case KeyRole.right:
        GlassIconPainter.paintIn(canvas, iconRect, GlassIcons.chevronRight, color);
      case KeyRole.char:
        break;
    }
  }

  @override
  bool shouldRepaint(_KeyboardPainter old) =>
      old.slots != slots ||
      old.hovered != hovered ||
      old.pressed != pressed ||
      old.press != press ||
      old.shift != shift ||
      old.symbols != symbols ||
      old.layout != layout ||
      old.typed != typed ||
      old.theme != theme ||
      old.metrics != metrics ||
      old.secure != secure;
}
