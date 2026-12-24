import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../core/hand_tunables.dart';
import '../core/platform/channels.dart';
import '../shell/eye_view.dart' show EyeView;

/// Holds the phone's frame and hand budget:
/// applies the performance tunables (hand delegate, hand count, hand rate
/// cap, model input, live blur, display refresh rate), feeds Android's
/// performance hints with the real frame times, and keeps 60 fps by giving
/// up quality first and frame rate last.
///
/// The quality ladder (`step`), from the frame times of the last two seconds
/// and the thermal headroom:
///
/// * 0: everything (live blur, window shadows, mipmapped web pages, the real
///   hands drawn over the windows).
/// * 1: no live blur (the windows get the tint only).
/// * 2: no window shadows (a blurred path per window per eye) and web pages
///   sampled bilinear.
/// * 3: the hands no longer drawn over the windows (the passthrough's second
///   pass per eye).
/// * 4: the display at 30 Hz (frame rate last).
///
/// A step down after 4 s over budget (the median frame within a tenth of the
/// budget, or more than 15 percent of frames late); a step up after 10 s
/// well under it (90th percentile under 60 percent of the budget, under 3
/// percent late), down to the heat's floor. Android's thermal
/// headroom (a 10 s forecast; 1.0 is where it throttles) sets a floor before
/// the throttling arrives: 0.75, 0.85, 0.95 and 1.05 set progressively
/// stronger floors (earlier while recording). Severe/critical heat holds step 4;
/// the native Activity separately suspends on critical status. The floor
/// releases only after sustained cooling. Native compositor cadence is
/// measured separately from Flutter's intentionally paced world layer.
///
/// `hands:set qualityLadder=false` holds step 0 (plus the thermal floors),
/// `hands:set forceStep=N` pins a step, `perf:probe` measures each step.
class PerfGovernor extends ChangeNotifier {
  PerfGovernor(this.tunables, {this.statsSource, this.handsSource, this.nativeStatsSource, this.virtualEnvironment, this.hints});

  final HandTunables tunables;

  /// Injected in tests; the Kotlin channels on the phone.
  final Future<Map<String, dynamic>> Function()? statsSource;
  final Future<Map<String, dynamic>> Function()? handsSource;
  final Future<Map<String, dynamic>> Function()? nativeStatsSource;
  final bool Function()? virtualEnvironment;
  bool get _virtual => virtualEnvironment?.call() ?? false;
  Map<String, dynamic> nativeStats = const {};
  int _thermalStep = 0;
  int? _thermalCoolSince;
  bool _ticking = false;
  bool _effectiveAdpf = true;
  double _renderTargetHz = 60;
  bool? _virtualAsked;

  /// The performance hint channel (tests pass a fake; null = the phone's).
  final PerfHintsPort? hints;
  PerfHintsPort get _hints => hints ?? const PerfHintsPort();

  Timer? _timer;
  String thermal = 'unknown';
  double? headroom;

  /// Whether a screen recording runs (set by the app): the headroom floors
  /// then come earlier.
  bool Function() recording = () => false;

  /// The thermal back-off level (0 none to moderate, 1 severe, 2 critical or
  /// worse), as before: the recorder's governor reads it.
  int level = 0;
  int _coolSinceMs = 0;

  /// The quality step in force (see the class doc) and why.
  int step = 0;
  String stepWhy = 'start';
  int _frameStep = 0;
  int _overTicks = 0;
  int _underTicks = 0;
  bool _probing = false;

  /// What runs now.
  bool blur = true;
  bool shadows = true;
  bool webMipmaps = true;
  bool occlusion = true;
  double handsMaxHz = 0;
  double refreshHz = 0;
  Map<String, dynamic> handsStats = const {};
  Map<String, dynamic> hintStats = const {};
  String _applied = '';
  double _refreshAsked = -1;
  String _hintsApplied = '';

  /// The frame timings of the last seconds (engine batches).
  final List<FrameTiming> _frames = [];
  bool _listening = false;

  /// The last window's figures, for the metrics row and the log.
  FrameWindow window = const FrameWindow.empty();

  static int levelOf(String status) => switch (status) {
        'severe' => 1,
        'critical' || 'emergency' || 'shutdown' => 2,
        _ => 0,
      };

  void start() {
    if (!_listening) {
      SchedulerBinding.instance.addTimingsCallback(onTimings);
      _listening = true;
    }
    _timer ??= Timer.periodic(const Duration(seconds: 2), (_) => unawaited(tick()));
    unawaited(tick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    if (_listening) SchedulerBinding.instance.removeTimingsCallback(onTimings);
    _listening = false;
  }

  /// The engine's frame timings: kept for the ladder and sent to the hint
  /// sessions as they come (the UI thread's build, the raster thread's
  /// raster, in ns).
  void onTimings(List<FrameTiming> timings) {
    _frames.addAll(timings);
    if (_frames.length > 600) _frames.removeRange(0, _frames.length - 600);
    if (tunables.adpf && _effectiveAdpf) {
      unawaited(_hints.report(
        ui: [for (final f in timings) f.buildDuration.inMicroseconds * 1000],
        raster: [for (final f in timings) f.rasterDuration.inMicroseconds * 1000],
      ));
    }
  }

  double get budgetMs => 1000 / _renderTargetHz;

  // 120-Hz panel availability is not a sustainable 120-fps workload.
  double get _preferredHz => tunables.refreshHz > 0
      ? tunables.refreshHz.clamp(30.0, 60.0).toDouble()
      : 60.0;

  Future<void> tick({int? nowMs}) async {
    // A slow channel must not overlap governor decisions from another tick.
    if (_ticking) return;
    _ticking = true;
    try {
      try {
        final s = await (statsSource ?? SystemChannel.stats)();
        thermal = s['thermal'] as String? ?? thermal;
        headroom = (s['thermal_headroom'] as num?)?.toDouble();
      } catch (_) {}
      try {
        handsStats = await (handsSource ?? HandsChannel.stats)();
      } catch (_) {}
      try {
        nativeStats = await nativeStatsSource?.call() ?? const {};
      } catch (_) {
        nativeStats = const {};
      }
      final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final want = tunables.thermalBackoff ? levelOf(thermal) : 0;
      if (want > level) {
        _setLevel(want);
        _coolSinceMs = 0;
      } else if (want < level) {
        if (_coolSinceMs == 0) _coolSinceMs = now;
        if (now - _coolSinceMs >= 20000) {
          _setLevel(want);
          _coolSinceMs = 0;
        }
      } else {
        _coolSinceMs = 0;
      }
      _updateThermalFloor(now);
      _ladder();
      await apply();
    } finally {
      _ticking = false;
    }
  }

  // Lower immediately, but require 20 seconds of continuously safer
  // readings before releasing the floor. The critical native stop cannot
  // be bypassed by developer quality overrides.
  void _updateThermalFloor(int now) {
    final h = headroom;
    final early = recording() ? 0.1 : 0.0;
    final heat = thermal == 'severe' || levelOf(thermal) == 2
        ? 4
        : thermal == 'moderate' ? 2 : 0;
    final forecast = h == null ? 0 :
        h >= 1.05 - early ? 4 : h >= 0.95 - early ? 3 : h >= 0.85 - early ? 2 : h >= 0.75 - early ? 1 : 0;
    final wanted = math.max(heat, tunables.thermalBackoff ? forecast : 0);
    if (wanted >= _thermalStep) {
      _thermalStep = wanted;
      _thermalCoolSince = null;
    } else if (thermal == 'unknown') {
      _thermalCoolSince = null;
    } else {
      final since = _thermalCoolSince ??= now;
      if (now - since >= 20000) {
        _thermalStep = wanted;
        _thermalCoolSince = null;
      }
    }
  }

  /// One ladder decision from the frames since the last tick.
  void _ladder() {
    final frames = List<FrameTiming>.of(_frames);
    _frames.clear();
    window = FrameWindow.of(frames, budgetMs);
    if (_probing && _thermalStep == 0) return;
    final native = nativeStats['state'] == 'on';
    final nativeFps = (nativeStats['fps'] as num?)?.toDouble();
    final nativeTarget = (nativeStats['target_hz'] as num?)?.toDouble();
    final nativeGpu = (nativeStats['gpu_ms'] as num?)?.toDouble();
    final nativeMs90 = (nativeStats['ms90'] as num?)?.toDouble();
    final haveNative = native && nativeFps != null && nativeTarget != null && nativeTarget > 0;
    final nativeOver = haveNative && (nativeFps < nativeTarget * 0.85 ||
        (nativeGpu ?? 0) > budgetMs * 0.9 || (nativeMs90 ?? 0) > budgetMs);
    final nativeUnder = !native || (haveNative && nativeFps >= nativeTarget * 0.95 &&
        nativeMs90 != null && nativeMs90 < budgetMs * 0.6 &&
        nativeGpu != null && nativeGpu < budgetMs * 0.6);
    if (!tunables.qualityLadder) {
      _frameStep = 0;
    } else if (window.count >= 10 || haveNative) {
      // Flutter's offscreen world layer is deliberately paced at 20/30Hz.
      // Do not treat the resulting missing UI vsyncs as display misses.
      final over = (window.count >= 10 &&
          (window.worstP50 > 0.9 * budgetMs || window.lateShare > 0.15)) || nativeOver;
      // When at 30fps require headroom against the *next* 60fps budget,
      // not the relaxed current budget, to avoid recurring 30/60 cycles.
      final recoveryBudget = step >= 4 ? 1000 / _preferredHz : budgetMs;
      final under = window.count >= 10 && window.worstP90 < 0.6 * recoveryBudget &&
          window.lateShare < 0.03 && nativeUnder &&
          (!haveNative || ((nativeGpu ?? 0) < 0.6 * recoveryBudget &&
              (nativeMs90 ?? 0) < 0.6 * recoveryBudget));
      _overTicks = over ? _overTicks + 1 : 0;
      _underTicks = under ? _underTicks + 1 : 0;
      if (_overTicks >= 2 && step < 4) {
        _frameStep = step + 1;
        _overTicks = 0;
      } else if (_underTicks >= (step == 4 ? 10 : 5) && step > _thermalStep) {
        _frameStep = step - 1;
        _underTicks = 0;
      }
    } else {
      _overTicks = _underTicks = 0;
    }
    // Never allow a forced diagnostic step below the heat floor.
    final requested = tunables.forceStep >= 0 ? tunables.forceStep.clamp(0, 4) : _frameStep;
    final s = math.max(requested, _thermalStep);
    final why = _thermalStep > 0 && _thermalStep >= requested
        ? 'thermal $thermal headroom ${headroom?.toStringAsFixed(2) ?? "n/a"}'
        : tunables.forceStep >= 0 ? 'forced (forceStep)' : 'frame times';
    step = s;
    stepWhy = why;
  }

  static String stepName(int s) => switch (s) {
        0 => 'everything on',
        1 => 'live blur off',
        2 => 'blur and window shadows off, web pages bilinear',
        3 => 'blur, shadows and the hands over the windows off',
        _ => '30 fps cooling mode; nonessential effects off',
      };

  void _setLevel(int l) => level = l;

  /// The effective settings for the current step, pushed to Kotlin and the
  /// display when they change. Also called after `hands:set`.
  Future<void> apply() async {
    final t = tunables;
    EyeView.memoContent = t.memoContent;
    blur = t.liveBlur && step < 1;
    shadows = step < 2;
    webMipmaps = step < 2;
    occlusion = t.occlusion && step < 3;
    // Preserve tracking and the user's more restrictive setting. Avoid
    // starving contact detection: only the cooling tier caps inference.
    handsMaxHz = step >= 4 ? (t.handsMaxHz <= 0 ? 20.0 : math.min(t.handsMaxHz, 20.0)) : t.handsMaxHz;
    final segment = !_virtual && occlusion && t.occlusionSegment;
    final sig = '${t.handsModel}/${t.handsDelegate}/${t.handsNumHands}/$handsMaxHz/${t.handsInputMaxSide}/${t.handsFastPrep}/${t.handsPadFit}/$blur/$segment/${t.occlusionSegThreshold}'
        '/${t.handsPad}/${t.handsPadMode}/${t.handsMinDetect}/${t.handsMinPresence}/${t.handsMinTracking}';
    if (sig != _applied) {
      try {
        await HandsChannel.configure(
          delegate: t.handsDelegate,
          model: t.handsModel,
          numHands: t.handsNumHands,
          maxHz: handsMaxHz,
          inputMaxSide: t.handsInputMaxSide,
          fastPrep: t.handsFastPrep,
          padFit: t.handsPadFit,
          segment: segment,
          segThreshold: t.occlusionSegThreshold,
          pad: t.handsPad,
          padMode: t.handsPadMode,
          minDetect: t.handsMinDetect,
          minPresence: t.handsMinPresence,
          minTracking: t.handsMinTracking,
        );
        _applied = sig;
      } catch (_) {}
    }
    // Do not request high transient clocks after the heat floor activates.
    _effectiveAdpf = t.adpf && _thermalStep < 2 && step < 4;
    final sustained = t.sustained || _thermalStep >= 2 || step >= 4;
    final hintSig = '$_effectiveAdpf/$sustained';
    if (hintSig != _hintsApplied) {
      _hintsApplied = hintSig;
      hintStats = await _hints.configure(adpf: _effectiveAdpf, sustained: sustained);
    }
    final hz = step >= 4 ? 30.0 : _preferredHz;
    _renderTargetHz = hz;
    final virtual = _virtual;
    if (hz != _refreshAsked || virtual != _virtualAsked) {
      try {
        refreshHz = await ShellChannel.refreshRate(hz, virtualEnvironment: virtual);
        _refreshAsked = hz;
        _virtualAsked = virtual;
      } catch (_) {}
    }
    notifyListeners();
  }

  /// `perf:probe`: each step for [holdMs], the frame times measured in it,
  /// one log row with the table; the ladder resumes after. The cost of each
  /// quality feature on this phone, at this heat, with these windows.
  Future<List<Map<String, Object?>>> probe({int holdMs = 5000, Future<void> Function(Duration)? wait}) async {
    final sleep = wait ?? (d) => Future<void>.delayed(d);
    final rows = <Map<String, Object?>>[];
    final keep = tunables.forceStep;
    _probing = true;
    try {
      for (var s = 0; s <= 3; s++) {
        tunables.forceStep = s;
        step = math.max(s, _thermalStep);
        if (_thermalStep > s) break;
        stepWhy = 'probe';
        await apply();
        await sleep(const Duration(milliseconds: 1000));
        _frames.clear();
        await sleep(Duration(milliseconds: holdMs - 1000));
        final w = FrameWindow.of(List<FrameTiming>.of(_frames), budgetMs);
        _frames.clear();
        rows.add({'step': s, 'what': stepName(s), ...w.toJson(), 'thermal': thermal, 'headroom': headroom});
      }
    } finally {
      tunables.forceStep = keep;
      _probing = false;
    }
    _ladder();
    await apply();
    return rows;
  }

  /// Effective native hand-mask policy. Do not mutate the saved user
  /// preference when the quality ladder temporarily disables occlusion.
  bool get nativeOcclusion => !_virtual && occlusion && tunables.ncOcclusion;

  Map<String, Object> nativeOcclusionConfig() => {
        ...tunables.ncOcclusionConfig(),
        'enabled': nativeOcclusion,
      };

  /// Native stats can lag the quality change. At the disabled step leave
  /// the pointer and ring to Flutter immediately, even if stats say 'on'.
  bool nativeOwnsPointer({required bool nativeCamera, required bool maskRunning}) =>
      nativeCamera && nativeOcclusion && maskRunning;

  bool get hot => level > 0 || step > 0;

  /// The HUD's warning, null when the phone is fine.
  String? get warning => step == 0 && level == 0
      ? null
      : '${level > 0 ? 'HOT: thermal $thermal' : 'busy'}${headroom == null ? '' : ' (headroom ${headroom!.toStringAsFixed(2)})'}, quality $step: ${stepName(step)}';

  /// For the metrics row.
  Map<String, Object?> summary() => {
        'level': level,
        'step': step,
        'step_why': stepWhy,
        'blur': blur,
        'shadows': shadows,
        'web_mip': webMipmaps,
        'occl': occlusion,
        'refresh_hz': refreshHz,
        'target_render_hz': _renderTargetHz,
        'thermal_step': _thermalStep,
        'native_fps': nativeStats['fps'],
        'hands_delegate': handsStats['activeDelegate'] ?? tunables.handsDelegate,
        'hands_model': handsStats['model'] ?? tunables.handsModel,
        'hands_num': tunables.handsNumHands,
        'hands_cap_hz': handsMaxHz,
        'hands_input': tunables.handsInputMaxSide,
        'hands_fast_prep': tunables.handsFastPrep,
        'seg': !_virtual && occlusion && tunables.occlusionSegment,
        'seg_ms': handsStats['segMs'],
        'seg_hz': handsStats['segHz'],
        'adpf': hintStats['sessions'],
      };
}

/// The frame times of a window of frames against a budget.
@immutable
class FrameWindow {
  const FrameWindow({
    required this.count,
    required this.b50,
    required this.b90,
    required this.r50,
    required this.r90,
    required this.v50,
    required this.t90,
    required this.lateShare,
    required this.fps,
    this.i50 = 0,
    this.i90 = 0,
    this.missShare = 0,
    this.wait50 = 0,
    this.wait90 = 0,
  });

  const FrameWindow.empty()
      : count = 0,
        b50 = 0,
        b90 = 0,
        r50 = 0,
        r90 = 0,
        v50 = 0,
        t90 = 0,
        lateShare = 0,
        fps = 0,
        i50 = 0,
        i90 = 0,
        missShare = 0,
        wait50 = 0,
        wait90 = 0;

  factory FrameWindow.of(List<FrameTiming> frames, double budgetMs) {
    if (frames.isEmpty) return const FrameWindow.empty();
    double ms(Duration d) => d.inMicroseconds / 1000;
    List<double> sorted(Iterable<double> v) => v.toList()..sort();
    double pct(List<double> s, double q) => s[((s.length - 1) * q).round()];
    final b = sorted(frames.map((f) => ms(f.buildDuration)));
    final r = sorted(frames.map((f) => ms(f.rasterDuration)));
    final v = sorted(frames.map((f) => ms(f.vsyncOverhead)));
    final t = sorted(frames.map((f) => ms(f.totalSpan)));
    final late = frames.where((f) => ms(f.buildDuration) > budgetMs || ms(f.rasterDuration) > budgetMs).length;
    double fps = 0;
    if (frames.length >= 2) {
      final span = frames.last.timestampInMicroseconds(FramePhase.vsyncStart) - frames.first.timestampInMicroseconds(FramePhase.vsyncStart);
      if (span > 0) fps = (frames.length - 1) * 1e6 / span;
    }
    // The intervals between frames' vsyncs (a frame every vsync at 60 Hz is
    // 16.7 ms each), the share of them over 1.5 refreshes (a missed vsync),
    // and how long a built frame waited for the raster thread (raster start
    // minus build finish: the raster thread still busy with the frame before).
    final iv = <double>[];
    for (var k = 1; k < frames.length; k++) {
      iv.add((frames[k].timestampInMicroseconds(FramePhase.vsyncStart) - frames[k - 1].timestampInMicroseconds(FramePhase.vsyncStart)) / 1000);
    }
    final ivs = sorted(iv);
    final waits = sorted(frames.map((f) => (f.timestampInMicroseconds(FramePhase.rasterStart) - f.timestampInMicroseconds(FramePhase.buildFinish)) / 1000));
    return FrameWindow(
      count: frames.length,
      b50: pct(b, 0.5),
      b90: pct(b, 0.9),
      r50: pct(r, 0.5),
      r90: pct(r, 0.9),
      v50: pct(v, 0.5),
      t90: pct(t, 0.9),
      lateShare: late / frames.length,
      fps: fps,
      i50: ivs.isEmpty ? 0 : pct(ivs, 0.5),
      i90: ivs.isEmpty ? 0 : pct(ivs, 0.9),
      missShare: ivs.isEmpty ? 0 : ivs.where((x) => x > 1.5 * budgetMs).length / ivs.length,
      wait50: pct(waits, 0.5),
      wait90: pct(waits, 0.9),
    );
  }

  final int count;
  final double b50, b90, r50, r90, v50, t90, lateShare, fps;

  /// Frame intervals (vsync to vsync) p50 and p90, ms; the share over 1.5
  /// refreshes; build finish to raster start p50 and p90, ms.
  final double i50, i90, missShare, wait50, wait90;

  double get worstP50 => math.max(b50, r50);
  double get worstP90 => math.max(b90, r90);

  static double _r1(double v) => (v * 10).round() / 10;

  Map<String, Object?> toJson() => {
        'n': count,
        'fps': _r1(fps),
        'b50': _r1(b50),
        'b90': _r1(b90),
        'r50': _r1(r50),
        'r90': _r1(r90),
        'vsync50': _r1(v50),
        't90': _r1(t90),
        'late': (lateShare * 100).round() / 100,
        'i50': _r1(i50),
        'i90': _r1(i90),
        'miss': (missShare * 100).round() / 100,
        'wait50': _r1(wait50),
        'wait90': _r1(wait90),
      };

  String describe() => '$count frames, ${_r1(fps)} fps, build ${_r1(b50)}/${_r1(b90)} ms, raster ${_r1(r50)}/${_r1(r90)} ms, ${(lateShare * 100).round()}% late';
}

/// The performance hint channel (Kotlin PerfHints); a seam for tests.
class PerfHintsPort {
  const PerfHintsPort();

  Future<void> report({required List<int> ui, required List<int> raster}) async {
    try {
      await PerfChannel.report(ui: ui, raster: raster);
    } catch (_) {}
  }

  Future<Map<String, dynamic>> configure({required bool adpf, required bool sustained}) async {
    try {
      await PerfChannel.enable(adpf);
      return await PerfChannel.sustained(sustained);
    } catch (e) {
      return {'error': '$e'};
    }
  }
}
