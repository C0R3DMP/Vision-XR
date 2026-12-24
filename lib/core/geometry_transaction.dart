/// Camera-mode geometry only. This coordinator is deliberately not connected to
/// the app or native compositor until the tagged surface handoff exists.
enum GeometryMode { natural, cameraFrustum }

typedef GeometryTag = ({
  int session,
  int generation,
  int cameraEpoch,
  int cameraRevision,
  GeometryMode mode,
});
typedef GeometryReceipt = ({
  GeometryTag tag,
  int latchOrdinal,
  int captureNs,
  int uiPoseNs,
  bool swapSucceeded,
  bool poseValid,
  bool cameraVisible,
  bool worldUiVisible,
});

final class GeometryTransaction {
  GeometryTransaction({this.maxGeneration = wireMaxGeneration}) {
    if (maxGeneration <= 0 || maxGeneration > wireMaxGeneration) {
      throw RangeError.range(maxGeneration, 1, wireMaxGeneration, 'maxGeneration');
    }
  }
  final int maxGeneration;
  static const int wireMaxGeneration = 0xFFFFFFFFFFFF;
  static const int liveNs = 350000000;
  static const int uiLiveNs = 500000000;
  static const int startupNs = 1500000000;
  static const int watchdogNs = 650000000;
  static const int poseFutureToleranceNs = 500;

  int _session = 0, _highestSession = 0, _generation = 0;
  int _cameraEpoch = 0, _cameraRevision = 0;
  int _deadlineNs = 0, _lastOrdinal = 0, _lastCaptureNs = 0;
  int _lastNowNs = 0;
  GeometryTag? _pending, _committed;
  GeometryReceipt? _receipt;
  bool _prepared = false;

  GeometryTag? get pending => _pending;
  GeometryTag? get committed => _committed;
  bool get prepared => _prepared;
  bool get exhausted => _generation >= maxGeneration;
  bool get attached => _session > 0;
  int get deadlineNs => _deadlineNs;

  /// Session IDs belong to the actual offscreen source owner. No reuse across
  /// an owner lifetime. Generation is not reset when a source retires.
  bool attachOwner(int session, int cameraEpoch, int cameraRevision) {
    if (session <= _highestSession || cameraEpoch <= 0 || cameraRevision <= 0) {
      return false;
    }
    _block();
    _session = _highestSession = session;
    _cameraEpoch = cameraEpoch;
    _cameraRevision = cameraRevision;
    _lastOrdinal = _lastCaptureNs = 0;
    return true;
  }

  bool replaceCamera(int session, int epoch, int revision) {
    if (!attached || session != _session || epoch <= 0 || revision <= 0 ||
        epoch < _cameraEpoch ||
        (epoch == _cameraEpoch && revision <= _cameraRevision)) {
      return false;
    }
    _block();
    _cameraEpoch = epoch;
    _cameraRevision = revision;
    _lastCaptureNs = 0;
    return true;
  }

  bool loseOwner(int session) {
    if (!attached || session != _session) return false;
    _block();
    _session = _cameraEpoch = _cameraRevision = 0;
    return true;
  }

  /// Supersedes even a committed geometry. All input must be cancelled/frozen
  /// before the caller sends this prepare request to native.
  GeometryTag? propose(GeometryMode mode, int nowNs) {
    if (!_clock(nowNs) || !attached) return null;
    _block();
    if (exhausted) return null;
    final tag = (
      session: _session,
      generation: ++_generation,
      cameraEpoch: _cameraEpoch,
      cameraRevision: _cameraRevision,
      mode: mode,
    );
    _pending = tag;
    _deadlineNs = nowNs + startupNs;
    return tag;
  }

  GeometryTag? rollback(int nowNs) => propose(GeometryMode.natural, nowNs);

  bool acknowledgePrepared(GeometryTag tag, int nowNs) {
    if (!_clock(nowNs) || !_beforeDeadline(nowNs) || tag != _pending || _prepared) {
      return false;
    }
    _prepared = true;
    return true;
  }

  /// Native may emit refresh receipts for committed tagged textures. A new
  /// swap of the same camera frame is legal, but latch ordinals strictly
  /// increase and capture timestamps cannot move backwards in a camera basis.
  bool presented(GeometryReceipt receipt, int nowNs) {
    if (!_clock(nowNs) || !_beforeDeadline(nowNs) || !receipt.swapSucceeded ||
        !receipt.poseValid || !receipt.cameraVisible || !receipt.worldUiVisible ||
        receipt.latchOrdinal <= _lastOrdinal || receipt.captureNs < _lastCaptureNs ||
        !_fresh(receipt, nowNs)) {
      return false;
    }
    final tag = receipt.tag;
    if (_pending != null) {
      if (!_prepared || tag != _pending) return false;
      _committed = tag;
      _pending = null;
      _prepared = false;
    } else if (tag != _committed) {
      return false;
    }
    _receipt = receipt;
    _lastOrdinal = receipt.latchOrdinal;
    _lastCaptureNs = receipt.captureNs;
    _deadlineNs = nowNs + watchdogNs;
    return true;
  }

  bool permitsInput(GeometryTag tag, int nowNs) {
    if (!_clock(nowNs)) return false;
    final r = _receipt;
    return _pending == null && _committed == tag && r != null &&
        r.tag == tag && _beforeDeadline(nowNs) && _fresh(r, nowNs);
  }

  /// Exclusive monotonic deadline for the current presentation's input.
  /// A refresh can extend this deadline; callers must re-read on wake.
  int? inputDeadlineNs(GeometryTag tag) {
    final r = _receipt;
    if (_pending != null || _committed != tag || r == null || r.tag != tag) return null;
    final captureEnd = r.captureNs + liveNs + 1;
    final poseEnd = r.uiPoseNs + uiLiveNs + 1;
    final freshnessEnd = captureEnd < poseEnd ? captureEnd : poseEnd;
    return freshnessEnd < _deadlineNs ? freshnessEnd : _deadlineNs;
  }

  bool expire(int nowNs) {
    if (!_clock(nowNs) || _deadlineNs == 0 || nowNs < _deadlineNs) {
      return false;
    }
    _block();
    return true;
  }

  /// Call on renderer errors, scene/lens/environment/lifecycle invalidation.
  /// Natural rollback must be a fresh transaction. No implicit reopening.
  void abort() => _block();

  bool _clock(int nowNs) {
    if (nowNs <= 0 || nowNs < _lastNowNs) return false;
    _lastNowNs = nowNs;
    return true;
  }
  bool _beforeDeadline(int nowNs) => nowNs > 0 && _deadlineNs > nowNs;
  bool _fresh(GeometryReceipt r, int nowNs) =>
      r.captureNs > 0 && nowNs >= r.captureNs &&
      nowNs - r.captureNs <= liveNs && r.uiPoseNs > 0 &&
      nowNs + poseFutureToleranceNs >= r.uiPoseNs &&
      nowNs - r.uiPoseNs <= uiLiveNs;

  void _block() {
    _pending = _committed = null;
    _receipt = null;
    _prepared = false;
    _deadlineNs = 0;
  }
}
