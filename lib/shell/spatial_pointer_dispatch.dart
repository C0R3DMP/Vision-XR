import 'package:flutter/gestures.dart';

import '../core/spatial_input_fence.dart';

typedef PointerSink = void Function(PointerEvent event);
typedef PointerRoute = bool Function(PointerEvent event, PointerSink send);

/// The real binding's output ledger. We track the actual events forwarded
/// to Flutter, including mouse remaps and synthetic right-eye replay.
/// Ordinary legacy input is passed through unchanged; a tagged contact
/// must start anew in the currently admitted lease.
final class SpatialPointerDispatch {
  SpatialPointerDispatch(this.fence);
  final SpatialInputFence fence;
  final Map<int, ({PointerEvent event, PointerSink send, Duration downStamp})> _contacts = {};

  int get activeContacts => _contacts.length;

  void route(PointerEvent event, PointerSink send, {PointerRoute? mouse}) {
    // Admission before the mouse router can mutate pointer ownership.
    // A real cancel still travels via its original route.
    if (!fence.permits() && event is! PointerCancelEvent &&
        event is! PointerRemovedEvent) {
      return;
    }
    if (!fence.legacy && ((_continuation(event) && !_matches(event)) ||
        (event is PointerCancelEvent && !_cancelMatches(event)))) {
      return;
    }
    void output(PointerEvent mapped) => forward(mapped, send);
    if (mouse?.call(event, output) == true) return;
    output(event);
  }

  bool _continuation(PointerEvent e) => e is PointerMoveEvent || e is PointerUpEvent ||
      e is PointerPanZoomUpdateEvent || e is PointerPanZoomEndEvent;

  bool _matches(PointerEvent e) {
    final p = _contacts[e.pointer];
    return p != null && p.event.device == e.device && e.timeStamp >= p.downStamp;
  }

  bool _cancelMatches(PointerCancelEvent e) {
    // GestureBinding.cancelPointer constructs a pointer-only cancellation
    // (default device and timestamp). The mouse router also generates
    // cancellation without a timestamp. Accept same-device aborts: unlike
    // stale UP, a cancel can never activate a control.
    final p = _contacts[e.pointer];
    return p != null &&
        ((e.device == 0 && e.timeStamp == Duration.zero) || p.event.device == e.device);
  }

  void forward(PointerEvent event, PointerSink send) {
    final open = fence.permits();
    final pointer = event.pointer;
    final previous = _contacts[pointer];
    if (event is PointerCancelEvent) {
      // The ledger owns cancellation, including reentrant TouchRemap
      // cancellations. An already-cancelled pointer can't cancel twice.
      if (!fence.legacy && !_cancelMatches(event)) return;
      _contacts.remove(pointer);
      send(event);
      return;
    }
    if (event is PointerRemovedEvent) {
      if (open || previous == null) send(event);
      return;
    }
    if (!open) return;
    if (event is PointerDownEvent || event is PointerPanZoomStartEvent) {
      if (!fence.legacy && (previous != null || event is PointerPanZoomStartEvent)) {
        return;
      }
      _contacts[pointer] = (event: event, send: send, downStamp: event.timeStamp);
    } else if (event is PointerMoveEvent || event is PointerPanZoomUpdateEvent) {
      if (!fence.legacy && (!_matches(event) || event is PointerPanZoomUpdateEvent)) {
        return;
      }
      if (previous != null) {
        _contacts[pointer] = (event: event, send: send, downStamp: previous.downStamp);
      }
    } else if (event is PointerUpEvent || event is PointerPanZoomEndEvent) {
      if (!fence.legacy && !_matches(event)) return;
      _contacts.remove(pointer);
    }
    send(event);
  }

  /// Awaitable binding/mouse barrier. This does not acknowledge all
  /// Flutter producers or either native channel: their drains are separate.
  Future<bool> drain(SpatialInputLease lease, {required void Function() cancelMouse}) async {
    await Future<void>.value();
    if (!identical(lease, fence.lease) || !fence.closed) return false;
    cancelMouse();
    cancelAll();
    return identical(lease, fence.lease) && fence.closed && _contacts.isEmpty;
  }

  /// Call only after admission is closed and outside a reentrant hit test.
  /// Raw right-eye CANCEL can itself cancel its mapped ID; check the live
  /// map before issuing each remaining cancellation.
  void cancelAll() {
    for (final pointer in _contacts.keys.toList()) {
      final item = _contacts.remove(pointer);
      if (item == null) continue;
      final e = item.event;
      item.send(PointerCancelEvent(
        pointer: pointer, device: e.device, kind: e.kind, viewId: e.viewId,
        position: e.position, timeStamp: e.timeStamp,
      ));
    }
  }
}
