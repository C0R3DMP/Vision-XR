import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;

import '../core/input.dart';
import '../core/spatial_input_fence.dart';
import '../core/hand_geometry.dart' show anglesOf, directionOfAngles;
import '../core/platform/channels.dart';
import '../core/spatial.dart';
import '../core/window_manager.dart';
import 'web_window_options.dart';

/// The window manager. Web windows live on the Kotlin side as a WebView on
/// a private virtual display; widget windows are plain widgets. Both are
/// placed in the room by yaw, pitch and distance.
class WindowManagerImpl extends WindowManager {
  WindowManagerImpl({required this.input, required this.currentGaze, this._currentPose, this.inputFence, this.spatialWireFor});

  final InputHub input;
  final SpatialInputFence? inputFence;
  final SpatialWire? Function(SpatialInputLease)? spatialWireFor;
  bool get _tagged => inputFence?.legacy == false;
  SpatialWire? _wire(SpatialInputLease? lease) =>
      _tagged && lease != null ? spatialWireFor?.call(lease) : null;
  bool _physicalWeb(String id,int? lifetime) => lifetime != null && _ownsWindow(id,lifetime) &&
      _physical[id]?.lifetime == lifetime && _physical[id]?.kind == WindowKind.web;
  bool _admitted(SpatialInputLease? lease) => inputFence == null || inputFence!.admits(lease);
  static const _inputClosed = InputResult(ok: false, error: 'spatial input frozen');

  final HeadPose Function()? _currentPose;

  /// The head pose placements are made against: the pose the last frame was
  /// drawn with (what the wearer saw when they placed or switched), else the
  /// newest one.
  HeadPose get currentPose => _currentPose?.call() ?? registry?.drawnPose ?? input.head.value;

  /// Where the head looks now: yaw and pitch.
  final (double, double) Function() currentGaze;

  final List<WindowState> _windows = [];
  final StreamController<WindowEvent> _events = StreamController.broadcast();
  StreamSubscription<Map<String, dynamic>>? _webEvents;
  int _nextZ = 1;
  int _nextLifetime = 0;
  int _nextContactId = 0;
  bool _disposed = false;
  final Map<String, int> _lifetimes = {};
  final Map<String, ({int lifetime, WindowKind kind})> _physical = {};
  final Map<String, Future<void>> _windowTails = {};
  final Map<String, ({int lifetime, Offset from, Stopwatch clock, SpatialInputLease? lease, Object? token})> _nativeTouches = {};
  final Map<String, ({int lifetime, Offset last, SpatialInputLease? lease, Object? token,
      SpatialWire? wire, int? contactId})> _webTouches = {};
  final Set<Future<bool>> _webCancelPending = {};
  bool _webCancelFailed = false;

  bool _ownsWindow(String id, int lifetime) =>
      !_disposed && _lifetimes[id] == lifetime && byId(id) != null;

  Future<T> _enqueueWindow<T>(String id, Future<T> Function() task) {
    final previous = _windowTails[id] ?? Future<void>.value();
    final next = previous.then((_) => task());
    final tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _windowTails[id] = tail;
    unawaited(tail.then((_) {
      if (identical(_windowTails[id], tail)) _windowTails.remove(id);
    }));
    return next;
  }

  Future<void> _destroyPhysical(String id, int lifetime) async {
    final resource = _physical[id];
    if (resource == null || resource.lifetime != lifetime) return;
    try {
      if (resource.kind == WindowKind.web) {
        await WebChannel.destroy(id);
      } else if (resource.kind == WindowKind.native) {
        await ShizukuChannel.destroyWindow(id);
      }
    } on PlatformException catch (e) {
      // A failed create may never have registered a WebView. Only the
      // native layer's explicit absent-window result is idempotent.
      if (resource.kind != WindowKind.web || e.code != 'unknown_window') rethrow;
    }
    if (_physical[id] == resource) _physical.remove(id);
  }

  /// The web window a text field was last focused in.
  String? _focusedTextWindow;

  /// Shell fields register here to receive keyboard text (windowId 'shell').
  Future<void> Function(String text)? shellTypeHandler;
  Future<void> Function(InputKey key)? shellKeyHandler;

  /// Set by the shell: widget windows get taps and drags as synthesised
  /// pointer events in the left eye, and screenshots from their
  /// RepaintBoundary. Positions are left eye px.
  void Function(Offset at)? widgetTap;
  Future<void> Function(Offset from, Offset to, int ms)? widgetDrag;
  Future<Uint8List?> Function(String id, int maxSide)? widgetScreenshot;

  /// The frames the shell laid out this frame, for widget window input.
  RegionRegistry? registry;

  /// The left eye's size, so a tap that would land off screen is refused.
  Size eyeSize = Size.zero;

  /// Set by the shell: a web window's texture and density at creation,
  /// matched to its size on screen (lib/shell/render_quality.dart). Null
  /// keeps the spec's.
  WebResolution Function(WindowSpec spec, WindowAnchor anchor)? webResolution;

  /// Set by the shell: the options a web window is created with (its own,
  /// [WebWindowOptions.of], merged with the comfort settings).
  WebWindowOptions? Function(WindowSpec spec)? webOptions;

  @override
  List<WindowState> get windows => List.unmodifiable(_windows..sort((a, b) => a.zOrder.compareTo(b.zOrder)));

  @override
  WindowState? get focusedWindow {
    for (final w in _windows) {
      if (w.focused) return w;
    }
    return null;
  }

  @override
  WindowState? byId(String id) {
    for (final w in _windows) {
      if (w.id == id) return w;
    }
    return null;
  }

  @override
  Stream<WindowEvent> get events => _events.stream;

  void start() {
    _webEvents ??= WebChannel.events().listen(_onWebEvent, onError: (Object _) {});
    input.keyboard = _KeyboardRouter(this);
  }

  int _index(String id) => _windows.indexWhere((w) => w.id == id);

  void _replace(WindowState s) {
    final i = _index(s.id);
    if (i < 0) return;
    _windows[i] = s;
  }

  @override
  Future<WindowState> open(WindowSpec spec) async {
    if (_disposed) throw StateError('Window manager disposed');
    final existing = byId(spec.id);
    if (existing != null) {
      final existingLifetime = _lifetimes[spec.id];
      if (spec.id == 'home') {
        // The Home View comes to the wearer: opened again (the toolbar, the
        // control bar, the voice), it re-centres in front of where the wearer looks,
        // at its own distance, facing them, and stays in the room there.
        final (gy, gp) = currentGaze();
        final to = WindowAnchor(yaw: gy, pitch: gp, distanceM: spec.anchor?.distanceM ?? 1.2);
        move(spec.id, to);
        if (existingLifetime == null || !_ownsWindow(spec.id, existingLifetime)) return existing;
      }
      if (existing.spec.takesFocus) {
        focus(spec.id);
      } else {
        _replace(existing.copyWith(zOrder: _nextZ++));
        notifyListeners();
      }
      return existingLifetime != null && _ownsWindow(spec.id, existingLifetime)
          ? byId(spec.id)! : existing;
    }
    final (gy, gp) = currentGaze();
    final opts = WebWindowOptions.of(spec);
    final anchor = spec.anchor ?? WindowAnchor(yaw: gy, pitch: gp + (opts?.raiseRad ?? 0), distanceM: opts?.distanceM ?? 1.2);
    final mode = rememberedModes[spec.id] ?? AnchorMode.world;
    var state = WindowState(spec: spec, anchor: _resolve(anchor, mode), widthM: spec.widthM, focused: false, zOrder: _nextZ++, anchorMode: mode);
    if (spec.takesFocus) {
      _clearTextForFocus(spec.id);
      for (var i = 0; i < _windows.length; i++) {
        _windows[i] = _windows[i].copyWith(focused: false);
      }
    }
    state = state.copyWith(focused: spec.takesFocus, loading: spec.kind == WindowKind.web);
    final lifetime = ++_nextLifetime;
    _lifetimes[spec.id] = lifetime;
    _windows.add(state);
    _publishModes();
    _events.add(WindowOpened(spec.id));
    if (spec.takesFocus) {
      _events.add(WindowFocused(spec.id));
      if (spec.kind == WindowKind.web) lastFocusedWebId = spec.id;
    }
    notifyListeners();
    if (spec.kind == WindowKind.widget) {
      if (!_ownsWindow(spec.id, lifetime)) return state;
      final cur = byId(spec.id)!;
      _replace(cur.copyWith(ready: true));
      _events.add(WindowReady(spec.id));
      notifyListeners();
      return _ownsWindow(spec.id, lifetime) ? byId(spec.id)! : state;
    }
    return _enqueueWindow(spec.id, () async {
      // An open canceled before its turn never creates a physical window.
      if (!_ownsWindow(spec.id, lifetime)) return state;
      try {
        // A prior destroy failure must be retried before reusing the ID.
        final previous = _physical[spec.id];
        if (previous != null) await _destroyPhysical(spec.id, previous.lifetime);
        if (!_ownsWindow(spec.id, lifetime)) return state;
        final int textureId;
        if (spec.kind == WindowKind.native) {
          _physical[spec.id] = (lifetime: lifetime, kind: spec.kind);
          final r = await ShizukuChannel.createWindow(
            spec.id,
            package: spec.packageName ?? spec.id,
            width: spec.texturePx.width.round(),
            height: spec.texturePx.height.round(),
            dpi: spec.dpi,
          );
          textureId = (r['textureId'] as num).toInt();
        } else {
          final res = webResolution?.call(spec, byId(spec.id)?.anchor ?? anchor) ??
              (texture: spec.texturePx, dpi: spec.dpi);
          final options = webOptions?.call(spec) ?? WebWindowOptions.of(spec);
          if (!_ownsWindow(spec.id, lifetime)) return state;
          _physical[spec.id] = (lifetime: lifetime, kind: spec.kind);
          textureId = await WebWindowChannel.create(
            spec.id,
            generation: lifetime,
            width: res.texture.width.round(),
            height: res.texture.height.round(),
            dpi: res.dpi,
            url: spec.url,
            options: options,
          );
        }
        if (_ownsWindow(spec.id, lifetime)) {
          final cur = byId(spec.id)!;
          _replace(spec.kind == WindowKind.native
              ? cur.copyWith(textureId: textureId, ready: true, loading: false, pageTitle: spec.title)
              : cur.copyWith(textureId: textureId, ready: true));
          _events.add(WindowReady(spec.id));
          notifyListeners();
        } else if (_disposed) {
          // A late successful create cannot publish into a disposed manager.
          try { await _destroyPhysical(spec.id, lifetime); } catch (_) {}
        }
      } catch (e) {
        // A vendor can fail after creating a resource. Best-effort cleanup
        // now; a failed cleanup leaves ownership for the next close/open.
        try { await _destroyPhysical(spec.id, lifetime); } catch (_) {}
        if (_ownsWindow(spec.id, lifetime)) {
          _events.add(WindowError(spec.id, '${spec.kind.name} window failed: $e'));
          final cur = byId(spec.id)!;
          _replace(cur.copyWith(loading: false));
          notifyListeners();
        }
      }
      // Canceled opens return their own unready snapshot, not a later window.
      return _ownsWindow(spec.id, lifetime) ? byId(spec.id)! : state;
    });
  }

  @override
  Future<void> close(String id) async {
    final w = byId(id);
    if (w == null) return;
    final lifetime = _lifetimes.remove(id);
    _nativeTouches.remove(id);
    _webTouches.remove(id);
    _windows.removeWhere((x) => x.id == id);
    _publishModes();
    if (lastFocusedWebId == id) lastFocusedWebId = null;
    // A shell field (windowId 'shell') belongs to the focused window: the
    // keyboard drawn under it must not stay behind when it closes (seen on
    // the emulator: Notes closed, its keyboard left floating).
    final shellField = input.focusedText.value?.windowId == 'shell' && w.focused;
    if (_focusedTextWindow == id || shellField) {
      _focusedTextWindow = null;
      input.focusedText.value = null;
      input.keyboardHost?.hideKeyboard();
    }
    // A new target may already have taken focus while destroy was pending.
    if (w.focused && focusedWindow == null) {
      final top = windows.reversed.where((x) => x.spec.takesFocus).firstOrNull;
      if (top != null) {
        _replace(top.copyWith(focused: true));
        if (top.spec.kind == WindowKind.web) lastFocusedWebId = top.id;
        _events.add(WindowFocused(top.id));
      }
    }
    _events.add(WindowClosed(id));
    notifyListeners();
    if (lifetime != null && w.spec.kind != WindowKind.widget) {
      await _enqueueWindow<void>(id, () async {
        try { await _destroyPhysical(id, lifetime); } catch (_) {}
      });
    }
  }

  /// The web window the wearer last focused: what the assistant acts on
  /// while its own panel or the home view is in front.
  String? lastFocusedWebId;

  // A keyboard is owned by the active window, not merely a surviving
  // DOM field. Do not send keys to a background window after a click/open.
  void _clearTextForFocus(String id) {
    final target = input.focusedText.value;
    if (target == null) {
      _focusedTextWindow = null;
      return;
    }
    final owner = target.windowId == 'shell' ? focusedWindow?.id : target.windowId;
    if (owner == id) return;
    _focusedTextWindow = null;
    input.focusedText.value = null;
    input.keyboardHost?.hideKeyboard();
  }

  @override
  void focus(String id) {
    final w = byId(id);
    if (w == null) return;
    _clearTextForFocus(id);
    if (w.spec.kind == WindowKind.web) lastFocusedWebId = id;
    for (var i = 0; i < _windows.length; i++) {
      final x = _windows[i];
      _windows[i] = x.copyWith(focused: x.id == id, zOrder: x.id == id ? _nextZ++ : x.zOrder);
    }
    _events.add(WindowFocused(id));
    notifyListeners();
  }

  /// An anchor without a frame is around the wearer now (yaw and pitch in
  /// the world's directions, from the head's position): give it the frame
  /// that keeps it there in [mode].
  WindowAnchor _resolve(WindowAnchor a, AnchorMode mode) {
    if (a.frame != null) return a;
    final pose = currentPose;
    final around = RigidFrame.translation(pose.x, pose.y, pose.z);
    return a.copyWith(frame: storedFrameFor(mode, around, pose));
  }

  /// The window's anchor seen from the head now (world directions, from the
  /// head's position, no frame): where a grab starts from after walking.
  WindowAnchor? anchorFromHead(String id) {
    final w = byId(id);
    if (w == null) return null;
    final pose = currentPose;
    final f = worldFrameOf(w.anchorMode, w.anchor.frame, pose);
    final centre = f.apply(directionOfAngles(w.anchor.yaw, w.anchor.pitch)..scale(w.anchor.distanceM));
    final rel = centre - headPositionOf(pose);
    final (yaw, pitch) = anglesOf(rel);
    return WindowAnchor(yaw: yaw, pitch: pitch, distanceM: rel.length);
  }

  @override
  void move(String id, WindowAnchor anchor) {
    final w = byId(id);
    if (w == null) return;
    _replace(w.copyWith(anchor: _resolve(anchor, w.anchorMode)));
    _events.add(WindowMoved(id));
    notifyListeners();
  }

  /// Each window's last anchor mode by id, kept after the window closes so
  /// it opens again the same way. The app loads and saves it
  /// ([onModesChanged]).
  final Map<String, AnchorMode> rememberedModes = {};

  /// Called after a mode change with [rememberedModes], to persist them.
  void Function(Map<String, AnchorMode> modes)? onModesChanged;

  @override
  void setAnchorMode(String id, AnchorMode mode) {
    final w = byId(id);
    if (w == null) return;
    rememberedModes[id] = mode;
    if (w.anchorMode == mode) return;
    // The same place in the world now, in the new mode's frame.
    final pose = currentPose;
    final world = worldFrameOf(w.anchorMode, w.anchor.frame, pose);
    final anchor = w.anchor.copyWith(frame: storedFrameFor(mode, world, pose));
    _replace(w.copyWith(anchorMode: mode, anchor: anchor));
    _publishModes();
    _events.add(WindowAnchorModeChanged(id, mode, from: w.anchorMode));
    onModesChanged?.call(Map.unmodifiable(rememberedModes));
    notifyListeners();
  }

  void _publishModes() {
    anchorModes.value = {for (final w in _windows) w.id: w.anchorMode};
  }

  @override
  void nudge(String id, {double yaw = 0, double pitch = 0, double distanceM = 0}) {
    final w = byId(id);
    if (w == null) return;
    final a = w.anchor;
    // In the window's own frame (it stays where it was placed).
    move(
      id,
      WindowAnchor(
        yaw: a.yaw + yaw,
        pitch: (a.pitch + pitch).clamp(-1.2, 1.2),
        distanceM: (a.distanceM + distanceM).clamp(0.5, 4.0),
        frame: a.frame,
      ),
    );
  }

  @override
  void resize(String id, {required double widthM}) {
    final w = byId(id);
    if (w == null) return;
    _replace(w.copyWith(widthM: widthM.clamp(0.2, 2.5)));
    _events.add(WindowResized(id));
    notifyListeners();
  }

  @override
  void bringInFront(String id) {
    final (gy, gp) = currentGaze();
    final w = byId(id);
    if (w == null) return;
    move(id, WindowAnchor(yaw: gy, pitch: gp, distanceM: w.anchor.distanceM));
    focus(id);
  }

  @override
  Future<Uint8List?> screenshot(String id, {int maxSide = 1024, bool png = false}) async {
    final w = byId(id);
    if (w == null || !w.ready) return null;
    if (w.spec.kind == WindowKind.widget) {
      final sw = Stopwatch()..start();
      final bytes = await widgetScreenshot?.call(id, maxSide);
      lastScreenshotMs = sw.elapsedMilliseconds;
      return bytes;
    }
    if (w.spec.kind != WindowKind.web) return null;
    if (w.secureFieldFocused) return null;
    final sw = Stopwatch()..start();
    final bytes = await WebChannel.screenshot(id, maxSide: maxSide, png: png);
    lastScreenshotMs = sw.elapsedMilliseconds;
    return bytes;
  }

  int lastScreenshotMs = 0;
  int lastActionMs = 0;

  @override
  Future<InputResult> inject(String id, InputAction action) async {
    final lease = inputFence?.snapshot();
    if (!_admitted(lease)) return _inputClosed;
    final w = byId(id);
    if (w == null) return const InputResult(ok: false, error: 'unknown window');
    if (!w.ready) return InputResult.notReady;
    if (w.spec.kind == WindowKind.widget) return _injectWidget(w, action, lease);
    if (w.spec.kind == WindowKind.native) {
      if (_tagged) return const InputResult(ok:false,error:'external spatial input unavailable');
      return _injectNative(w, action, lease);
    }
    if (w.spec.kind != WindowKind.web) return const InputResult(ok: false, error: 'unknown window kind');
    final tagged = _tagged;
    final lifetime = _lifetimes[id];
    final wire = _wire(lease);
    if (tagged && (wire == null || !_physicalWeb(id,lifetime) || !_admitted(lease))) return _inputClosed;
    final sw = Stopwatch()..start();
    try {
      switch (action) {
        case TapAction(:final x, :final y):
          await WebChannel.tap(id, x.clamp(0, 1), y.clamp(0, 1), spatial:wire,generation:lifetime);
        case LongPressAction(:final x, :final y, :final ms):
          await WebChannel.tap(id, x.clamp(0, 1), y.clamp(0, 1), holdMs: ms, spatial:wire,generation:lifetime);
        case SwipeAction(:final x1, :final y1, :final x2, :final y2, :final ms):
          await WebChannel.swipe(id, x1, y1, x2, y2, ms: ms, spatial:wire,generation:lifetime);
        case ScrollAction(:final x, :final y, :final dx, :final dy):
          // The finger moves against the content direction.
          await WebChannel.swipe(id, x, y, (x - dx).clamp(0.02, 0.98), (y - dy).clamp(0.02, 0.98), ms: 350, spatial:wire,generation:lifetime);
        case TypeAction(:final text):
          if (w.secureFieldFocused) {
            // Typing into a password field is allowed; it is never read back.
          }
          final r = await WebChannel.type(id, text, spatial:wire,generation:lifetime);
          if (r == 'none') return InputResult(ok: false, error: 'no field is focused', latencyMs: sw.elapsedMilliseconds);
        case KeyAction(:final key):
          if (key == InputKey.home) return const InputResult(ok: false, error: 'home is a shell action');
          final r = await WebChannel.key(id, key.name, spatial:wire,generation:lifetime);
          if (r == 'none') return InputResult(ok: false, error: 'nothing focused', latencyMs: sw.elapsedMilliseconds);
        case NavigateAction(:final url):
          await WebChannel.navigate(id, url);
      }
      if (!_admitted(lease) || (tagged && !_physicalWeb(id,lifetime))) return _inputClosed;
      lastActionMs = sw.elapsedMilliseconds;
      return InputResult(ok: true, latencyMs: sw.elapsedMilliseconds);
    } catch (e) {
      return InputResult(ok: false, error: '$e', latencyMs: sw.elapsedMilliseconds);
    }
  }

  /// Native windows (Shizuku): the action becomes an `input -d` command run
  /// by the shell user on the window's virtual display.
  Future<InputResult> _injectNative(WindowState w, InputAction action, SpatialInputLease? lease) async {
    if (_tagged) return const InputResult(ok:false,error:'external spatial input unavailable');
    if (!_admitted(lease)) return _inputClosed;
    final sw = Stopwatch()..start();
    try {
      String? out;
      switch (action) {
        case TapAction(:final x, :final y):
          out = await ShizukuChannel.input(w.id, {'kind': 'tap', 'x': x, 'y': y});
        case LongPressAction(:final x, :final y, :final ms):
          out = await ShizukuChannel.input(w.id, {'kind': 'swipe', 'x1': x, 'y1': y, 'x2': x, 'y2': y, 'ms': ms});
        case SwipeAction(:final x1, :final y1, :final x2, :final y2, :final ms):
          out = await ShizukuChannel.input(w.id, {'kind': 'swipe', 'x1': x1, 'y1': y1, 'x2': x2, 'y2': y2, 'ms': ms});
        case ScrollAction(:final x, :final y, :final dx, :final dy):
          out = await ShizukuChannel.input(w.id, {'kind': 'swipe', 'x1': x, 'y1': y, 'x2': (x - dx).clamp(0.02, 0.98), 'y2': (y - dy).clamp(0.02, 0.98), 'ms': 350});
        case TypeAction(:final text):
          out = await ShizukuChannel.input(w.id, {'kind': 'text', 'text': text});
        case KeyAction(:final key):
          const codes = {
            InputKey.back: 4, InputKey.home: 3, InputKey.enter: 66, InputKey.tab: 61, InputKey.escape: 111,
            InputKey.up: 19, InputKey.down: 20, InputKey.left: 21, InputKey.right: 22, InputKey.playPause: 85,
            InputKey.backspace: 67, InputKey.space: 62,
          };
          out = await ShizukuChannel.input(w.id, {'kind': 'key', 'keycode': codes[key] ?? 0});
        case NavigateAction():
          return const InputResult(ok: false, error: 'not a web window');
      }
      if (!_admitted(lease)) return _inputClosed;
      lastActionMs = sw.elapsedMilliseconds;
      final failed = out != null && out.startsWith('error');
      return InputResult(ok: !failed, error: failed ? out : null, latencyMs: sw.elapsedMilliseconds);
    } catch (e) {
      return InputResult(ok: false, error: '$e', latencyMs: sw.elapsedMilliseconds);
    }
  }

  /// Widget windows: the action becomes pointer events on the window's
  /// place in the left eye, or keyboard text for the shell field.
  Future<InputResult> _injectWidget(WindowState w, InputAction action, SpatialInputLease? lease) async {
    if (!_admitted(lease)) return _inputClosed;
    final frame = contentRectOf(w.id);
    final sw = Stopwatch()..start();
    Offset at(double x, double y) => Offset(frame!.left + x.clamp(0, 1) * frame.width, frame.top + y.clamp(0, 1) * frame.height);
    bool onScreen(Offset p) => eyeSize == Size.zero || (p.dx >= 0 && p.dy >= 0 && p.dx < eyeSize.width && p.dy < eyeSize.height);
    try {
      switch (action) {
        case TapAction(:final x, :final y):
          if (frame == null || widgetTap == null) return const InputResult(ok: false, error: 'window not on screen');
          if (!onScreen(at(x, y))) return const InputResult(ok: false, error: 'the point is outside the view; move the window in front first');
          widgetTap!(at(x, y));
        case LongPressAction(:final x, :final y, :final ms):
          if (frame == null || widgetDrag == null) return const InputResult(ok: false, error: 'window not on screen');
          await widgetDrag!(at(x, y), at(x, y), ms);
        case SwipeAction(:final x1, :final y1, :final x2, :final y2, :final ms):
          if (frame == null || widgetDrag == null) return const InputResult(ok: false, error: 'window not on screen');
          if (!onScreen(at(x1, y1))) return const InputResult(ok: false, error: 'the point is outside the view; move the window in front first');
          await widgetDrag!(at(x1, y1), at(x2, y2), ms);
        case ScrollAction(:final x, :final y, :final dx, :final dy):
          if (frame == null || widgetDrag == null) return const InputResult(ok: false, error: 'window not on screen');
          if (!onScreen(at(x, y))) return const InputResult(ok: false, error: 'the point is outside the view; move the window in front first');
          await widgetDrag!(at(x, y), at((x - dx).clamp(0.02, 0.98), (y - dy).clamp(0.02, 0.98)), 350);
        case TypeAction(:final text):
          if (shellTypeHandler == null) return const InputResult(ok: false, error: 'no field');
          await shellTypeHandler!(text);
        case KeyAction(:final key):
          if (shellKeyHandler == null) return const InputResult(ok: false, error: 'no field');
          await shellKeyHandler!(key);
        case NavigateAction():
          return const InputResult(ok: false, error: 'not a web window');
      }
      if (!_admitted(lease)) return _inputClosed;
      lastActionMs = sw.elapsedMilliseconds;
      return InputResult(ok: true, latencyMs: sw.elapsedMilliseconds);
    } catch (e) {
      return InputResult(ok: false, error: '$e', latencyMs: sw.elapsedMilliseconds);
    }
  }

  @override
  Future<void> navigate(String id, String url) async {
    final w = byId(id);
    if (w == null || w.spec.kind != WindowKind.web) return;
    await WebChannel.navigate(id, url);
  }

  /// Wheel input is supported for the WebView texture. It must never become
  /// a delayed touch swipe competing with a click/drag. Native external
  /// windows currently expose only tap/swipe and deliberately ignore wheel.
  Future<void> mouseWheel(String id, Offset normalised, Offset delta) async {
    final lease = inputFence?.snapshot();
    if (!_admitted(lease)) return;
    final wire = _wire(lease);
    if (_tagged && wire == null) return;
    final w = byId(id);
    final lifetime = _lifetimes[id];
    if (w == null || !w.ready || w.textureId == null || w.spec.kind != WindowKind.web ||
        lifetime == null || !_ownsWindow(id, lifetime) || _physical[id]?.lifetime != lifetime ||
        !normalised.isFinite || !delta.isFinite || delta == Offset.zero) {
      return;
    }
    try {
      await WebChannel.mouseWheel(id, lifetime,
          normalised.dx.clamp(0.0, 1.0).toDouble(),
          normalised.dy.clamp(0.0, 1.0).toDouble(), delta.dx, delta.dy, spatial:wire);
    } catch (_) {
      // Closing the page or a rejected vendor wheel event is not fatal.
      // Never fall back to an asynchronous swipe.
    }
  }

  /// Raw touch from the hand on the window content: down, move, up, cancel.
  Future<void> contentTouch(String id, String action, Offset normalised, {
    bool moved = false, SpatialInputLease? ownerLease, Object? contactToken,
  }) async {
    final w = byId(id);
    if (w == null || !w.ready) return;
    final fence = inputFence;
    final tagged = fence?.legacy == false;
    final lease = tagged ? ownerLease : fence?.snapshot();
    if (action != 'cancel' && !_admitted(lease)) return;
    if (tagged && action == 'down' && contactToken == null) return;
    bool sameContact(SpatialInputLease? savedLease, Object? savedToken) =>
        !tagged || (contactToken != null && identical(savedToken, contactToken) &&
          identical(savedLease, ownerLease));
    if (!normalised.dx.isFinite || !normalised.dy.isFinite) {
      final native = _nativeTouches[id], web = _webTouches[id];
      if (!tagged || (native != null && sameContact(native.lease, native.token))) {
        _nativeTouches.remove(id);
      }
      if (tagged && web != null && sameContact(web.lease, web.token)) {
        await _cancelWebTouch(id);
      }
      return;
    }
    final point = Offset(normalised.dx.clamp(0, 1), normalised.dy.clamp(0, 1));
    if (w.spec.kind == WindowKind.web) {
      final previous = _webTouches[id];
      if (tagged) {
        if (action == 'cancel') {
          if (previous != null && sameContact(previous.lease,previous.token)) await _cancelWebTouch(id);
          return;
        }
        if (action == 'down') {
          if (previous != null || contactToken == null) return;
          final lifetime = _lifetimes[id];
          final wire = _wire(lease);
          if (!_physicalWeb(id,lifetime) || lifetime == null || wire == null || !_admitted(lease) ||
              _nextContactId >= 0xFFFFFFFFFFFF) {
            return;
          }
          final contact = (lifetime:lifetime,last:point,lease:lease,token:contactToken,
              wire:wire,contactId:++_nextContactId);
          _webTouches[id] = contact;
          // Retain the exact contact until a terminal native acknowledgement
          // or freeze/drain. A lost DOWN acknowledgement is not a proven no-op.
          await _sendTaggedWebTouch(id,action,point,wire,lifetime,contact.contactId,lease);
          return;
        }
        if ((action != 'move' && action != 'up') || previous == null ||
            previous.wire == null || previous.contactId == null ||
            !sameContact(previous.lease,previous.token) || !_physicalWeb(id,previous.lifetime) ||
            !_admitted(previous.lease)) {
          return;
        }
        final contact = (lifetime:previous.lifetime,last:point,lease:previous.lease,
            token:previous.token,wire:previous.wire,contactId:previous.contactId);
        _webTouches[id] = contact;
        // Do not remove before a successful terminal ACK. A delayed failure
        // must leave the original wire available to the exact native drain.
        final sent = await _sendTaggedWebTouch(id,action,point,contact.wire!,contact.lifetime,
            contact.contactId!,contact.lease);
        if (sent && action == 'up' && _webTouches[id] == contact) _webTouches.remove(id);
        return;
      }
      if (action == 'cancel') {
        _webTouches.remove(id);
        await _sendTrackedWebCancel(id, point);
        return;
      } else if (action == 'down') {
        final lifetime = _lifetimes[id];
        if (lifetime != null) _webTouches[id] = (lifetime: lifetime, last: point, lease: lease, token: contactToken, wire:null, contactId:null);
      } else if (action == 'move' || action == 'up') {
        if (action == 'up') {
          _webTouches.remove(id);
        } else if (previous != null) {
          _webTouches[id] = (lifetime: previous.lifetime, last: point, lease: previous.lease, token: previous.token, wire:null, contactId:null);
        }
      }
      await WebChannel.touch(id, action, point.dx, point.dy);
    } else if (w.spec.kind == WindowKind.native) {
      if (tagged) return; // Tagged external injection is explicitly unavailable.
      // Shizuku has no raw cancellation. Only a still-owned released
      // contact may submit a complete native tap/swipe.
      if (action == 'down') {
        final lifetime = _lifetimes[id];
        if (lifetime != null) {
          _nativeTouches[id] = (lifetime: lifetime, from: point,
            clock: Stopwatch()..start(), lease: lease, token: contactToken);
        }
      } else if (action == 'cancel') {
        final press = _nativeTouches[id];
        if (press != null && sameContact(press.lease, press.token)) _nativeTouches.remove(id);
      } else if (action == 'up') {
        final press = _nativeTouches[id];
        if (press == null || !sameContact(press.lease, press.token) ||
            !_ownsWindow(id, press.lifetime) || !_admitted(press.lease)) {
          return;
        }
        _nativeTouches.remove(id);
        final ms = press.clock.elapsedMilliseconds;
        if (moved) {
          await _injectNative(w, SwipeAction(press.from.dx, press.from.dy, point.dx, point.dy, ms: ms.clamp(100,1500)), press.lease);
        } else if (ms >= 500) {
          await _injectNative(w, LongPressAction(point.dx, point.dy, ms: ms.clamp(500,1500)), press.lease);
        } else {
          await _injectNative(w, TapAction(point.dx, point.dy), press.lease);
        }
      }
    }
  }

  Future<bool> _sendTaggedWebTouch(String id,String action,Offset point,
      SpatialWire wire,int lifetime,int contactId,SpatialInputLease? lease) async {
    try {
      await WebChannel.touch(id,action,point.dx,point.dy,spatial:wire,
          generation:lifetime,contactId:contactId);
      return true;
    } catch (_) {
      // A rejected or lost native acknowledgement cannot prove the old
      // contact was cancelled. Keep its original stamp for exact drain.
      // If the old record was already drained, don't poison a newer lease.
      final current = _webTouches[id];
      if (current != null && current.contactId == contactId && identical(current.lease,lease)) {
        _webCancelFailed = true;
        final fence = inputFence;
        if (fence != null && identical(fence.lease,lease) && !fence.closed) {
          fence.beginFreeze();
        }
      }
      return false;
    }
  }

  Future<void> _cancelWebTouch(String id) async {
    final contact = _webTouches.remove(id);
    if (contact == null || !_ownsWindow(id, contact.lifetime)) return;
    await _sendTrackedWebCancel(id, contact.last, wire:contact.wire,
        lifetime:contact.lifetime, contactId:contact.contactId);
  }

  Future<void> _sendTrackedWebCancel(String id, Offset point, {
    SpatialWire? wire,int? lifetime,int? contactId,
  }) async {
    final pending = WebChannel.touch(id, 'cancel', point.dx, point.dy,
        spatial:wire,generation:lifetime,contactId:contactId)
        .then<bool>((_) => true, onError: (Object _, StackTrace _) => false);
    _webCancelPending.add(pending);
    try {
      if (!await pending) {
        // A missing raw CANCEL is not evidence of a drained native contact.
        // Keep uncertainty until a future explicit native barrier resolves it.
        _webCancelFailed = true;
        throw StateError('raw WebView cancel failed');
      }
    } finally {
      _webCancelPending.remove(pending);
    }
  }

  /// Flutter raw contact retirement only. Scheduled native gestures and
  /// already queued shell commands still require distinct native barriers.
  Future<bool> drainSpatial(SpatialInputLease lease) async {
    final fence = inputFence;
    if (fence == null || !fence.ownsClosed(lease)) return false;
    _nativeTouches.clear();
    try {
      for (final id in _webTouches.keys.toList()) {
        if (!fence.ownsClosed(lease)) return false;
        await _cancelWebTouch(id);
      }
      // A parallel or superseded Dart drain may already have removed its
      // raw contact from the map but still be waiting for native CANCEL.
      while (_webCancelPending.isNotEmpty) {
        final results = await Future.wait(_webCancelPending.toList());
        if (results.any((ok) => !ok)) _webCancelFailed = true;
        if (!fence.ownsClosed(lease)) return false;
      }
      return fence.ownsClosed(lease) && _webTouches.isEmpty && !_webCancelFailed;
    } catch (_) {
      return false;
    }
  }

  /// Resolve a failed raw CANCEL only after an exact successful native
  /// Web barrier (including all raw/scheduled contacts) is acknowledged.
  bool resolveNativeCancel(SpatialInputLease lease) {
    if (inputFence?.ownsClosed(lease) != true || _webCancelPending.isNotEmpty) return false;
    _webCancelFailed = false;
    _webTouches.clear();
    _nativeTouches.clear();
    return true;
  }

  void _onWebEvent(Map<String, dynamic> e) {
    final id = e['id'];
    final lifetime = e['generation'];
    if (id is! String || lifetime is! int || !_ownsWindow(id, lifetime)) return;
    final w = byId(id);
    if (w == null || w.spec.kind != WindowKind.web) return;
    switch (e['event']) {
      case 'started':
        _replace(w.copyWith(loading: true, pageUrl: e['url'] as String?, secureFieldFocused: false));
        if (_focusedTextWindow == id) _blur(id);
        _events.add(WindowNavigated(id, url: e['url'] as String?));
      case 'finished':
        _replace(w.copyWith(loading: false, pageUrl: e['url'] as String?, pageTitle: e['title'] as String?));
        _events.add(WindowNavigated(id, url: e['url'] as String?, title: e['title'] as String?));
      case 'visible':
        // The page's first pixels (onPageCommitVisible): the window shows it.
        if (!w.pageVisible) {
          _replace(w.copyWith(pageVisible: true));
          notifyListeners();
        }
      case 'title':
        _replace(w.copyWith(pageTitle: e['title'] as String?, pageUrl: e['url'] as String?));
        _events.add(WindowNavigated(id, url: e['url'] as String?, title: e['title'] as String?));
      case 'progress':
        final p = (e['progress'] as num?)?.toInt() ?? 100;
        _replace(w.copyWith(loading: p < 100));
      case 'rendererGone':
        // _ownsWindow above validates the renderer's exact generation.
        // Closing synchronously retires the logical lifetime; the queued
        // physical cleanup is idempotent and opening from Home recreates it.
        _events.add(WindowError(id, e['message'] as String? ?? 'Web renderer stopped'));
        unawaited(close(id));
        return;
      case 'error':
        _events.add(WindowError(id, e['message'] as String? ?? 'page error'));
      case 'focus':
        final secure = e['secure'] == true;
        _replace(w.copyWith(secureFieldFocused: secure));
        // Keep secure-state metadata for privacy, but an asynchronous
        // background focus event cannot take the active keyboard.
        if (!w.focused) break;
        final b = e['bounds'];
        final target = TextTarget(
          windowId: id,
          kind: _kind(e['kind'] as String?),
          secure: secure,
          placeholder: e['placeholder'] as String?,
          value: secure ? null : e['value'] as String?,
          bounds: b is List && b.length == 4
              ? Rect.fromLTRB(
                  (b[0] as num).toDouble(), (b[1] as num).toDouble(), (b[2] as num).toDouble(), (b[3] as num).toDouble())
              : null,
          language: (e['language'] as String?)?.isNotEmpty == true ? e['language'] as String : 'en',
        );
        _focusedTextWindow = id;
        input.focusedText.value = target;
        input.keyboardHost?.showKeyboard(target);
      case 'blur':
        _replace(w.copyWith(secureFieldFocused: false));
        if (_focusedTextWindow == id) _blur(id);
    }
    notifyListeners();
  }

  void _blur(String id) {
    _focusedTextWindow = null;
    input.focusedText.value = null;
    input.keyboardHost?.hideKeyboard();
  }

  TextTargetKind _kind(String? k) => switch (k) {
        'email' => TextTargetKind.email,
        'password' => TextTargetKind.password,
        'number' => TextTargetKind.number,
        'search' => TextTargetKind.search,
        'url' => TextTargetKind.url,
        'textarea' => TextTargetKind.textarea,
        'contentEditable' => TextTargetKind.contentEditable,
        _ => TextTargetKind.text,
      };

  /// The rectangle the window's content (the texture or the widget) paints
  /// in, in left eye px: the smallest content region the chrome recorded,
  /// which sits below the chrome's title row; the whole frame when none was
  /// recorded. Screenshots are taken of this box, so actions and hits map
  /// over it.
  Rect? contentRectOf(String id) {
    final frame = registry?.frames[id];
    if (frame == null || registry == null) return frame;
    Rect? best;
    for (final r in registry!.of(id)) {
      if (r.kind != WindowRegionKind.content) continue;
      if (best == null || r.rect.width * r.rect.height < best.width * best.height) best = r.rect;
    }
    return best ?? frame;
  }

  /// The window whose frame holds [eyePoint] (left eye px), front first.
  WindowHit? hitTest(Offset eyePoint, RegionRegistry registry) {
    final ordered = windows.reversed;
    for (final w in ordered) {
      final frame = registry.frames[w.id];
      if (frame == null) continue;
      // The chrome's bar and handles sit outside the content frame.
      if (!frame.contains(eyePoint) && !registry.of(w.id).any((r) => r.rect.contains(eyePoint))) continue;
      WindowRegionKind kind = WindowRegionKind.content;
      String? tag;
      Rect? regionRect;
      for (final r in registry.of(w.id)) {
        if (r.rect.contains(eyePoint)) {
          // The smallest region wins: a button inside the bar over the bar.
          if (regionRect == null || r.rect.width * r.rect.height < regionRect.width * regionRect.height) {
            regionRect = r.rect;
            kind = r.kind;
            tag = r.tag;
          }
        }
      }
      final content = contentRectOf(w.id) ?? frame;
      final within = Offset(
        ((eyePoint.dx - content.left) / math.max(1, content.width)).clamp(0, 1),
        ((eyePoint.dy - content.top) / math.max(1, content.height)).clamp(0, 1),
      );
      return WindowHit(windowId: w.id, region: kind, contentPoint: within, regionTag: tag);
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    _lifetimes.clear();
    _nativeTouches.clear();
    _webTouches.clear();
    // Existing and pending native resources are reclaimed on their own
    // per-ID queues; no callbacks may publish into the disposed manager.
    for (final entry in _physical.entries.toList()) {
      unawaited(_enqueueWindow<void>(entry.key, () async {
        try { await _destroyPhysical(entry.key, entry.value.lifetime); } catch (_) {}
      }));
    }
    _webEvents?.cancel();
    _events.close();
    super.dispose();
  }
}

class _KeyboardRouter implements KeyboardInput {
  _KeyboardRouter(this.wm);
  final WindowManagerImpl wm;

  @override
  Future<void> typeText(String text) async {
    final t = wm.input.focusedText.value;
    if (t == null) return;
    if (t.windowId == 'shell') {
      await wm.shellTypeHandler?.call(text);
    } else {
      await wm.inject(t.windowId, InputAction.type(text));
    }
  }

  @override
  Future<void> key(InputKey key) async {
    final t = wm.input.focusedText.value;
    if (t == null) return;
    if (key == InputKey.escape) {
      await dismiss();
      return;
    }
    if (t.windowId == 'shell') {
      await wm.shellKeyHandler?.call(key);
    } else {
      await wm.inject(t.windowId, InputAction.key(key));
    }
  }

  @override
  Future<void> dismiss() async {
    final t = wm.input.focusedText.value;
    if (t == null || wm._disposed) return;
    if (t.windowId != 'shell') {
      await wm.inject(t.windowId, const InputAction.key(InputKey.escape));
    }
    // A new focus event may have arrived while Escape was in flight.
    // Even the same window can now own a different TextTarget.
    if (!wm._disposed && identical(wm.input.focusedText.value, t)) {
      wm._blur(t.windowId);
    }
  }
}
