import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../core/input.dart';
import '../core/spatial_input_fence.dart';
import '../core/window_manager.dart';
import 'scene.dart';
import 'spatial_pointer_dispatch.dart';
import 'ray_caster.dart';
import 'lens_eye.dart';
import '../app/perf_sweep.dart' show PerfOverrides;

/// Intercept the platform mouse before hit testing. Replaying it from a
/// Listener would make a left-eye click reach its target twice.
class OrionBinding extends WidgetsFlutterBinding {
  static MouseInputRouter? mouseRouter;
  static SpatialPointerDispatch? spatialDispatch;

  // The future full geometry coordinator must also drain hands, window
  // interactions and native channels before acknowledging Flutter drain.
  static Future<bool> drainPhysicalPointers(SpatialInputLease lease) async {
    final ledger = spatialDispatch;
    if (ledger == null) return false;
    final mouse = mouseRouter;
    final done = await ledger.drain(lease, cancelMouse: () {
      if (identical(mouseRouter, mouse)) mouse?.cancel();
    });
    return done && identical(spatialDispatch, ledger);
  }

  @override
  void handlePointerEvent(PointerEvent event) {
    final ledger = spatialDispatch;
    if (ledger != null) {
      ledger.route(event, super.handlePointerEvent, mouse: mouseRouter?.route);
      return;
    }
    if (mouseRouter?.route(event, super.handlePointerEvent) == true) return;
    super.handlePointerEvent(event);
  }
}

/// Use the whole physical desktop width as one continuous mouse workspace.
/// Both eyes see the same cursor; a native head-locked control is dispatched
/// in the lower Flutter row, not to the virtual window behind it.
class MouseInputRouter {
  MouseInputRouter({
    required this.hub,
    required this.registry,
    required this.scene,
    required this.nativeLayout,
    this.idleTimeout = const Duration(seconds: 20),
  });

  final InputHub hub;
  final RegionRegistry registry;
  final SceneGeometry Function() scene;
  final bool Function() nativeLayout;
  final Duration idleTimeout;
  Timer? _idle;
  int? _device, _heldPointer;
  int _viewId = 0;
  final Set<int> _added = {};
  Offset? _last;
  bool _heldLocked = false;
  bool _layoutWasNative = false;
  Size? _eyeWas;
  void Function(PointerEvent)? _dispatch;
  final ValueNotifier<({Offset position, Offset rightPosition, bool locked, bool pressed})?> cursor =
      ValueNotifier(null);

  bool route(PointerEvent e, void Function(PointerEvent) send) {
    // Hand/gaze/assistant synthetic mouse pointers use reserved device IDs.
    if (e.kind != PointerDeviceKind.mouse || e.device >= 9000) {
      if (e.kind == PointerDeviceKind.touch && e.device < 9000 &&
          e is PointerDownEvent && hub.mouseActive.value) {
        cancel();
      }
      return false;
    }
    final s = scene();
    if (s.eyeSize.isEmpty || !e.position.isFinite) return false;
    final native = nativeLayout();
    if (_heldPointer != null &&
        (_eyeWas != s.eyeSize || _layoutWasNative != native)) {
      cancel();
      if (e is! PointerHoverEvent && e is! PointerScrollEvent) return true;
    }
    _eyeWas = s.eyeSize;
    _layoutWasNative = native;
    if (_device != null && _device != e.device && _heldPointer != null) {
      // One mouse contact owns the drag until up/cancel.
      return true;
    }
    final width = s.eyeSize.width;
    final height = s.eyeSize.height;
    final p = Offset((e.position.dx / (s.stereo ? 2 : 1)).clamp(0.0, width - 0.001).toDouble(),
        e.position.dy.clamp(0.0, height - 0.001).toDouble());
    // In the Flutter lens path convert displayed coordinates to the
    // unwarped drawing. Native's shader applies the same viewer correction.
    final warp = s.warp(true);
    final warped = warp != null && PerfOverrides.lensPass &&
        (native || LensEye.active);
    final q = warped ? warp.sourceFor(p) : p;
    // The lens shader paints black outside its screen band and where the
    // inverse-warp source is outside the drawing. Never convert those
    // invisible coordinates into a hit at the edge of a real window.
    // Lifecycle events still have to reach the established contact owner.
    final eye = Offset.zero & s.eyeSize;
    if (warped && (!s.band(true).contains(p) || !q.isFinite || !eye.contains(q)) &&
        e is! PointerAddedEvent && e is! PointerRemovedEvent && e is! PointerCancelEvent) {
      // Leaving the visible surface during a drag cancels, rather than
      // completing a click on a target the wearer can no longer see.
      if (_heldPointer != null) cancel();
      _activate(e.device);
      const offscreen = Offset(-1, -1);
      if (_added.add(e.device)) {
        send(PointerAddedEvent(timeStamp: e.timeStamp, device: e.device,
            kind: e.kind, position: offscreen, viewId: e.viewId));
      }
      send(PointerHoverEvent(timeStamp: e.timeStamp, device: e.device,
          kind: e.kind, position: offscreen,
          delta: _last == null ? Offset.zero : offscreen - _last!, viewId: e.viewId));
      _last = offscreen;
      _viewId = e.viewId;
      _dispatch = send;
      cursor.value = null;
      return true;
    }
    final pos = Offset(q.dx.clamp(0.0, width - 0.001).toDouble(),
        q.dy.clamp(0.0, height - 0.001).toDouble());
    final locked = native && (_heldPointer != null ? _heldLocked :
        registry.headLocked.values.any((box) => box()?.contains(
            pos + Offset(0, height)) ?? false));
    final target = pos + (locked ? Offset(0, height) : Offset.zero);
    final delta = _last == null ? Offset.zero : target - _last!;
    final ts = e.timeStamp;
    late final PointerEvent out;
    switch (e) {
      case PointerAddedEvent():
        if (!_added.add(e.device)) return true;
        out = PointerAddedEvent(timeStamp: ts, device: e.device, kind: e.kind, position: target, viewId: e.viewId);
      case PointerRemovedEvent():
        if (_device == e.device) {
          cancel();
          return true;
        }
        if (!_added.remove(e.device)) return true;
        out = PointerRemovedEvent(timeStamp: ts, device: e.device, kind: e.kind, position: target, viewId: e.viewId);
      case PointerDownEvent():
        if (_heldPointer != null || e.buttons != kPrimaryMouseButton) return true;
        _activate(e.device);
        _heldPointer = e.pointer;
        _heldLocked = locked;
        out = PointerDownEvent(timeStamp: ts, pointer: e.pointer, device: e.device, kind: e.kind, position: target, buttons: kPrimaryMouseButton, viewId: e.viewId);
      case PointerMoveEvent():
        if (_heldPointer != e.pointer || _device != e.device) return true;
        if ((e.buttons & kPrimaryMouseButton) == 0) {
          cancel();
          return true;
        }
        _activate(e.device);
        out = PointerMoveEvent(timeStamp: ts, pointer: e.pointer, device: e.device, kind: e.kind, position: target, delta: delta, buttons: kPrimaryMouseButton, viewId: e.viewId);
      case PointerUpEvent():
        if (_heldPointer != e.pointer || _device != e.device) return true;
        _heldPointer = null;
        _activate(e.device);
        out = PointerUpEvent(timeStamp: ts, pointer: e.pointer, device: e.device, kind: e.kind, position: target, viewId: e.viewId);
      case PointerCancelEvent():
        if (_heldPointer == e.pointer && _device == e.device) cancel();
        return true;
      case PointerHoverEvent():
        if (_heldPointer != null || e.buttons != 0) return true;
        _activate(e.device);
        out = PointerHoverEvent(timeStamp: ts, device: e.device, kind: e.kind, position: target, delta: delta, viewId: e.viewId);
      case PointerScrollEvent():
        if (_heldPointer != null) return true;
        _activate(e.device);
        out = PointerScrollEvent(timeStamp: ts, device: e.device, kind: e.kind, position: target, scrollDelta: e.scrollDelta, viewId: e.viewId);
      default:
        return true;
    }
    if (e is! PointerRemovedEvent && e is! PointerAddedEvent) {
      if (_added.add(e.device)) {
        send(PointerAddedEvent(timeStamp: ts, device: e.device, kind: e.kind, position: target, viewId: e.viewId));
      }
      _last = target;
      _viewId = e.viewId;
      _dispatch = send;
      var right = pos + s.headLocked(false, 0, 0) - s.headLocked(true, 0, 0);
      if (s.stereo && !locked) {
        final (o, d) = RayCaster.eyeRay(s, pos, registry.drawnPose);
        final hit = RayCaster.cast(o, d, registry, s);
        if (hit.hit != null) right = s.projectWorld(false, hit.point, registry.drawnPose) ?? right;
      }
      cursor.value = (position: pos, rightPosition: right, locked: locked, pressed: _heldPointer != null);
    }
    send(out);
    return true;
  }

  void _activate(int device) {
    if (_device != null && _device != device) cancel();
    _device = device;
    hub.mouseActive.value = true;
    _idle?.cancel();
    _idle = Timer(idleTimeout, () {
      if (_heldPointer == null) cancel();
    });
  }

  /// End rather than release: a lost drag must not become a click.
  void cancel() {
    _idle?.cancel();
    _idle = null;
    final pointer = _heldPointer;
    final device = _device;
    _heldPointer = null;
    _device = null;
    if (pointer != null && device != null && _last != null) {
      _dispatch?.call(PointerCancelEvent(pointer: pointer, device: device,
          kind: PointerDeviceKind.mouse, position: _last!, viewId: _viewId));
    }
    if (device != null && _last != null && _added.remove(device)) {
      _dispatch?.call(PointerRemovedEvent(device: device,
          kind: PointerDeviceKind.mouse, position: _last!, viewId: _viewId));
    }
    _last = null;
    cursor.value = null;
    hub.mouseActive.value = false;
  }

  void dispose() {
    cancel();
    cursor.dispose();
  }
}

/// Install the router only while the shell is mounted. Native split layout
/// changes and app backgrounding cancel the old contact before resuming.
class MouseInputScope extends StatefulWidget {
  const MouseInputScope({super.key, required this.hub, required this.registry,
    required this.scene, required this.nativeLayout, required this.child, this.inputFence});
  final InputHub hub;
  final RegionRegistry registry;
  final SceneGeometry Function() scene;
  final bool nativeLayout;
  final Widget Function(MouseInputRouter router) child;
  final SpatialInputFence? inputFence;

  @override
  State<MouseInputScope> createState() => _MouseInputScopeState();
}

class _MouseInputScopeState extends State<MouseInputScope> with WidgetsBindingObserver {
  late final MouseInputRouter router;
  SpatialPointerDispatch? _ledger;

  void _onFence() {
    final fence = widget.inputFence;
    if (fence == null || !fence.closed) return;
    final lease = fence.lease;
    // Closing is synchronous, but dispatching CANCEL inside an existing
    // GestureBinding hit test can re-enter widgets that are still handling
    // the old event. The coordinator waits for an explicit drain.
    final ledger = _ledger;
    if (ledger != null) {
      unawaited(ledger.drain(lease, cancelMouse: () {
        if (mounted && identical(_ledger, ledger)) router.cancel();
      }));
      // This only drains the binding/physical mouse. Hand/window/bridge
      // drains will be acknowledged by their complete coordinator later.
    }
  }

  @override
  void initState() {
    super.initState();
    router = MouseInputRouter(hub: widget.hub, registry: widget.registry,
      scene: () => widget.scene(), nativeLayout: () => widget.nativeLayout);
    OrionBinding.mouseRouter = router;
    final fence = widget.inputFence;
    if (fence != null) {
      _ledger = SpatialPointerDispatch(fence);
      OrionBinding.spatialDispatch = _ledger;
      fence.addListener(_onFence);
      if (fence.closed) _onFence();
    }
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(covariant MouseInputScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.inputFence, widget.inputFence)) return;
    oldWidget.inputFence?.removeListener(_onFence);
    oldWidget.inputFence?.invalidateTagged();
    final previous = _ledger;
    if (identical(OrionBinding.spatialDispatch, previous)) OrionBinding.spatialDispatch = null;
    if (previous != null) {
      scheduleMicrotask(() {
        if (mounted) router.cancel();
        if (!previous.fence.legacy) previous.cancelAll();
      });
    }
    final fence = widget.inputFence;
    _ledger = fence == null ? null : SpatialPointerDispatch(fence);
    OrionBinding.spatialDispatch = _ledger;
    fence?.addListener(_onFence);
    if (fence?.closed == true) _onFence();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      widget.inputFence?.invalidateTagged();
      router.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (identical(OrionBinding.mouseRouter, router)) OrionBinding.mouseRouter = null;
    widget.inputFence?.removeListener(_onFence);
    final ledger = _ledger;
    if (identical(OrionBinding.spatialDispatch, ledger)) OrionBinding.spatialDispatch = null;
    router.dispose();
    if (ledger != null && !ledger.fence.legacy) scheduleMicrotask(() => ledger.cancelAll());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(cursor: SystemMouseCursors.none,
      opaque: false, child: widget.child(router));
}

/// A cursor in the drawing coordinates, not the Android OS cursor. Its
/// right-eye copy has the same stereo offset as the head-locked UI.
class MouseCursorLayer extends StatelessWidget {
  const MouseCursorLayer({super.key, required this.router, required this.scene,
    required this.isLeft, this.locked = false});
  final MouseInputRouter router;
  final SceneGeometry scene;
  final bool isLeft, locked;

  @override
  Widget build(BuildContext context) => IgnorePointer(child: ValueListenableBuilder(
    valueListenable: router.cursor,
    builder: (_, cursor, _) {
      if (cursor == null || cursor.locked != locked) return const SizedBox.shrink();
      final p = isLeft ? cursor.position : cursor.rightPosition;
      return CustomPaint(painter: _MouseCursorPainter(p, cursor.pressed));
    },
  ));
}

class _MouseCursorPainter extends CustomPainter {
  const _MouseCursorPainter(this.pos, this.pressed);
  final Offset pos;
  final bool pressed;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawCircle(pos, 7, Paint()..color = const Color(0xff000000));
    canvas.drawCircle(pos, 5, Paint()..color = pressed
        ? const Color(0xff42d9ff) : const Color(0xffffffff));
  }
  @override
  bool shouldRepaint(_MouseCursorPainter oldDelegate) =>
      oldDelegate.pos != pos || oldDelegate.pressed != pressed;
}
