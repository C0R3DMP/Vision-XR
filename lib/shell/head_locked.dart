import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/widgets.dart';
import 'package:orion_glass/orion_glass.dart';

import '../core/window_manager.dart';
import 'scene.dart';

/// The head-locked controls of one eye: the status capsule at the top (the
/// Orion mark opens the assistant) and the toolbar ornament at the bottom
/// (home, push to talk, recenter, keyboard, settings). Both are drawn over
/// the windows. In the left eye they take pointers and register their boxes
/// in [RegionRegistry.headLocked], so the hand rays reach them before any
/// window behind; the right eye's copy ignores pointers.
///
/// The left eye is assumed at the screen's origin (the shell draws it at
/// 0, 0), so a control's global box is its left eye box.
///
/// In the headset ([scene] given, stereo) both are sized and placed in
/// angles, not px: [SceneGeometry.uiPxPerPt] per point (0.04 degrees, so the
/// 68 pt toolbar is 2.7 degrees tall), centred on each eye's lens axis at the
/// HUD plane's depth, the top bar's upper edge [topPitchDeg] above straight
/// ahead and the toolbar's lower edge [bottomPitchDeg] below it (the edges
/// of a comfortable 36 degree region), or higher when the camera image ends
/// sooner ([toolbarBottom]).
class HeadLockedBars extends StatefulWidget {
  const HeadLockedBars({
    super.key,
    required this.isLeft,
    required this.eyeSize,
    required this.orionState,
    this.assistantControls = true,
    this.registry,
    this.onOrionTap,
    this.onHome,
    this.ptt = false,
    this.onPttDown,
    this.onPttUp,
    this.onRecenter,
    this.keyboardShown = false,
    this.onDismissKeyboard,
    this.onMore,
    this.toolbarBottom = 14,
    this.scene,
    this.now,
    this.topTrailing,
    this.anchors,
    this.topKey,
    this.toolKey,
    this.hoverRegistry,
  });

  /// Places the two groups by these anchors instead of [scene] (the record
  /// HUD strip, lib/record/record_hud.dart): its scale and the top bar's
  /// upper centre and the toolbar's lower centre, px.
  final HeadLockedAnchors? anchors;

  /// The top bar's and the toolbar's keys (their boxes), when I
  /// measures them; else the bars keep their own.
  final GlobalKey? topKey;
  final GlobalKey? toolKey;

  /// The controls' hover and press mirrored through this registry (keys
  /// `toolbar/<name>` and `controlbar/orion`): the left eye publishes, the
  /// recording's copy shows the same glow and press. The right eye passes
  /// none and keeps its own look.
  final HoverRegistry? hoverRegistry;

  /// Shown to the right of the top control bar, in its row (the screen
  /// recording's indicator, lib/record).
  final Widget? topTrailing;

  /// The control bar's clock (null: the real time; the goldens fix it).
  final DateTime? now;

  /// The eye geometry for the angular layout; null keeps the px layout.
  final SceneGeometry? scene;

  /// The top bar's upper edge and the toolbar's lower edge, degrees from
  /// straight ahead.
  static const double topPitchDeg = 18;
  static const double bottomPitchDeg = -18;

  /// The toolbar's distance from the bottom of the eye, px. The shell raises
  /// it so the whole toolbar lies inside the camera image with a margin
  /// ([toolbarBottomFor]): the hand that presses it must be seen.
  final double toolbarBottom;

  /// The toolbar's bottom offset that keeps its lower edge at [maxCameraY]
  /// of the camera image drawn in [cameraRect] (an eye px rect), at least
  /// the design's 14 px.
  static double toolbarBottomFor(Size eye, Rect cameraRect, {double maxCameraY = 0.86}) {
    final limit = cameraRect.top + maxCameraY * cameraRect.height;
    return (eye.height - limit).clamp(14.0, eye.height / 2).toDouble();
  }

  /// In the angular layout: the toolbar's lower edge, centred on the eye's
  /// lens axis at the HUD plane, eye px ([bottomPitchDeg] below straight
  /// ahead, or higher where the camera image ends: [toolbarBottom]).
  static Offset toolbarLowerCentre(SceneGeometry scene, bool isLeft, Size eye, double toolbarBottom) {
    final low = scene.headLocked(isLeft, 0, bottomPitchDeg);
    final limit = eye.height - toolbarBottom;
    return Offset(low.dx, low.dy < limit ? low.dy : limit);
  }

  /// The angular layout of the head-locked controls in the left eye, for the
  /// log (tag viewer): each box's edges in degrees from straight ahead, the
  /// camera image's top and bottom (the hands are tracked inside it), and
  /// whether every pressable control lies inside it.
  static Map<String, Object> layoutReport(SceneGeometry scene, Size eye, {double hudYawDeg = -30, double hudPitchDeg = 14, double hudWidthPt = 150}) {
    double r1(double v) => (v * 10).roundToDouble() / 10;
    final cam = scene.cameraRect(true);
    final (_, camTop) = scene.headLockedAngle(cam.topLeft);
    final (_, camBottom) = scene.headLockedAngle(cam.bottomLeft);
    final (camLeft, _) = scene.headLockedAngle(cam.centerLeft);
    final (camRight, _) = scene.headLockedAngle(cam.centerRight);
    final k = scene.uiPxPerPt;
    final toolbarBottom = toolbarBottomFor(eye, cam);
    final low = toolbarLowerCentre(scene, true, eye, toolbarBottom);
    final (_, toolLow) = scene.headLockedAngle(low);
    final (_, toolHigh) = scene.headLockedAngle(low - Offset(0, 68 * k));
    final (toolL, _) = scene.headLockedAngle(low - Offset(170 * k, 0));
    final (toolR, _) = scene.headLockedAngle(low + Offset(170 * k, 0));
    final top = scene.headLocked(true, 0, topPitchDeg);
    final (_, barTop) = scene.headLockedAngle(top);
    final (_, barLow) = scene.headLockedAngle(top + Offset(0, 52 * k));
    final (barL, _) = scene.headLockedAngle(top - Offset(150 * k, 0));
    final (barR, _) = scene.headLockedAngle(top + Offset(150 * k, 0));
    final inside = barTop < camTop && toolLow > camBottom && toolL > camLeft && toolR < camRight && barL > camLeft && barR < camRight;
    return {
      'ui_deg_per_pt': scene.uiDegPerPt,
      'hud_deg_per_pt': scene.hudDegPerPt,
      'camera_deg': [r1(camLeft), r1(camRight), r1(camBottom), r1(camTop)],
      'top_bar_deg': [r1(barL), r1(barR), r1(barLow), r1(barTop)],
      'toolbar_deg': [r1(toolL), r1(toolR), r1(toolLow), r1(toolHigh)],
      'hud_deg': [hudYawDeg, r1(hudYawDeg + hudWidthPt * scene.hudDegPerPt), hudPitchDeg],
      'inside_camera': inside,
    };
  }

  final bool isLeft;
  final Size eyeSize;
  final OrionState orionState;
  final bool assistantControls;
  final RegionRegistry? registry;
  final VoidCallback? onOrionTap;
  final VoidCallback? onHome;
  final bool ptt;
  final VoidCallback? onPttDown;
  final VoidCallback? onPttUp;
  final VoidCallback? onRecenter;
  final bool keyboardShown;
  final VoidCallback? onDismissKeyboard;
  final VoidCallback? onMore;

  /// The names the controls register under.
  static const String topBar = 'controlbar';
  static const String toolbar = 'toolbar';

  @override
  State<HeadLockedBars> createState() => _HeadLockedBarsState();
}

class _HeadLockedBarsState extends State<HeadLockedBars> {
  final _ownTopKey = GlobalKey(debugLabel: 'head-locked top bar');
  final _ownToolKey = GlobalKey(debugLabel: 'head-locked toolbar');
  GlobalKey get _topKey => widget.topKey ?? _ownTopKey;
  GlobalKey get _toolKey => widget.toolKey ?? _ownToolKey;

  static Rect? _boxOf(GlobalKey k) {
    final box = k.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    // Through any scale on the way (the angular layout), not just the offset.
    return MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
  }

  @override
  void initState() {
    super.initState();
    _register();
  }

  @override
  void didUpdateWidget(HeadLockedBars old) {
    super.didUpdateWidget(old);
    if (old.registry != widget.registry || old.isLeft != widget.isLeft || old.assistantControls != widget.assistantControls) {
      _unregister(old.registry);
      _register();
    }
  }

  // The closures this state registered: a bar replaced by a new one (the
  // shell moves the bars into the native compositor's bottom row when it
  // goes on) must not take the new bar's entries away when it is disposed
  // after the new one registered (2026-11-18: that left the toolbar
  // unreachable by the hands for the whole native session).
  final Map<String, Rect? Function()> _mine = {};
  final Map<String, Rect? Function()> _mineControls = {};

  void _register() {
    final r = widget.registry;
    if (r == null || !widget.isLeft) return;
    _mine.clear();
    _mine[HeadLockedBars.topBar] = () => _boxOf(_topKey);
    _mine[HeadLockedBars.toolbar] = () => _boxOf(_toolKey);
    _mineControls.clear();
    for (final e in _controlKeys.entries) {
      if (!widget.assistantControls && e.key == 'ptt') continue;
      _mineControls['${HeadLockedBars.toolbar}/${e.key}'] = () => _boxOf(e.value);
    }
    r.headLocked.addAll(_mine);
    r.headLockedControls.addAll(_mineControls);
  }

  void _unregister(RegionRegistry? r) {
    if (r == null) return;
    for (final e in _mine.entries) {
      if (identical(r.headLocked[e.key], e.value)) r.headLocked.remove(e.key);
    }
    for (final e in _mineControls.entries) {
      if (identical(r.headLockedControls[e.key], e.value)) r.headLockedControls.remove(e.key);
    }
  }

  /// The toolbar's buttons, for their boxes in the gesture log.
  final Map<String, GlobalKey> _controlKeys = {
    for (final n in ['home', 'ptt', 'recenter', 'keyboard', 'more']) n: GlobalKey(debugLabel: 'toolbar $n'),
  };

  Widget _named(String name, Widget child) => KeyedSubtree(key: _controlKeys[name], child: child);

  /// The hover key of toolbar control [name] when mirroring.
  Object? _hk(String name) => widget.hoverRegistry == null ? null : 'toolbar/$name';

  @override
  void dispose() {
    if (widget.isLeft) _unregister(widget.registry);
    super.dispose();
  }

  Widget _toolbar() {
    // A toolbar ornament: a 68 pt glass capsule with borderless 44 pt
    // buttons at a 60 pt pitch.
    final w = widget;
    return GlassSurface(
      key: _toolKey,
      shape: const GlassShape.capsule(),
      elevation: 0.35,
      padding: const EdgeInsets.all(12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _named('home', GlassIconButton(key: const ValueKey('toolbar-home'), icon: GlassIcons.home, style: GlassButtonStyle.plain, onPressed: w.onHome, hoverKey: _hk('home'), hoverRegistry: w.hoverRegistry)),
          if (w.assistantControls) ...[
            const SizedBox(width: 16),
            _named('ptt', Listener(
              onPointerDown: (_) => w.onPttDown?.call(),
              onPointerUp: (_) => w.onPttUp?.call(),
              onPointerCancel: (_) => w.onPttUp?.call(),
              child: GlassIconButton(
                key: const ValueKey('toolbar-ptt'),
                icon: w.ptt ? GlassIcons.mic : GlassIcons.micOff,
                style: GlassButtonStyle.plain,
                active: w.ptt,
                onPressed: () {},
                hoverKey: _hk('ptt'),
                hoverRegistry: w.hoverRegistry,
              ),
            )),
          ],
          const SizedBox(width: 16),
          _named('recenter', GlassIconButton(key: const ValueKey('toolbar-recenter'), icon: GlassIcons.eye, style: GlassButtonStyle.plain, onPressed: w.onRecenter, hoverKey: _hk('recenter'), hoverRegistry: w.hoverRegistry)),
          if (w.keyboardShown) ...[
            const SizedBox(width: 16),
            _named('keyboard', GlassIconButton(key: const ValueKey('toolbar-keyboard'), icon: GlassIcons.keyboard, style: GlassButtonStyle.plain, active: true, onPressed: w.onDismissKeyboard, hoverKey: _hk('keyboard'), hoverRegistry: w.hoverRegistry)),
          ],
          const SizedBox(width: 16),
          _named('more', GlassIconButton(key: const ValueKey('toolbar-more'), icon: GlassIcons.more, style: GlassButtonStyle.plain, onPressed: w.onMore, hoverKey: _hk('more'), hoverRegistry: w.hoverRegistry)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final eye = w.eyeSize;
    final scene = w.scene;
    final bar = KeyedSubtree(
      key: _topKey,
      child: ControlBar(
        orionState: w.orionState,
        showAssistant: w.assistantControls,
        compact: true,
        expanded: true,
        now: w.now,
        onOrionTap: w.onOrionTap,
        orionHoverKey: w.hoverRegistry == null ? null : 'controlbar/orion',
        hoverRegistry: w.hoverRegistry,
      ),
    );
    final topBar = SizedBox(
      width: 300,
      child: Center(
        child: w.topTrailing == null
            ? bar
            // The bar and the trailing capsule centred together; they may be
            // wider than the 300 pt slot.
            : OverflowBox(
                minWidth: 0,
                maxWidth: double.infinity,
                fit: OverflowBoxFit.deferToChild,
                child: Row(mainAxisSize: MainAxisSize.min, children: [bar, const SizedBox(width: 8), w.topTrailing!]),
              ),
      ),
    );
    final toolbar = SizedBox(width: 340, child: Center(child: _toolbar()));
    final List<Widget> children;
    final a = w.anchors;
    if (a != null) {
      children = [
        Positioned(
          left: a.top.dx - 150 * a.k,
          top: a.top.dy,
          child: Transform.scale(scale: a.k, alignment: Alignment.topLeft, child: topBar),
        ),
        Positioned(
          left: a.low.dx - 170 * a.k,
          bottom: eye.height - a.low.dy,
          child: Transform.scale(scale: a.k, alignment: Alignment.bottomLeft, child: toolbar),
        ),
      ];
    } else if (scene != null && scene.stereo) {
      final k = scene.uiPxPerPt;
      final top = scene.headLocked(w.isLeft, 0, HeadLockedBars.topPitchDeg);
      final low = HeadLockedBars.toolbarLowerCentre(scene, w.isLeft, eye, w.toolbarBottom);
      final bottomY = low.dy;
      children = [
        Positioned(
          left: top.dx - 150 * k,
          top: top.dy,
          child: Transform.scale(scale: k, alignment: Alignment.topLeft, child: topBar),
        ),
        Positioned(
          left: low.dx - 170 * k,
          bottom: eye.height - bottomY,
          child: Transform.scale(scale: k, alignment: Alignment.bottomLeft, child: toolbar),
        ),
      ];
    } else {
      children = [
        Positioned(left: eye.width / 2 - 150, top: 10, child: topBar),
        Positioned(left: eye.width / 2 - 170, bottom: w.toolbarBottom, child: toolbar),
      ];
    }
    final content = SizedBox(
      width: eye.width,
      height: eye.height,
      child: Stack(clipBehavior: Clip.none, children: children),
    );
    return w.isLeft ? content : IgnorePointer(child: content);
  }
}

/// Where [HeadLockedBars] puts its two groups when not by the scene: [k] px
/// a point, [top] the top bar's upper centre and [low] the toolbar's lower
/// centre (px of its own box).
@immutable
class HeadLockedAnchors {
  const HeadLockedAnchors({required this.k, required this.top, required this.low});
  final double k;
  final Offset top;
  final Offset low;

  @override
  bool operator ==(Object other) => other is HeadLockedAnchors && other.k == k && other.top == top && other.low == low;

  @override
  int get hashCode => Object.hash(k, top, low);
}
