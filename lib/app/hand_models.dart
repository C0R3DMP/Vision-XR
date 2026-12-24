import 'dart:async';
import 'dart:convert';


import '../core/hand_replay.dart';
import '../core/hand_tunables.dart';
import '../core/platform/hand_models_channel.dart';

/// The Dart side of the trained hand models: sends
/// their switches to Kotlin when they change (saved in hands_tunables.json,
/// set from Settings > Developer or `hands:set pinchModel=fused` and the
/// like), and reads their figures once a second while any is on, for
/// Settings > Developer (kept in memory only). With every switch off it
/// sends nothing and polls nothing.
class HandModelsBridge {
  HandModelsBridge(this.t);

  final HandTunables t;

  /// What fired the last press (HandTracker.lastPinchBy: rule, model or both).
  String? Function()? lastPressBy;
  String _applied = '';
  Timer? _poll;

  /// The newest figures from Kotlin (HandModels.stats).
  Map<String, dynamic> stats = const {};

  /// Applies the switches when they changed since the last call.
  Future<void> apply() async {
    final cfg = t.handModelsConfig();
    final sig = jsonEncode(cfg);
    if (sig == _applied) return;
    final first = _applied.isEmpty;
    _applied = sig;
    // At start with every switch off, Kotlin's defaults are already off.
    if (first && !t.handModelsOn) return;
    try {
      stats = await HandModelsChannel.configure(cfg);
    } catch (_) {}
    _poll?.cancel();
    _poll = null;
    if (t.handModelsOn) {
      _poll = Timer.periodic(const Duration(seconds: 1), (_) async {
        try {
          final s = await HandModelsChannel.stats();
          stats = s;
        } catch (_) {}
      });
    } else {
      stats = const {};
    }
  }

  /// The models' state as a map (tests, the developer panel): empty while every switch is off.
  Map<String, Object?> metrics() {
    if (!t.handModelsOn) return const {};
    final s = stats;
    return {
      'hm_on': true,
      'hands_lm_model': s['lmModel'],
      'hands_lm_ms': s['lmMs'],
      'hands_lm_ms_p95': s['lmMsP95'],
      'hands_lm_used': s['lmUsed'],
      'hands_lm_rejected': s['lmRejected'],
      'hands_pinch_ms': s['pinchMs'],
      'hands_models_ms': s['totalMs'],
      'hands_models_ms_p95': s['totalMsP95'],
      'pinch_mode': t.pinchModel,
      'pinch_model': s['pinchModel'],
      'pinch_p': s['pinchP'],
      'pinch_det': lastPressBy?.call(),
      'pinch_model_presses': s['pinchPresses'],
      'pinch_model_near': s['pinchNear'],
      'mask_model': s['maskModel'],
      'mask_ms': s['maskMs'],
      'mask_ms_p95': s['maskMsP95'],
      'mask_gl': s['maskGl'],
      'mask_crop_px': s['maskCropPx'],
      'det_mode': t.handDetector,
      'det_ms': s['detMs'],
      'det_path': {'palm': s['acqPalm'], 'det': s['acqDet'], 'lm': s['acqLm']},
      'det_runs': s['detRuns'],
      'det_hits': s['detHits'],
      'hands_short_tracks': s['shortTracks'],
      'npu': s['npu'],
      'hm_skipped': s['skipped'],
      'hm_timeouts': s['timeouts'],
      if ((s['fallbacks'] as Map?)?.isNotEmpty ?? false) 'hm_fallbacks': s['fallbacks'],
    };
  }

  /// `hands:fake` with the pinch classifier on: the synthetic hands through
  /// it, so the emulator exercises the same fusion as the phone.
  Future<List<RawHand>> annotate(List<RawHand> hands, int tUs) async {
    if (t.pinchModel == 'rule' || hands.isEmpty) return hands;
    try {
      final r = await HandModelsChannel.annotate(
        tUs: tUs,
        width: 640,
        height: 480,
        hands: [
          for (final h in hands)
            {
              'image': [for (final p in h.image) ...[p.dx, p.dy]],
              'world': h.world == null ? null : [for (final p in h.world!) ...[p.x, p.y, p.z]],
            },
        ],
      );
      if (r == null) return hands;
      return [
        for (var i = 0; i < hands.length; i++)
          RawHand(
            label: hands[i].label,
            score: hands[i].score,
            image: hands[i].image,
            imageZ: hands[i].imageZ,
            world: hands[i].world,
            model: i < r.length && r[i] != null ? HandModelOut.fromMap({...r[i]!, 'src': 'fake'}) : null,
          ),
      ];
    } catch (_) {
      return hands;
    }
  }

  void dispose() => _poll?.cancel();
}
