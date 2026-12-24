import 'dart:async';

import 'package:flutter/foundation.dart';

/// Passes a fast source's notifications on at most once every
/// [intervalMs] (read at each notification; 0 passes every one). The last
/// notification of a burst is never lost: it is delivered when the interval
/// ends.
///
/// The head pose changes every display frame, and every change rebuilt and
/// redrew the whole scene: Flutter then ran flat out (raster 50 to 90 ms a
/// frame on the hot phone, session of 2026-11-19 03:54) beside the native
/// compositor, which already turns the last frame with the head at 60 Hz.
/// With the compositor on, the scene only needs a new frame 20 to 30 times a
/// second; the rest of the GPU goes to the compositor and a recording.
class ThrottledListenable extends ChangeNotifier {
  ThrottledListenable(this.source, this.intervalMs) {
    source.addListener(_onSource);
  }

  final Listenable source;
  final int Function() intervalMs;
  final Stopwatch _clock = Stopwatch()..start();
  int _lastMs = -1 << 30;
  Timer? _trailing;

  /// Notifications held back (the log's figure).
  int held = 0;

  void _onSource() {
    final gap = intervalMs();
    final now = _clock.elapsedMilliseconds;
    if (gap <= 0 || now - _lastMs >= gap) {
      _trailing?.cancel();
      _trailing = null;
      _lastMs = now;
      notifyListeners();
      return;
    }
    held++;
    _trailing ??= Timer(Duration(milliseconds: gap - (now - _lastMs)), () {
      _trailing = null;
      _lastMs = _clock.elapsedMilliseconds;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _trailing?.cancel();
    source.removeListener(_onSource);
    super.dispose();
  }
}
