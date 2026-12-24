import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// The phone-touch fallback. A touch on the right half of the screen is
/// replayed on the left eye at the same place, so the wearer can operate the
/// app with the phone out of the headset with either half. Touches on the
/// left half reach the left eye directly. Synthesised events (device ids
/// from 9000) pass through untouched.
class TouchRemap extends StatefulWidget {
  const TouchRemap({super.key, required this.eyeWidth, required this.child, this.dispatch});
  final double eyeWidth;
  final Widget child;
  final void Function(PointerEvent)? dispatch;

  @override
  State<TouchRemap> createState() => _TouchRemapState();
}

class _TouchRemapState extends State<TouchRemap> {
  // Capture the side and offset at down. Later samples may cross the
  // physical seam and must still finish their original synthetic contact.
  final Map<int, ({int id, double eyeWidth})> _pointerMap = {};
  static int _next = 500000;

  bool _ours(PointerEvent e) => e.device >= 9000;

  void _replay(PointerEvent e) {
    if (_ours(e) || e.kind != PointerDeviceKind.touch) return;
    final device = 9100 + e.device;
    PointerEvent out;
    switch (e) {
      case PointerDownEvent():
        if (e.position.dx < widget.eyeWidth) return;
        // A duplicate down should not overwrite a still-live pointer.
        if (_pointerMap.containsKey(e.pointer)) return;
        final mapped = (id: _next++, eyeWidth: widget.eyeWidth);
        _pointerMap[e.pointer] = mapped;
        final pos = Offset(e.position.dx - mapped.eyeWidth, e.position.dy);
        out = PointerDownEvent(timeStamp: e.timeStamp, pointer: mapped.id,
            kind: e.kind, device: device, position: pos, viewId: e.viewId);
      case PointerMoveEvent():
        final mapped = _pointerMap[e.pointer];
        if (mapped == null) return;
        final pos = Offset(e.position.dx - mapped.eyeWidth, e.position.dy);
        out = PointerMoveEvent(timeStamp: e.timeStamp, pointer: mapped.id,
            kind: e.kind, device: device, position: pos, delta: e.delta, viewId: e.viewId);
      case PointerUpEvent():
        final mapped = _pointerMap.remove(e.pointer);
        if (mapped == null) return;
        final pos = Offset(e.position.dx - mapped.eyeWidth, e.position.dy);
        out = PointerUpEvent(timeStamp: e.timeStamp, pointer: mapped.id,
            kind: e.kind, device: device, position: pos, viewId: e.viewId);
      case PointerCancelEvent():
        final mapped = _pointerMap.remove(e.pointer);
        if (mapped == null) return;
        final pos = Offset(e.position.dx - mapped.eyeWidth, e.position.dy);
        out = PointerCancelEvent(timeStamp: e.timeStamp, pointer: mapped.id,
            kind: e.kind, device: device, position: pos, viewId: e.viewId);
      default:
        return;
    }
    (widget.dispatch ?? GestureBinding.instance.handlePointerEvent)(out);
  }

  @override
  void dispose() {
    // Framework cancellation is queued safely outside widget teardown and
    // clears its cached hit-test route, including the synthetic owner.
    for (final mapped in _pointerMap.values) {
      GestureBinding.instance.cancelPointer(mapped.id);
    }
    _pointerMap.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _replay,
        onPointerMove: _replay,
        onPointerUp: _replay,
        onPointerCancel: _replay,
        child: widget.child,
      );
}
