import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/geometry_transaction.dart';
import '../core/spatial_input_fence.dart';

typedef TaggedNaturalOwner = ({int session, int cameraEpoch, int cameraRevision});
typedef TaggedPrepare = ({int bridgeSession, int inputEpoch, GeometryTag tag});
typedef TaggedReceipt = ({TaggedPrepare request, GeometryReceipt receipt, int presentedNs});

/// Reject coerced doubles, strings, incomplete tuples and unsupported modes.
abstract final class TaggedNaturalWire {
  static int? positive(Object? value) => value is int && value > 0 ? value : null;

  static TaggedNaturalOwner? owner(Object? raw) {
    if (raw is! Map || raw['mode'] != 'natural') return null;
    final session = positive(raw['session']);
    final epoch = positive(raw['cameraEpoch']);
    final revision = positive(raw['cameraRevision']);
    return session == null || epoch == null || revision == null ? null :
        (session: session, cameraEpoch: epoch, cameraRevision: revision);
  }

  static TaggedPrepare? request(Object? raw) {
    if (raw is! Map) return null;
    final o = owner(raw);
    final bridge = positive(raw['bridgeSession']), input = positive(raw['inputEpoch']);
    final generation = positive(raw['generation']);
    if (o == null || bridge == null || input == null ||
        input > GeometryTransaction.wireMaxGeneration || generation == null ||
        generation > GeometryTransaction.wireMaxGeneration) {
      return null;
    }
    return (bridgeSession: bridge, inputEpoch: input,
      tag: (session: o.session, generation: generation, cameraEpoch: o.cameraEpoch,
        cameraRevision: o.cameraRevision, mode: GeometryMode.natural));
  }

  static Map<String, Object> encode(TaggedPrepare r) => {
    'bridgeSession': r.bridgeSession, 'inputEpoch': r.inputEpoch,
    'session': r.tag.session, 'generation': r.tag.generation,
    'cameraEpoch': r.tag.cameraEpoch, 'cameraRevision': r.tag.cameraRevision,
    'mode': r.tag.mode.name,
  };

  static bool prepared(Object? raw, TaggedPrepare expected) =>
      raw is Map && raw['phase'] == 'prepared' && request(raw) == expected;

  static TaggedReceipt? receipt(Object? raw) {
    if (raw is! Map) return null;
    final r = request(raw);
    final ordinal = positive(raw['latchOrdinal']), capture = positive(raw['captureNs']);
    final pose = positive(raw['uiPoseNs']), presented = positive(raw['presentedNs']);
    if (r == null || ordinal == null || capture == null || pose == null || presented == null ||
        capture > presented || pose - presented > GeometryTransaction.poseFutureToleranceNs ||
        raw['swapSucceeded'] != true || raw['poseValid'] != true ||
        raw['cameraVisible'] != true || raw['worldUiVisible'] != true) {
      return null;
    }
    return (request: r, presentedNs: presented,
      receipt: (tag: r.tag, latchOrdinal: ordinal, captureNs: capture, uiPoseNs: pose,
        swapSucceeded: true, poseValid: true, cameraVisible: true, worldUiVisible: true));
  }
}

/// Immutable exact scene snapshot produced by the full shell. The scene object
/// is the same cached SceneGeometry used by both eye/world and locked layers.
/// Native params signature is the exact already-acknowledged legacy packet.
final class TaggedNaturalScene {
  const TaggedNaturalScene(this.scene, this.signature, this.cameraEpoch, this.cameraRevision);
  final Object scene;
  final String signature;
  final int cameraEpoch, cameraRevision;
  bool same(TaggedNaturalScene? other) => other != null &&
      identical(scene, other.scene) && signature == other.signature &&
      cameraEpoch == other.cameraEpoch && cameraRevision == other.cameraRevision;
}

final class _Attempt {
  _Attempt(this.scene, this.lease);
  final TaggedNaturalScene scene;
  final SpatialInputLease lease;
  TaggedPrepare? request;
  bool rendered = false;
}

/// Opt-in presentation only; there is deliberately no input-thaw operation
/// here. The default full app never invokes begin. R32 must add an actual
/// native proof-bound thaw before any user-facing activation.
final class TaggedNaturalCoordinator extends ChangeNotifier {
  TaggedNaturalCoordinator({
    required this.transaction, required this.fence, required this.nowNs,
    required this.drainNative, required this.bridgeSession, required this.ready,
    required this.owner, required this.prepare, required this.presentedScene,
  });
  final GeometryTransaction transaction;
  final SpatialInputFence fence;
  final int? Function() nowNs;
  final Future<bool> Function(SpatialInputLease) drainNative;
  final int? Function() bridgeSession;
  final bool Function(TaggedNaturalScene) ready;
  final Future<TaggedNaturalOwner?> Function(String) owner;
  final Future<bool> Function(String, TaggedPrepare) prepare;
  final void Function(GeometryTag?) presentedScene;

  TaggedNaturalScene? _observed;
  TaggedNaturalOwner? _owner;
  _Attempt? _attempt;
  GeometryTag? _renderTag;
  Timer? _watchdog;
  bool _disposed = false;
  bool _everStarted = false;
  bool _notifyPending = false;
  int _lastNow = 0;
  bool get requested => _everStarted;
  GeometryTag? get renderTag => _renderTag;

  int? _clock() {
    final now = nowNs();
    if (now == null || now <= 0 || now < _lastNow) return null;
    _lastNow = now;
    return now;
  }
  bool _owns(_Attempt a) => !_disposed && identical(_attempt,a) &&
      a.scene.same(_observed) && fence.ownsClosed(a.lease) && ready(a.scene);

  /// Called during shell build: update observation immediately, defer only
  /// the notification/further cancellation to avoid setState during build.
  void observe(TaggedNaturalScene? value) {
    if (_disposed) return;
    _observed = value;
    final a = _attempt;
    if (a != null && !a.scene.same(value)) _abort(a, deferNotify: true);
  }

  GeometryTag? tagFor(TaggedNaturalScene? scene) {
    final a = _attempt;
    if (a == null || _renderTag == null || !a.scene.same(scene) || !_owns(a)) {
      if (a != null && !_owns(a)) _abort(a, deferNotify: true);
      return null;
    }
    a.rendered = true;
    return _renderTag;
  }

  Future<bool> begin() async {
    final scene = _observed;
    if (_disposed) return false;
    if (scene == null || !ready(scene) || _clock() == null) {
      final current = _attempt;
      return current == null ? false : _abort(current);
    }
    _watchdog?.cancel();
    _watchdog = null;
    transaction.abort();
    presentedScene(null);
    _renderTag = null;
    _attempt = null;
    _everStarted = true;
    final lease = fence.beginFreeze();
    if (lease == null) { notifyListeners(); return false; }
    final a = _Attempt(scene,lease);
    _attempt = a;
    notifyListeners();
    try {
      final drained = await drainNative(lease).timeout(const Duration(seconds: 4), onTimeout: () => false);
      if (!drained || !_owns(a) || !fence.drained(lease)) return _abort(a);
      final bridge = bridgeSession();
      if (bridge == null || bridge <= 0) return _abort(a);
      // A callback may return a covariant Future<non-null owner>. The
      // standard TimeoutException is caught below; do not supply a null
      // timeout callback that would be invalid for that actual Future type.
      final actual = await owner(scene.signature).timeout(const Duration(seconds: 2));
      if (!_owns(a) || bridgeSession() != bridge || actual == null ||
          actual.cameraEpoch != scene.cameraEpoch || actual.cameraRevision != scene.cameraRevision) {
        return _abort(a);
      }
      final before = _owner;
      bool bound = true;
      if (before == null || before.session != actual.session) {
        if (before != null) transaction.loseOwner(before.session);
        bound = transaction.attachOwner(actual.session,actual.cameraEpoch,actual.cameraRevision);
      } else if (before != actual) {
        bound = transaction.replaceCamera(actual.session,actual.cameraEpoch,actual.cameraRevision);
      }
      if (!bound) return _abort(a);
      _owner = actual;
      final now = _clock();
      final tag = now == null ? null : transaction.propose(GeometryMode.natural,now);
      if (tag == null) return _abort(a);
      final req = (bridgeSession: bridge, inputEpoch: lease.epoch, tag: tag);
      a.request = req;
      _arm(a);
      if (!_owns(a)) return _abort(a);
      final ack = await prepare(scene.signature,req).timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
      final ackNow = _clock();
      if (!ack || !_owns(a) || bridgeSession() != bridge || ackNow == null ||
          !transaction.acknowledgePrepared(tag,ackNow)) {
        return _abort(a);
      }
      // Both full-eye scene rows now use the exact same prepared generation.
      _renderTag = tag;
      notifyListeners();
      _arm(a);
      return _owns(a) && _renderTag == tag; // prepared only, NOT presentation or thaw.
    } catch (_) {
      return _abort(a);
    }
  }

  void receive(TaggedReceipt incoming) {
    final a = _attempt;
    if (a == null) return;
    if (!_owns(a)) { _abort(a); return; }
    if (!a.rendered || incoming.request != a.request ||
        _renderTag != incoming.receipt.tag || bridgeSession() != incoming.request.bridgeSession) {
      return;
    }
    final now = _clock();
    if (now == null) { _abort(a); return; }
    if (incoming.presentedNs > now || now-incoming.presentedNs >= GeometryTransaction.watchdogNs ||
        !transaction.presented(incoming.receipt,now)) {
      return;
    }
    presentedScene(incoming.receipt.tag);
    _arm(a);
    notifyListeners();
  }

  void _arm(_Attempt a) {
    if (!identical(_attempt,a)) return;
    _watchdog?.cancel();
    final now = _clock();
    final tag = _renderTag;
    final end = tag == null ? transaction.deadlineNs :
        (transaction.inputDeadlineNs(tag) ?? transaction.deadlineNs);
    if (now == null || end <= now) { _abort(a); return; }
    _watchdog = Timer(Duration(microseconds: (end-now+999) ~/ 1000), () {
      if (!identical(_attempt,a)) return;
      // A newer exact receipt may have refreshed the deadline.
      _arm(a);
    });
  }

  bool _abort(_Attempt a, {bool deferNotify = false}) {
    if (!identical(_attempt,a)) return false;
    _attempt = null;
    _watchdog?.cancel();
    _watchdog = null;
    _renderTag = null;
    transaction.abort();
    presentedScene(null);
    // R31 never opens this lease. Remain frozen on failure; a next explicit
    // attempt begins a fresh exact freeze and monotonically higher generation.
    if (!_disposed && !fence.closed) fence.beginFreeze();
    if (!_disposed) {
      if (deferNotify) {
        if (!_notifyPending) {
          _notifyPending = true;
          scheduleMicrotask(() {
            _notifyPending = false;
            if (!_disposed) notifyListeners();
          });
        }
      } else {
        notifyListeners();
      }
    }
    return false;
  }

  void invalidate() {
    final a = _attempt;
    if (a != null) _abort(a);
    _observed = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _watchdog?.cancel();
    _attempt = null;
    _renderTag = null;
    transaction.abort();
    presentedScene(null);
    super.dispose();
  }
}
