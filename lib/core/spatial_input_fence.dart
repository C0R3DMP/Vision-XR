import 'dart:async';

import 'package:flutter/foundation.dart';

import 'geometry_transaction.dart';

/// A lease belongs to one runtime and one freeze/open cycle. Numeric epochs
/// are useful on platform channels; identity is required in Dart.
final class SpatialInputLease {
  const SpatialInputLease._(this.epoch);
  final int epoch;
}

/// Default legacy behavior stays enabled until the first explicit freeze.
/// Thereafter no input is admitted until this exact drained lease, matching
/// scene, successful fresh presentation and native thaw acknowledgements
/// agree. No caller activates tagged geometry in this revision.
final class SpatialInputFence extends ChangeNotifier {
  SpatialInputFence({
    required this.transaction,
    required this.nowNs,
    required this.sceneTag,
  });

  final GeometryTransaction transaction;
  final int? Function() nowNs;
  final GeometryTag? Function() sceneTag;
  static const _maxEpoch = 0xFFFFFFFFFFFF;
  SpatialInputLease _lease = SpatialInputLease._(0);
  bool _legacy = true;
  bool _open = true;
  bool _disposed = false;
  bool _exhausted = false;
  bool _flutterDrained = false, _webDrained = false, _externalDrained = false;
  bool _webThawed = false, _externalThawed = false;
  GeometryTag? _tag;
  Timer? _watchdog;
  int _lastNow = 0;
  int _openedAtNs = 0;
  int? _nativeDeadlineNs;

  bool get legacy => _legacy;
  bool get closed => !_open || _disposed;
  bool get disposed => _disposed;
  SpatialInputLease get lease => _lease;

  /// Close synchronously, then ask participants to cancel and drain. The
  /// coordinator must await those barriers before preparing geometry.
  SpatialInputLease? beginFreeze({bool deferNotify = false}) {
    void notify() {
      if (deferNotify) { scheduleMicrotask(() { if (!_disposed) notifyListeners(); }); }
      else { notifyListeners(); }
    }
    if (_disposed) return null;
    _legacy = false;
    _open = false;
    _tag = null;
    _nativeDeadlineNs = null;
    _flutterDrained = _webDrained = _externalDrained = false;
    _webThawed = _externalThawed = false;
    _watchdog?.cancel();
    _watchdog = null;
    if (_lease.epoch == _maxEpoch) {
      _exhausted = true;
      notify();
      return null;
    }
    final issued = SpatialInputLease._(_lease.epoch + 1);
    _lease = issued;
    notify();
    return identical(issued, _lease) ? issued : null;
  }

  bool _pending(SpatialInputLease lease) =>
      !_disposed && !_exhausted && !_legacy && !_open && identical(lease, _lease);

  bool acknowledgeFlutterDrain(SpatialInputLease lease) {
    if (!_pending(lease)) return false;
    return _flutterDrained = true;
  }

  bool acknowledgeWebDrain(SpatialInputLease lease) {
    if (!_pending(lease)) return false;
    return _webDrained = true;
  }

  bool acknowledgeExternalDrain(SpatialInputLease lease) {
    if (!_pending(lease)) return false;
    return _externalDrained = true;
  }

  bool hasFlutterDrain(SpatialInputLease lease) => _pending(lease) && _flutterDrained;

  bool drained(SpatialInputLease lease) =>
      _pending(lease) && _flutterDrained && _webDrained && _externalDrained;

  bool acknowledgeWebThaw(SpatialInputLease lease, GeometryTag tag) {
    if (!drained(lease) || !_valid(tag)) return false;
    if (_tag != null && _tag != tag) return false;
    _tag = tag;
    return _webThawed = true;
  }

  bool acknowledgeExternalThaw(SpatialInputLease lease, GeometryTag tag) {
    if (!drained(lease) || !_valid(tag)) return false;
    if (_tag != null && _tag != tag) return false;
    _tag = tag;
    return _externalThawed = true;
  }

  bool setNativeDeadline(SpatialInputLease lease, GeometryTag tag, int end) {
    final now = nowNs();
    if (_disposed || !identical(lease,_lease) || now == null || end <= now ||
        sceneTag() != tag || transaction.committed != tag) { return false; }
    _nativeDeadlineNs = end;
    if (_open) _armWatchdog();
    return identical(lease,_lease);
  }

  bool openExact(SpatialInputLease lease, GeometryTag tag) {
    if (!drained(lease) || !_webThawed || !_externalThawed || _tag != tag ||
        !_valid(tag)) {
      return false;
    }
    _open = true;
    _openedAtNs = _lastNow;
    _armWatchdog();
    if (!_open || !identical(lease, _lease)) return false;
    notifyListeners();
    return _open && identical(lease, _lease);
  }

  /// Snapshot for delayed callbacks. It is valid only in this same lease
  /// and only while the exact scene/presentation remains fresh.
  SpatialInputLease? snapshot() => permits() ? _lease : null;

  bool admits(SpatialInputLease? snapshot) =>
      snapshot != null && identical(snapshot, _lease) && permits();

  /// Only real samples captured after this exact thaw may start a hand
  /// contact. No cached, future-dated, or stale camera observation qualifies.
  bool acceptsCapture(int captureUs) {
    if (!permits()) return false;
    if (_legacy) return true;
    final ns = captureUs * 1000;
    return captureUs > 0 && ns > _openedAtNs && ns <= _lastNow &&
        _lastNow - ns <= GeometryTransaction.liveNs;
  }

  bool ownsClosed(SpatialInputLease lease) =>
      !_disposed && closed && identical(lease, _lease);

  bool permits() {
    if (_disposed || !_open) return false;
    if (_legacy) return true;
    final tag = _tag;
    if (tag == null || !_valid(tag)) {
      beginFreeze();
      return false;
    }
    return true;
  }

  bool _valid(GeometryTag tag) {
    final now = nowNs();
    if (now == null || now <= 0 || now < _lastNow) {
      if (!_open) beginFreeze();
      return false;
    }
    _lastNow = now;
    final cap = _nativeDeadlineNs;
    final valid = (cap == null || now < cap) && sceneTag() == tag && transaction.permitsInput(tag, now);
    if (!valid && !_open && (_webThawed || _externalThawed)) beginFreeze();
    return valid;
  }

  void _armWatchdog() {
    _watchdog?.cancel();
    final tag = _tag;
    if (!_open || tag == null) return;
    final localEnd = transaction.inputDeadlineNs(tag);
    final cap = _nativeDeadlineNs;
    final end = localEnd == null || cap == null || localEnd < cap ? localEnd : cap;
    final now = nowNs();
    if (now == null || end == null || now <= 0 || now < _lastNow || now >= end) {
      beginFreeze();
      return;
    }
    _lastNow = now;
    final owner = _lease;
    final us = (end - now + 999) ~/ 1000;
    _watchdog = Timer(Duration(microseconds: us), () {
      // A refreshed receipt extends the deadline. A timer from the old
      // lease must never close or reopen the next geometry.
      if (!identical(owner, _lease) || !permits()) return;
      _armWatchdog();
    });
  }

  /// Call on lifecycle, geometry or camera owner loss. Legacy callers do
  /// not need a geometry transition just to keep ordinary pointer behavior.
  void invalidateTagged() {
    if (!_legacy && !_disposed) beginFreeze();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _open = false;
    _watchdog?.cancel();
    _watchdog = null;
    super.dispose();
  }
}
