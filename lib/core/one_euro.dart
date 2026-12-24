import 'dart:math' as math;

/// The one euro filter (Casiez, Roussel and Vogel, CHI 2012): a low-pass
/// filter whose cutoff rises with the signal's speed, so a still hand is
/// steady and a fast one is not late. [minCutoff] in Hz, [beta] in Hz per
/// unit of speed (unit per second), [dCutoff] for the speed estimate.
class OneEuro {
  OneEuro({this.minCutoff = 1.0, this.beta = 0.0, this.dCutoff = 1.0});

  double minCutoff;
  double beta;
  double dCutoff;

  double? _x;
  double _dx = 0;
  int? _tUs;

  /// The filtered value, or null before the first sample.
  double? get value => _x;

  /// The filtered speed, units per second.
  double get speed => _dx;

  void reset() {
    _x = null;
    _dx = 0;
    _tUs = null;
  }

  double filter(double x, int tUs) {
    final prev = _x;
    final pt = _tUs;
    if (prev == null || pt == null || tUs <= pt) {
      _x = x;
      _tUs = tUs;
      return x;
    }
    final dt = (tUs - pt) / 1e6;
    _tUs = tUs;
    final dxRaw = (x - prev) / dt;
    _dx = _dx + (dxRaw - _dx) * _alpha(dCutoff, dt);
    final cutoff = minCutoff + beta * _dx.abs();
    final out = prev + (x - prev) * _alpha(cutoff, dt);
    _x = out;
    return out;
  }

  static double _alpha(double cutoff, double dt) {
    final tau = 1 / (2 * math.pi * cutoff);
    return 1 / (1 + tau / dt);
  }
}
