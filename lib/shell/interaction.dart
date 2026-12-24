import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import '../core/hand_geometry.dart';
import '../core/input.dart';
import '../core/spatial_input_fence.dart';
import '../core/window_manager.dart';
import '../windows/window_manager_impl.dart';
import 'ray_caster.dart';
import 'scene.dart';

/// What a held press follows: the pointer of a press on a window keeps
/// meeting that window's plane (a drag on the content, a resize), or the
/// sphere its grab point lies on (a window being moved), even when the hand
/// leaves the window's bounds.
sealed class PressCapture {
  const PressCapture();
}

class PlaneCapture extends PressCapture {
  const PlaneCapture(this.plane);
  final WorldPlane plane;
}

class SphereCapture extends PressCapture {
  const SphereCapture(this.radius);
  final double radius;
}

/// What a press on a window's chrome region does: one press at a time, as in
/// Orion MR's press machine. A press on the bar or the grab handle moves the
/// window in the room (it keeps its distance and keeps facing the wearer,
/// and the grabbed point stays under the pointer); on close it closes on
/// release if still there; on resize it scales about the window's centre so
/// the grabbed corner follows the pointer in the window's plane; on content
/// it goes to the page as a touch; on a field it asks for the keyboard.
///
/// The geometry runs on the pointer's left eye px: the px is turned back
/// into the left eye's ray with the pose the frame was drawn with and met
/// with the window's plane, so a hand, a phone touch and the assistant all
/// move windows the same way.
class WindowInteraction implements RegionPointerHandler {
  WindowInteraction({required this.windows, required this.hub, required this.scene, this.registry, this.inputFence});

  final WindowManagerImpl windows;
  final InputHub hub;
  final SpatialInputFence? inputFence;
  SpatialInputLease? _contactLease;
  Object? _contactToken;
  Duration _downStamp = Duration.zero;
  Offset _lastContent = Offset.zero;
  final Set<Future<bool>> _pendingCancels = {};
  bool _cancelFailed = false;
  SceneGeometry Function() scene;

  /// The drawn planes and pose; without them a move falls back to angles
  /// from the px delta.
  RegionRegistry? registry;

  static const double slopPx = 6;

  /// Windows that a pinch held still on their content picks up (the Home
  /// View has no bar): after [holdGrabMs] without moving, the press becomes
  /// a grab and moves the window like its bar would.
  static const Set<String> holdGrabWindows = {'home'};
  static const int holdGrabMs = 450;
  Timer? _holdTimer;

  String? _windowId;
  WindowRegionKind? _kind;
  int? _pointer;
  Object? _regionSource;
  Offset _start = Offset.zero;
  Offset _last = Offset.zero;
  WindowAnchor? _anchorAtStart;
  double _widthAtStart = 0;
  bool _moved = false;
  bool _contentDown = false;

  // The grabbed point in the window's plane (metres from its centre) and
  // its distance from the head, for moves; the plane at the press for
  // resizes and content drags.
  double _grabX = 0, _grabY = 0;
  WorldPlane? _planeAtStart;
  Vector3? _resizeStart;
  double _pushM = 0;

  bool _admitted(SpatialInputLease? lease) =>
      inputFence == null || inputFence!.admits(lease);

  @override
  void regionPointer(String windowId, WindowRegionKind kind, String? tag, PointerEvent e, Size regionSize, {Object? source}) {
    if (e is! PointerCancelEvent && inputFence?.permits() == false) return;
    switch (e) {
      case PointerScrollEvent():
        final lease = inputFence?.snapshot();
        if (!_admitted(lease)) return;
        // Flutter Scrollables resolve their own signals. Only a live web
        // texture uses the dedicated generic-motion wheel path. Shizuku has
        // no wheel primitive and must not emulate one with asynchronous touches.
        final w = windows.byId(windowId);
        if (kind != WindowRegionKind.content || e.kind != PointerDeviceKind.mouse ||
            _pointer != null || w?.spec.kind != WindowKind.web ||
            regionSize.isEmpty || !e.scrollDelta.isFinite || e.scrollDelta == Offset.zero) {
          return;
        }
        GestureBinding.instance.pointerSignalResolver.register(e, (event) {
          if (!_admitted(lease)) return;
          final signal = event as PointerScrollEvent;
          final at = _normalised(signal, regionSize);
          unawaited(windows.mouseWheel(windowId, at, signal.scrollDelta));
        });
      case PointerDownEvent():
        if (_pointer != null) return; // one press at a time
        final lease = inputFence?.snapshot();
        if (!_admitted(lease)) return;
        _contactLease = lease;
        _contactToken = Object();
        _downStamp = e.timeStamp;
        _pointer = e.pointer;
        _regionSource = source;
        _windowId = windowId;
        _kind = kind;
        _start = e.position;
        _last = e.position;
        _moved = false;
        _pushM = 0;
        final w = windows.byId(windowId);
        // Seen from where the head is now (the wearer may have walked since the
        // window was placed): the grab keeps its true distance.
        _anchorAtStart = windows.anchorFromHead(windowId) ?? w?.anchor;
        _widthAtStart = w?.widthM ?? 0.5;
        _planeAtStart = registry?.planes[windowId];
        final hit = _hitOnStartPlane(e.position);
        _grabX = hit?.lx ?? 0;
        _grabY = hit?.ly ?? 0;
        _resizeStart = hit == null ? null : Vector3(hit.lx, hit.ly, 0);
        windows.focus(windowId);
        if (kind == WindowRegionKind.content && holdGrabWindows.contains(windowId)) {
          _holdTimer?.cancel();
          final pointer = e.pointer;
          _holdTimer = Timer(const Duration(milliseconds: holdGrabMs), () {
            if (!_admitted(lease) || _pointer != pointer || _moved ||
                _kind != WindowRegionKind.content) {
              return;
            }
            _kind = WindowRegionKind.grab;
          });
        }
        if (kind == WindowRegionKind.content) {
          _contentDown = true;
          _lastContent = _normalised(e, regionSize);
          _sendContent(windowId, 'down', _lastContent);
        } else if (kind == WindowRegionKind.field) {
          hub.focusedText.value = TextTarget(windowId: 'shell', kind: TextTargetKind.flutterField, secure: false, placeholder: tag);
          hub.keyboardHost?.showKeyboard(hub.focusedText.value!);
        }
      case PointerMoveEvent():
        if (!_admitted(_contactLease) || (inputFence?.legacy == false && e.timeStamp < _downStamp)) return;
        // Flutter forwards the event to every listener in its hit path. Only
        // the region that received down owns this pointer and its local space.
        if (e.pointer != _pointer || windowId != _windowId ||
            !identical(source, _regionSource)) {
          return;
        }
        final delta = e.position - _last;
        _last = e.position;
        if ((e.position - _start).distance > slopPx) _moved = true;
        switch (_kind) {
          case WindowRegionKind.bar || WindowRegionKind.grab:
            if (!_moved) return;
            _moveTo(windowId, e.position, delta);
          case WindowRegionKind.resize:
            _resizeTo(windowId, e.position);
          case WindowRegionKind.content:
            if (_contentDown) {
              _lastContent = _normalised(e, regionSize);
              _sendContent(windowId, 'move', _lastContent);
            }
          default:
            break;
        }
      case PointerUpEvent():
        if (!_admitted(_contactLease) || (inputFence?.legacy == false && e.timeStamp < _downStamp)) return;
        // Flutter forwards the event to every listener in its hit path. Only
        // the region that received down owns this pointer and its local space.
        if (e.pointer != _pointer || windowId != _windowId ||
            !identical(source, _regionSource)) {
          return;
        }
        if (_kind == WindowRegionKind.content && _contentDown) {
          _sendContent(windowId, 'up', _normalised(e, regionSize), moved: _moved);
        } else if (_kind == WindowRegionKind.close && !_moved) {
          windows.close(windowId);
        }
        _reset();
      case PointerCancelEvent():
        // Flutter forwards the event to every listener in its hit path. Only
        // the region that received down owns this pointer and its local space.
        if (e.pointer != _pointer || windowId != _windowId ||
            !identical(source, _regionSource)) {
          return;
        }
        _lastContent = _normalised(e, regionSize);
        // A moved window stays where it was taken (no snap back). CANCEL
        // is not an UP, even if the content hold became a grab.
        unawaited(cancelActive());
      default:
        break;
    }
  }

  PlaneHit? _hitOnStartPlane(Offset px) {
    final plane = _planeAtStart;
    final reg = registry;
    if (plane == null || reg == null) return null;
    final (o, d) = RayCaster.eyeRay(scene(), px, reg.drawnPose);
    return plane.intersect(o, d);
  }

  /// The grabbed point's distance from the head.
  double get _grabRadius {
    final a = _anchorAtStart;
    if (a == null) return 1.2;
    final r = _pushedDistance(a);
    return math.sqrt(r * r + _grabX * _grabX + _grabY * _grabY);
  }

  void _moveTo(String windowId, Offset px, Offset delta) {
    final reg = registry;
    final a = _anchorAtStart;
    if (reg == null || a == null || _planeAtStart == null) {
      final (dYaw, dPitch) = scene().dragToAngles(delta);
      windows.nudge(windowId, yaw: dYaw, pitch: dPitch);
      return;
    }
    final (o, d) = RayCaster.eyeRay(scene(), px, reg.drawnPose);
    // The grab sphere is centred on the head; the new anchor is around the
    // head now (the manager gives it the frame for the window's mode).
    final head = Vector3(reg.drawnPose.x, reg.drawnPose.y, reg.drawnPose.z);
    final x = rayAtRadius(o - head, d, _grabRadius);
    if (x == null) return;
    // Pushed and pulled within 0.4 to 6 m (visionOS-style, 2026-11-17); a
    // window already nearer or farther stays where it was taken from.
    final r = _pushedDistance(a);
    final (yaw, pitch) = anchorForGrab(x, _grabX, _grabY, r);
    windows.move(windowId, WindowAnchor(yaw: yaw, pitch: pitch.clamp(-1.2, 1.2), distanceM: r));
  }

  void _resizeTo(String windowId, Offset px) {
    final p0 = _resizeStart;
    final hit = _hitOnStartPlane(px);
    if (p0 == null || hit == null || p0.length2 < 1e-6) {
      final total = px - _start;
      final factor = 1 + (total.dx + total.dy) / 200;
      windows.resize(windowId, widthM: _widthAtStart * factor.clamp(0.3, 3.0));
      return;
    }
    // Scale about the centre so the grabbed corner follows the pointer: the
    // pointer's projection on the line from the centre to the corner.
    final p1 = Vector3(hit.lx, hit.ly, 0);
    final f = p1.dot(p0) / p0.length2;
    windows.resize(windowId, widthM: _widthAtStart * f.clamp(0.3, 3.0));
  }

  /// Push and pull: the held window's distance changes by [deltaM] from
  /// where it was taken.
  void pushPull(double deltaM, {double minM = 0.4, double maxM = 6.0, double gain = 0}) {
    if (!_admitted(_contactLease)) return;
    if (_kind != WindowRegionKind.bar && _kind != WindowRegionKind.grab) return;
    _pushM = deltaM;
    // A push or pull is a move even when the ray stays put.
    if (deltaM != 0) _moved = true;
    _pushMinM = minM;
    _pushMaxM = maxM;
  }

  double _pushMinM = 0.4, _pushMaxM = 6.0;

  double _pushedDistance(WindowAnchor a) =>
      (a.distanceM + _pushM).clamp(math.min(_pushMinM, a.distanceM), math.max(_pushMaxM, a.distanceM)).toDouble();

  /// What the press of [pointer] follows, or null when it is not on a window.
  PressCapture? captureFor(int pointer) {
    if (_pointer != pointer || !_admitted(_contactLease)) return null;
    switch (_kind) {
      case WindowRegionKind.bar || WindowRegionKind.grab:
        return _planeAtStart == null ? null : SphereCapture(_grabRadius);
      case WindowRegionKind.content || WindowRegionKind.resize:
        final p = _planeAtStart;
        return p == null ? null : PlaneCapture(p);
      default:
        return null;
    }
  }

  Offset _normalised(PointerEvent e, Size regionSize) {
    if (regionSize.isEmpty) return Offset.zero;
    return Offset(e.localPosition.dx / regionSize.width, e.localPosition.dy / regionSize.height);
  }

  /// Reset local ownership before the async raw CANCEL, including after
  /// the originating region widget is gone. Await an already-started
  /// cancellation as part of the Flutter barrier.
  void _sendContent(String id,String action,Offset position,{bool moved=false}) {
    final lease = _contactLease, token = _contactToken;
    unawaited(windows.contentTouch(id,action,position,moved:moved,ownerLease:lease,contactToken:token)
        .then<void>((_) {},onError:(Object _,StackTrace _) {
          // Native retirement can win a race with a fire-and-forget pointer
          // event. Retire only this still-current lease, never a newer one.
          final fence = inputFence;
          if (fence != null && !fence.legacy && !fence.closed && identical(fence.lease,lease)) {
            fence.beginFreeze();
          }
        }));
  }

  Future<bool> cancelActive() async {
    final id = _windowId;
    final point = _lastContent;
    final content = _contentDown;
    final oldLease = _contactLease;
    final oldToken = _contactToken;
    _reset();
    if (id != null && content) {
      final result = windows.contentTouch(id, 'cancel', point, ownerLease: oldLease, contactToken: oldToken).then<bool>(
        (_) => true, onError: (Object _, StackTrace _) => false,
      );
      _pendingCancels.add(result);
      unawaited(result.then<void>((ok) {
        if (!ok) _cancelFailed = true;
        _pendingCancels.remove(result);
      }));
    }
    while (_pendingCancels.isNotEmpty) {
      final results = await Future.wait(_pendingCancels.toList());
      if (results.any((ok) => !ok)) _cancelFailed = true;
    }
    // Failed raw cancellation is uncertain. A future explicit native
    // barrier, not a new Dart lease alone, must resolve it.
    return !_cancelFailed;
  }

  /// Caller must hold an exact successful native Web drain ACK. Never
  /// clear uncertainty merely because a new local lease was allocated.
  bool resolveNativeCancel(SpatialInputLease lease) {
    if (inputFence?.ownsClosed(lease) != true || _pendingCancels.isNotEmpty) return false;
    _cancelFailed = false;
    _reset();
    return true;
  }

  void _reset() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _pointer = null;
    _contactLease = null;
    _contactToken = null;
    _downStamp = Duration.zero;
    _regionSource = null;
    _windowId = null;
    _kind = null;
    _contentDown = false;
    _anchorAtStart = null;
    _planeAtStart = null;
    _resizeStart = null;
    _pushM = 0;
  }

  bool get holding => _pointer != null;
  String? get heldWindow => _windowId;
  WindowRegionKind? get heldKind => _kind;
  int? get heldPointer => _pointer;
}
