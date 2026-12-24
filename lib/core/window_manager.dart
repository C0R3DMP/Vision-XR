import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'hand_geometry.dart' show WorldPlane;
import 'input.dart';
import 'spatial.dart';

export 'spatial.dart' show AnchorMode, RigidFrame;

export 'input.dart' show InputAction, InputResult, WindowHit, WindowRegionKind;

enum WindowKind { web, widget, native }

/// Where a window sits in the room: yaw and pitch in radians from where the
/// head looked at start (yaw positive right, pitch positive up), and the
/// distance in metres.
///
/// The angles and distance are measured in the window's [frame]: World
/// windows have a frame fixed in the room (where the wearer stood when they
/// placed it), Follow windows a frame that moves with the wearer's position, Screen
/// windows one fixed to the wearer's head (spatial.dart, [worldFrameOf]). A null
/// frame given to [WindowManager.move] means "around the wearer now"; the
/// manager stores the frame that puts it there for the window's mode.
class WindowAnchor {
  const WindowAnchor({required this.yaw, required this.pitch, this.distanceM = 1.2, this.frame});
  final double yaw;
  final double pitch;
  final double distanceM;
  final RigidFrame? frame;

  WindowAnchor copyWith({double? yaw, double? pitch, double? distanceM, RigidFrame? frame}) =>
      WindowAnchor(yaw: yaw ?? this.yaw, pitch: pitch ?? this.pitch, distanceM: distanceM ?? this.distanceM, frame: frame ?? this.frame);

  @override
  String toString() => 'WindowAnchor(yaw ${yaw.toStringAsFixed(2)}, pitch ${pitch.toStringAsFixed(2)}, ${distanceM.toStringAsFixed(2)} m)';
}

class WindowSpec {
  const WindowSpec({
    required this.id,
    required this.title,
    required this.kind,
    this.url,
    this.packageName,
    this.content,
    this.texturePx = const Size(810, 1440),
    this.widthM = 0.55,
    this.anchor,
    this.appId,
    this.dpi = 320,
    this.chromeless = false,
    this.takesFocus = true,
    this.snapshot = true,
  });

  /// Unique and stable for the session, for example 'instagram'.
  final String id;
  final String title;
  final WindowKind kind;

  /// kind == web.
  final String? url;

  /// kind == native (the Shizuku route, M3b).
  final String? packageName;

  /// kind == widget: built once per eye.
  final WidgetBuilder? content;

  /// The content texture, portrait for reels. Widget windows are laid out
  /// at half this size in logical px (see [nominalSize]).
  final Size texturePx;

  /// Size in the room at the anchor distance.
  final double widthM;

  /// null: in front of the current gaze.
  final WindowAnchor? anchor;

  /// AppCatalog id when opened from the home view.
  final String? appId;

  /// Density of the web window's virtual display; 320 gives CSS px at half the texture.
  final int dpi;

  /// The content draws its own glass (the assistant panel): no chrome builder.
  final bool chromeless;

  /// Opening the window focuses it. The assistant panel does not take focus,
  /// so the window it acts on stays the focused one.
  final bool takesFocus;

  /// May be drawn once into an image for both eyes (WindowSnapshot). False
  /// for content that changes with the head pose (the Home View's
  /// parallax): its image would be made again every frame, more work than
  /// drawing it.
  final bool snapshot;

  double get aspect => texturePx.height / texturePx.width;

  /// The logical size the content and its chrome are laid out at before the
  /// shell scales them to their place in the room. Web content: its CSS px.
  Size get nominalSize => Size(texturePx.width * 160 / dpi, texturePx.height * 160 / dpi);
}

class WindowState {
  const WindowState({
    required this.spec,
    required this.anchor,
    required this.widthM,
    required this.focused,
    required this.zOrder,
    this.textureId,
    this.ready = false,
    this.pageTitle,
    this.pageUrl,
    this.hovered = false,
    this.loading = false,
    this.secureFieldFocused = false,
    this.anchorMode = AnchorMode.world,
    this.pageVisible = false,
  });

  final WindowSpec spec;
  final WindowAnchor anchor;

  /// How the window holds its place (World, Follow or Screen).
  final AnchorMode anchorMode;
  final double widthM;
  final bool focused;

  /// 0 is the back.
  final int zOrder;
  final int? textureId;

  /// Content is rendering.
  final bool ready;
  final String? pageTitle;
  final String? pageUrl;
  final bool hovered;
  final bool loading;
  final bool secureFieldFocused;

  /// A web window's page has put its first pixels on screen.
  final bool pageVisible;

  String get id => spec.id;
  double get heightM => widthM * spec.aspect;

  WindowState copyWith({
    WindowAnchor? anchor,
    double? widthM,
    bool? focused,
    int? zOrder,
    int? textureId,
    bool? ready,
    String? pageTitle,
    String? pageUrl,
    bool? hovered,
    bool? loading,
    bool? secureFieldFocused,
    AnchorMode? anchorMode,
    bool? pageVisible,
  }) =>
      WindowState(
        spec: spec,
        anchor: anchor ?? this.anchor,
        widthM: widthM ?? this.widthM,
        focused: focused ?? this.focused,
        zOrder: zOrder ?? this.zOrder,
        textureId: textureId ?? this.textureId,
        ready: ready ?? this.ready,
        pageTitle: pageTitle ?? this.pageTitle,
        pageUrl: pageUrl ?? this.pageUrl,
        hovered: hovered ?? this.hovered,
        loading: loading ?? this.loading,
        secureFieldFocused: secureFieldFocused ?? this.secureFieldFocused,
        anchorMode: anchorMode ?? this.anchorMode,
        pageVisible: pageVisible ?? this.pageVisible,
      );
}

sealed class WindowEvent {
  const WindowEvent(this.id);
  final String id;
}

class WindowOpened extends WindowEvent {
  const WindowOpened(super.id);
}

class WindowClosed extends WindowEvent {
  const WindowClosed(super.id);
}

class WindowFocused extends WindowEvent {
  const WindowFocused(super.id);
}

class WindowMoved extends WindowEvent {
  const WindowMoved(super.id);
}

class WindowResized extends WindowEvent {
  const WindowResized(super.id);
}

class WindowAnchorModeChanged extends WindowEvent {
  const WindowAnchorModeChanged(super.id, this.mode, {this.from});
  final AnchorMode mode;
  final AnchorMode? from;
}

class WindowReady extends WindowEvent {
  const WindowReady(super.id);
}

class WindowNavigated extends WindowEvent {
  const WindowNavigated(super.id, {this.url, this.title});
  final String? url;
  final String? title;
}

class WindowError extends WindowEvent {
  const WindowError(super.id, this.message);
  final String message;
}

typedef WindowChromeBuilder = Widget Function(BuildContext context, WindowState state, Widget content);

/// The windows in the room: placement, focus, z order, content textures,
/// screenshots and injected input. One instance for the app.
abstract class WindowManager extends ChangeNotifier {
  /// Z order, back to front.
  List<WindowState> get windows;
  WindowState? get focusedWindow;
  WindowState? byId(String id);
  Stream<WindowEvent> get events;

  /// Existing id: focus it and return it.
  Future<WindowState> open(WindowSpec spec);
  Future<void> close(String id);
  void focus(String id);
  void move(String id, WindowAnchor anchor);
  void nudge(String id, {double yaw = 0, double pitch = 0, double distanceM = 0});
  void resize(String id, {required double widthM});
  void bringInFront(String id);

  /// The window's anchor mode (World when the window is unknown).
  AnchorMode anchorModeOf(String id) => byId(id)?.anchorMode ?? AnchorMode.world;

  /// Switches how the window holds its place, keeping it where it is on
  /// screen now. Remembered per window id (a window opened again comes back
  /// in its last mode). Fires [WindowAnchorModeChanged] and updates
  /// [anchorModes].
  void setAnchorMode(String id, AnchorMode mode);

  /// Every open window's anchor mode, by id; listen to it for the pin
  /// button's state.
  final ValueNotifier<Map<String, AnchorMode>> anchorModes = ValueNotifier(const {});

  /// JPEG (or PNG) bytes of the window content now, longest side at most
  /// [maxSide] px. Null when the window has no texture yet or a secure field
  /// is focused in it.
  Future<Uint8List?> screenshot(String id, {int maxSide = 1024, bool png = false});

  /// Executes one action inside the window.
  Future<InputResult> inject(String id, InputAction action);

  /// Web windows only. Resolves when the load has started.
  Future<void> navigate(String id, String url);

  /// How the window chrome is drawn. Set once by the app from orion_glass.
  WindowChromeBuilder? chromeBuilder;
}

/// Receives the pointer inside a window's chrome regions. The shell
/// implements it; the chrome only marks its parts with [WindowRegion].
abstract class RegionPointerHandler {
  void regionPointer(String windowId, WindowRegionKind kind, String? tag, PointerEvent event, Size regionSize, {Object? source});
}

/// Marks a part of a window's chrome so that the shell knows what the
/// pointer hit: the bar and the grab handle move the window, close closes
/// it, resize scales it, content gets taps and drags, a field asks for the
/// keyboard. Chrome controls with their own GestureDetector or MouseRegion
/// work as they are: the hand drives real Flutter pointer events.
class WindowRegion extends StatelessWidget {
  const WindowRegion({super.key, required this.kind, this.tag, required this.child});

  final WindowRegionKind kind;

  /// A name for a control or a field, reported in [WindowHit.regionTag].
  final String? tag;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = WindowRegionScope.maybeOf(context);
    return _RegionRecorder(
      kind: kind,
      tag: tag,
      scope: scope,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) => _forward(context, scope, e),
        onPointerMove: (e) => _forward(context, scope, e),
        onPointerUp: (e) => _forward(context, scope, e),
        onPointerCancel: (e) => _forward(context, scope, e),
        onPointerSignal: (e) => _forward(context, scope, e),
        child: child,
      ),
    );
  }

  void _forward(BuildContext context, WindowRegionScope? scope, PointerEvent e) {
    if (scope == null) return;
    final box = context.findRenderObject() as RenderBox?;
    scope.handler.regionPointer(scope.windowId, kind, tag, e, box?.size ?? Size.zero, source: context);
  }
}

/// Carried by the shell around each window's chrome, so the regions know
/// their window and register their painted rectangles (left eye only).
class WindowRegionScope extends InheritedWidget {
  const WindowRegionScope({
    super.key,
    required this.windowId,
    required this.registry,
    required this.record,
    required this.handler,
    required super.child,
  });

  final String windowId;
  final RegionRegistry registry;

  /// Only the left eye records; the right eye draws the same thing.
  final bool record;
  final RegionPointerHandler handler;

  static WindowRegionScope? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<WindowRegionScope>();

  @override
  bool updateShouldNotify(WindowRegionScope oldWidget) =>
      windowId != oldWidget.windowId || registry != oldWidget.registry || record != oldWidget.record || handler != oldWidget.handler;
}

class RegionRect {
  const RegionRect(this.kind, this.tag, this.rect);
  final WindowRegionKind kind;
  final String? tag;

  /// Left eye view, logical px.
  final Rect rect;
}

/// The painted regions of every window.
///
/// Each region is its live render object, and its rectangle is worked out
/// when asked, from the render tree as last laid out. Recording rectangles
/// at paint time lost them whenever a frame rebuilt the eye without
/// repainting a window (a still head, or a region inside a window's
/// RepaintBoundary when only the window's transform changed).
class RegionRegistry {
  final Map<String, Set<RenderWindowRegion>> _live = {};
  final Map<String, List<RegionRect>> _added = {};

  /// The window frame rectangles in eye px, by id, written by the shell.
  final Map<String, Rect> frames = {};

  /// The left eye's RepaintBoundary around each window's content, for
  /// screenshots of widget windows.
  final Map<String, GlobalKey> boundaries = {};
  GlobalKey boundaryOf(String windowId) => boundaries.putIfAbsent(windowId, () => GlobalKey(debugLabel: 'window-$windowId'));

  /// The planes the left eye drew in its last frame (windows by id, the
  /// keyboard as 'keyboard'), and the head pose it drew them with. The hand
  /// rays are cast against exactly these, so a hit projects back onto the
  /// same point of the drawn window.
  final Map<String, WorldPlane> planes = {};
  HeadPose drawnPose = HeadPose.zero;

  /// The head-locked controls (the top control bar, the bottom toolbar), by
  /// name: each gives its box in left eye px (null when not laid out). They
  /// sit at the head-locked distance in front of the eyes and are drawn over
  /// the windows, so a hand ray that meets one goes to it first.
  final Map<String, Rect? Function()> headLocked = {};

  /// The single controls inside [headLocked]'s boxes (`toolbar/home`,
  /// `toolbar/recenter`, ...), by name, for the gesture log: a hover or a
  /// press on the toolbar names the button under the hand.
  final Map<String, Rect? Function()> headLockedControls = {};

  /// The control under a head-locked px ([eyePx] already shifted by
  /// [headLockedOrigin]), or null.
  String? headLockedControlAt(Offset px) {
    for (final e in headLockedControls.entries) {
      final box = e.value();
      if (box != null && box.inflate(4).contains(px)) return e.key;
    }
    return null;
  }

  /// Where the head-locked layer's eye px start in the shell: zero when the
  /// head-locked controls are drawn in the eye itself, (0, eye height) when
  /// the native compositor has them in their own row below the eyes.
  /// Their boxes are global; a ray's eye px is
  /// shifted by this to reach them.
  Offset headLockedOrigin = Offset.zero;

  /// Starts a window's frame: rectangles added by hand are dropped (the
  /// live regions stay).
  void begin(String windowId) => _added.remove(windowId);

  /// A fixed rectangle for a window (tests and hosts without widgets).
  void add(String windowId, RegionRect r) => (_added[windowId] ??= []).add(r);

  void remove(String windowId) {
    _added.remove(windowId);
    _live.remove(windowId);
    frames.remove(windowId);
    boundaries.remove(windowId);
    planes.remove(windowId);
  }

  void _track(String windowId, RenderWindowRegion r) => (_live[windowId] ??= {}).add(r);

  void _untrack(String windowId, RenderWindowRegion r) => _live[windowId]?.remove(r);

  /// The window's regions in left eye px, each the bounding box of its four
  /// projected corners.
  List<RegionRect> of(String windowId) {
    final out = <RegionRect>[...?_added[windowId]];
    final live = _live[windowId];
    if (live == null) return out;
    for (final r in live.toList()) {
      final rect = r.eyeRect();
      if (rect != null) out.add(RegionRect(r.kind, r.tag, rect));
    }
    return out;
  }
}

class _RegionRecorder extends SingleChildRenderObjectWidget {
  const _RegionRecorder({required this.kind, required this.tag, required this.scope, required Widget super.child});
  final WindowRegionKind kind;
  final String? tag;
  final WindowRegionScope? scope;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderWindowRegion(kind, tag, scope);

  @override
  void updateRenderObject(BuildContext context, RenderWindowRegion renderObject) {
    renderObject
      ..kind = kind
      ..tag = tag
      ..scope = scope;
  }
}

class RenderWindowRegion extends RenderProxyBox {
  RenderWindowRegion(this.kind, this.tag, WindowRegionScope? scope) : _scope = scope;
  WindowRegionKind kind;
  String? tag;
  WindowRegionScope? _scope;

  WindowRegionScope? get scope => _scope;
  set scope(WindowRegionScope? s) {
    if (identical(s, _scope)) return;
    _untrack();
    _scope = s;
    if (attached) _trackIfRecording();
  }

  void _trackIfRecording() {
    final s = _scope;
    if (s != null && s.record) s.registry._track(s.windowId, this);
  }

  void _untrack() {
    final s = _scope;
    if (s != null) s.registry._untrack(s.windowId, this);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _trackIfRecording();
  }

  @override
  void detach() {
    _untrack();
    super.detach();
  }

  /// The region in left eye px from the render tree as last laid out.
  Rect? eyeRect() {
    if (!attached || !hasSize) return null;
    try {
      // The left eye sits at the screen's origin, so global px are eye px.
      // The window is drawn in perspective, so the region is the bounding
      // box of its four projected corners.
      final corners = <Offset>[
        localToGlobal(Offset.zero),
        localToGlobal(Offset(size.width, 0)),
        localToGlobal(Offset(size.width, size.height)),
        localToGlobal(Offset(0, size.height)),
      ];
      var l = corners[0].dx, t = corners[0].dy, r = corners[0].dx, b = corners[0].dy;
      for (final c in corners) {
        if (c.dx < l) l = c.dx;
        if (c.dy < t) t = c.dy;
        if (c.dx > r) r = c.dx;
        if (c.dy > b) b = c.dy;
      }
      return Rect.fromLTRB(l, t, r, b);
    } catch (_) {
      // A transform that cannot be inverted (a window seen edge on).
      return null;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    // A region that attached before its scope said to record.
    _trackIfRecording();
  }
}

/// Provides the window manager and the input hub to the tree.
class OrionScope extends InheritedWidget {
  const OrionScope({super.key, required this.windows, required this.input, required super.child});
  final WindowManager windows;
  final InputHub input;

  static OrionScope of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<OrionScope>()!;

  @override
  bool updateShouldNotify(OrionScope oldWidget) => windows != oldWidget.windows || input != oldWidget.input;
}

/// Shorthand used in the contract.
class WindowScope {
  static WindowManager of(BuildContext context) => OrionScope.of(context).windows;
}
