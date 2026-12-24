/// How well the hands are found by their distance from the camera (the
/// my note 3: hands had to be held far away). Fed with every tracker
/// frame; read by the HUD and Settings > Developer, in memory only.
///
/// Distances are the hand's depth along the camera's axis, in bins: under
/// 25 cm, 25 to 35, 35 to 50, 50 and more (the target is pinch and point at
/// 20 to 30 cm). Per bin: tracked frames and lost tracks (a track that ends
/// counts in the bin of its last depth). Acquisitions count the model input
/// the hand was found in (padded or plain).
class HandDistanceStats {
  static const List<double> edgesM = [0.25, 0.35, 0.50];
  static const List<String> binNames = ['<25cm', '25-35cm', '35-50cm', '>=50cm'];

  final List<int> frames = List.filled(4, 0);
  final List<int> losses = List.filled(4, 0);
  int acquiredPadded = 0;
  int acquiredPlain = 0;
  int resultFrames = 0;
  int handFrames = 0;
  int paddedFrames = 0;
  double? nearestM;

  // The second's window for the rate.
  int _secFrames = 0;
  int _secHands = 0;
  double detectionRate = 0;
  double? nearestThisSecondM;
  double? _secNearest;

  final Map<int, double?> _live = {};

  static int binOf(double depthM) {
    for (var i = 0; i < edgesM.length; i++) {
      if (depthM < edgesM[i]) return i;
    }
    return edgesM.length;
  }

  /// One tracker frame: the hands it found (track id and depth) and whether
  /// the model's input was padded.
  void onFrame({required bool padded, required List<(int, double?)> hands}) {
    resultFrames++;
    _secFrames++;
    if (padded) paddedFrames++;
    if (hands.isNotEmpty) {
      handFrames++;
      _secHands++;
    }
    final now = <int, double?>{};
    for (final (id, depth) in hands) {
      now[id] = depth ?? _live[id];
      if (!_live.containsKey(id)) {
        if (padded) {
          acquiredPadded++;
        } else {
          acquiredPlain++;
        }
      }
      if (depth != null && depth > 0) {
        frames[binOf(depth)]++;
        if (nearestM == null || depth < nearestM!) nearestM = depth;
        if (_secNearest == null || depth < _secNearest!) _secNearest = depth;
      }
    }
    for (final e in _live.entries) {
      if (!now.containsKey(e.key) && e.value != null) losses[binOf(e.value!)]++;
    }
    _live
      ..clear()
      ..addAll(now);
  }

  /// Closes the second: [detectionRate] is the share of frames with a hand.
  void tick() {
    detectionRate = _secFrames == 0 ? 0 : _secHands / _secFrames;
    nearestThisSecondM = _secNearest;
    _secFrames = 0;
    _secHands = 0;
    _secNearest = null;
  }

  bool get hasData => handFrames > 0 || losses.any((l) => l > 0);

  Map<String, Object?> snapshot() => {
        'frames': {for (var i = 0; i < 4; i++) binNames[i]: frames[i]},
        'lost': {for (var i = 0; i < 4; i++) binNames[i]: losses[i]},
        'acquired_padded': acquiredPadded,
        'acquired_plain': acquiredPlain,
        'result_frames': resultFrames,
        'hand_frames': handFrames,
        'padded_frames': paddedFrames,
        'nearest_cm': nearestM == null ? null : (nearestM! * 100).round(),
      };

  /// Starts the counts again (after each log line); live tracks are kept.
  void reset() {
    frames.fillRange(0, 4, 0);
    losses.fillRange(0, 4, 0);
    acquiredPadded = 0;
    acquiredPlain = 0;
    resultFrames = 0;
    handFrames = 0;
    paddedFrames = 0;
    nearestM = null;
  }

  @override
  String toString() {
    final parts = [for (var i = 0; i < 4; i++) '${binNames[i]} ${frames[i]} frames ${losses[i]} lost'];
    return '${parts.join(', ')}; found padded $acquiredPadded, plain $acquiredPlain; '
        '${resultFrames == 0 ? 0 : (100 * handFrames / resultFrames).round()}% of $resultFrames frames had a hand'
        '${nearestM == null ? '' : ', nearest ${(nearestM! * 100).round()} cm'}';
  }
}
