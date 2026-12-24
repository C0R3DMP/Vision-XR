import 'dart:async';

import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../input/hover_target.dart';
import '../material/glass_surface.dart';
import '../theme/glass_theme.dart';

/// What the assistant is doing, shown on the control bar.
enum OrionState { off, idle, listening, thinking, speaking }

extension OrionStateLabel on OrionState {
  String get label => switch (this) {
        OrionState.off => 'Orion off',
        OrionState.idle => 'Orion',
        OrionState.listening => 'Listening',
        OrionState.thinking => 'Thinking',
        OrionState.speaking => 'Speaking',
      };
}

/// The head-locked control at the top of the view: at rest the small glass button visionOS shows when the
/// wearer looks up (a 44 x 28 capsule with a down chevron); when the gaze
/// rests on it, or when [expanded] is set, it opens into the status
/// capsule: time, Wi-Fi, battery, a divider and the Orion mark with its
/// state. Pressing the mark opens the assistant.
class ControlBar extends StatefulWidget {
  const ControlBar({
    super.key,
    this.batteryLevel,
    this.charging = false,
    this.orionState = OrionState.idle,
    this.showAssistant = true,
    this.onOrionTap,
    this.showWifi = true,
    this.now,
    this.compact = false,
    this.expanded,
    this.orionHoverKey,
    this.hoverRegistry,
  });

  /// The Orion mark's hover and press mirrored under this key in
  /// [hoverRegistry] (a second copy of the bar shows the same state).
  final Object? orionHoverKey;
  final HoverRegistry? hoverRegistry;

  /// 0..100, null hides the battery.
  final int? batteryLevel;
  final bool charging;
  final OrionState orionState;
  final bool showAssistant;
  final VoidCallback? onOrionTap;
  final bool showWifi;

  /// Fixed clock for screenshots; live when null.
  final DateTime? now;

  /// No state label next to the mark.
  final bool compact;

  /// Forces the open or the resting look; null opens while hovered or while
  /// the assistant is active.
  final bool? expanded;

  @override
  State<ControlBar> createState() => _ControlBarState();
}

class _ControlBarState extends State<ControlBar> with SingleTickerProviderStateMixin {
  Timer? _timer;
  late DateTime _now = widget.now ?? DateTime.now();
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));
  bool _hover = false;

  @override
  void initState() {
    super.initState();
    if (widget.now == null) {
      _timer = Timer.periodic(const Duration(seconds: 20), (_) {
        final n = DateTime.now();
        if (n.minute != _now.minute) setState(() => _now = n);
      });
    }
    _syncPulse();
  }

  @override
  void didUpdateWidget(ControlBar old) {
    super.didUpdateWidget(old);
    if (widget.now != null) _now = widget.now!;
    if (old.orionState != widget.orionState) _syncPulse();
  }

  bool get _active =>
      widget.orionState == OrionState.listening || widget.orionState == OrionState.thinking || widget.orionState == OrionState.speaking;

  void _syncPulse() {
    if (_active) {
      _pulse.repeat(reverse: true);
    } else {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  String get _time {
    final h = _now.hour % 12 == 0 ? 12 : _now.hour % 12;
    final m = _now.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    final open = widget.expanded ?? (_hover || _active);
    return HoverTarget(
      cursor: SystemMouseCursors.basic,
      behavior: HitTestBehavior.deferToChild,
      onHoverChanged: (h) => setState(() => _hover = h),
      onTap: open ? null : () => setState(() => _hover = true),
      enabled: true,
      builder: (context, state, _) => AnimatedSize(
        duration: theme.motion.medium,
        curve: theme.motion.curve,
        alignment: Alignment.topCenter,
        child: open ? _openBar(theme, p) : _restButton(theme, p),
      ),
    );
  }

  /// The look-up button: 44 x 28, a chevron.
  Widget _restButton(GlassThemeData theme, GlassPalette p) => GlassSurface(
        shape: const GlassShape.capsule(),
        elevation: 0.35,
        child: SizedBox(
          width: 44,
          height: 28,
          child: Center(child: GlassIcon(GlassIcons.chevronDown, size: 14, color: p.text, strokeWidth: 2)),
        ),
      );

  Widget _openBar(GlassThemeData theme, GlassPalette p) {
    final stateColor = switch (widget.orionState) {
      OrionState.off => p.textTertiary,
      OrionState.idle => p.textSecondary,
      _ => p.text,
    };
    return GlassSurface(
      shape: const GlassShape.capsule(),
      elevation: 0.6,
      padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
      child: SizedBox(
        height: 44,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(_time, style: theme.typography.headline),
            const SizedBox(width: 12),
            if (widget.showWifi) ...<Widget>[
              GlassIcon(GlassIcons.wifi, size: 17, color: p.text),
              const SizedBox(width: 10),
            ],
            if (widget.batteryLevel != null) ...<Widget>[
              _Battery(level: widget.batteryLevel!, charging: widget.charging, color: p.text),
              if (!widget.compact) ...<Widget>[
                const SizedBox(width: 6),
                Text('${widget.batteryLevel}%', style: theme.typography.subheadline),
              ],
              const SizedBox(width: 12),
            ],
            if (widget.showAssistant) ...<Widget>[
              Container(width: 1, height: 20, color: p.divider),
              const SizedBox(width: 4),
              HoverTarget(
                onTap: widget.onOrionTap,
                enabled: widget.onOrionTap != null,
                hoverKey: widget.orionHoverKey,
                registry: widget.hoverRegistry,
                builder: (context, state, _) => HoverAnimator(
                  state: state,
                  hoverScale: 1,
                  pressScale: 0.92,
                  builder: (context, raise, press, scale) => Transform.scale(
                    scale: scale,
                    child: GlassSurface(
                      shape: const GlassShape.capsule(),
                      material: GlassMaterial.borderless,
                      raise: raise,
                      press: press,
                      repaintBoundary: false,
                      backdrop: GlassBackdropMode.tintOnly,
                      padding: const EdgeInsets.fromLTRB(8, 0, 12, 0),
                      child: SizedBox(
                        height: 36,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            AnimatedBuilder(
                              animation: _pulse,
                              builder: (context, _) => SizedBox(
                                width: 22,
                                height: 22,
                                child: CustomPaint(
                                  painter: OrionMarkPainter(
                                    glow: widget.orionState != OrionState.off,
                                    color: widget.orionState == OrionState.off ? p.textTertiary : p.text,
                                    pulse: Curves.easeInOut.transform(_pulse.value),
                                  ),
                                ),
                              ),
                            ),
                            if (!widget.compact) ...<Widget>[
                              const SizedBox(width: 6),
                              Text(widget.orionState.label, style: theme.typography.subheadline.copyWith(color: stateColor)),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Battery extends StatelessWidget {
  const _Battery({required this.level, required this.charging, required this.color});
  final int level;
  final bool charging;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 27,
        height: 13,
        child: CustomPaint(painter: _BatteryPainter(level / 100, charging, color)),
      );
}

class _BatteryPainter extends CustomPainter {
  _BatteryPainter(this.level, this.charging, this.color);
  final double level;
  final bool charging;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final body = Rect.fromLTWH(0, 0, size.width - 3, size.height);
    canvas.drawRRect(
      RRect.fromRectAndRadius(body.deflate(0.75), const Radius.circular(3.5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = color.withValues(alpha: 0.4),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(size.width - 2.5, size.height * 0.3, 2.5, size.height * 0.4), const Radius.circular(1)),
      Paint()..color = color.withValues(alpha: 0.4),
    );
    final fillColor = charging
        ? const Color(0xFF34C759)
        : level <= 0.2
            ? const Color(0xFFFF453A)
            : color;
    final inner = body.deflate(3);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(inner.left, inner.top, inner.width * level.clamp(0.04, 1), inner.height), const Radius.circular(1.5)),
      Paint()..color = fillColor,
    );
  }

  @override
  bool shouldRepaint(_BatteryPainter old) => old.level != level || old.charging != charging || old.color != color;
}
