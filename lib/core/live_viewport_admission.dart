import 'viewport_calibration.dart';

/// One renderer/hand switch at a time. Timers are owned by runtime; this
/// state machine has explicit clocks for deterministic replay coverage.
final class LiveViewportAdmission {
  ViewportCalibration? _requested;
  CameraStamp? _receipt;
  int _retired = 0;
  int _deadlineNs = 0;
  int _lastHandNs = 0;

  static const startupNs = 1500000000;
  static const liveNs = 350000000;
  static const watchdogNs = 650000000;

  ViewportCalibration? get requested => _requested;
  ViewportCalibration? get active => _receipt == null ? null : _requested;
  int get pendingEpoch => _requested?.epoch ?? 0;
  int get deadlineNs => _deadlineNs;

  bool offer(ViewportCalibration basis, int nowNs) {
    if (nowNs <= 0 ||
        basis.epoch <= _retired ||
        basis.epoch <= pendingEpoch ||
        basis.revision != 1) {
      return false;
    }
    if (_requested != null) _retired = pendingEpoch;
    _requested = basis;
    _receipt = null;
    _lastHandNs = 0;
    _deadlineNs = nowNs + startupNs;
    return true;
  }

  bool receive(CameraStamp receipt, int nowNs) {
    final basis = _requested;
    if (basis == null ||
        receipt.epoch != basis.epoch ||
        receipt.revision != basis.revision ||
        nowNs >= _deadlineNs ||
        nowNs < receipt.timestampNs ||
        nowNs - receipt.timestampNs > liveNs ||
        receipt.timestampNs <= (_receipt?.timestampNs ?? 0)) {
      return false;
    }
    _receipt = receipt;
    _deadlineNs = nowNs + watchdogNs;
    return true;
  }

  bool permitsHand(CameraStamp exact, int nowNs) {
    final basis = active, visible = _receipt;
    if (basis == null ||
        visible == null ||
        exact.epoch != basis.epoch ||
        exact.revision != basis.revision ||
        nowNs >= _deadlineNs ||
        exact.timestampNs <= _lastHandNs ||
        exact.timestampNs > nowNs ||
        nowNs < visible.timestampNs ||
        nowNs - exact.timestampNs > liveNs ||
        nowNs - visible.timestampNs > liveNs) {
      return false;
    }
    _lastHandNs = exact.timestampNs;
    return true;
  }

  bool expire(int nowNs) => nowNs >= _deadlineNs && cancel();

  bool cancel() {
    final previous = _requested;
    if (previous == null) return false;
    _retired = previous.epoch;
    _requested = null;
    _receipt = null;
    _lastHandNs = _deadlineNs = 0;
    return true;
  }
}
