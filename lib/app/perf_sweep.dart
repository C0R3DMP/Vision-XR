import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../core/window_manager.dart';
import '../shell/shell_windows.dart';
import 'di.dart';
import 'perf_governor.dart';

/// Runtime switches that take parts of the frame away, for measuring what
/// each part costs on the phone. None of them is
/// saved; `perf:set <key>=<value>` sets them, `perf:sweep` steps through
/// them by itself.
class PerfOverrides {
  PerfOverrides._();

  /// Only these window ids are drawn (null: all of them).
  static Set<String>? onlyWindows;

  /// The eye's content drawn at this scale of its px (1.0 normal, 0.5 a
  /// quarter of the pixels): a cost that drops about four times with it is
  /// fill bound.
  static double eyeScale = 1.0;

  /// The camera image drawn (the room and the hands' copy of it).
  static bool passthrough = true;

  /// The scene follows the head at a paced rate while the native compositor
  /// is on (lib/core/throttled_listenable.dart); off = every pose change.
  static bool uiPace = true;

  /// The lens pass (the per-eye warp of shaders/lens.frag).
  static bool lensPass = true;

  /// Only the left eye drawn (the right one left black): the cost of the
  /// second copy of everything.
  static bool oneEye = false;

  /// System windows drawn once into an image shown in both eyes
  /// (WindowSnapshot) instead of drawn twice under a changing perspective.
  /// On by default since 2026-11-17 (emulator, interleaved with the head
  /// swaying: raster p50 41.6 to 29.8 ms, p90 89 to 42 ms; both eyes show the
  /// same pixels); Settings > Developer saves the choice ([snapshotDefault]).
  static bool snapshotWindows = true;

  /// What [reset] returns [snapshotWindows] to: the saved choice
  /// (settings.json `snapshotWindows`).
  static bool snapshotDefault = true;

  /// The drawn head pose turned by a slow synthetic sway (10 degrees of yaw
  /// at 0.5 Hz) for measuring a moving head on a phone lying still. Flutter
  /// path only (under the native compositor it would not match the pose
  /// strip).
  static bool spin = false;

  /// Bumped on every change, so the shell redraws.
  static final ValueNotifier<int> changed = ValueNotifier(0);

  static const keys = ['eyeScale', 'passthrough', 'lensPass', 'oneEye', 'onlyWindows', 'snapshotWindows', 'spin', 'uipace'];

  static bool _on(String v) => v == 'on' || v == 'true' || v == '1';

  /// `perf:set` for these keys; false when the key is not one of them.
  static bool set(String key, String value) {
    switch (key) {
      case 'eyeScale':
        final s = double.tryParse(value);
        if (s == null) return false;
        eyeScale = s.clamp(0.1, 1.0);
      case 'uipace':
        uiPace = _on(value);
      case 'passthrough':
        passthrough = _on(value);
      case 'lensPass':
        lensPass = _on(value);
      case 'oneEye':
        oneEye = _on(value);
      case 'snapshotWindows':
        snapshotWindows = _on(value);
      case 'spin':
        spin = _on(value);
      case 'onlyWindows':
        onlyWindows = value == 'all' || value.isEmpty ? null : value.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toSet();
      default:
        return false;
    }
    changed.value++;
    return true;
  }

  static void reset() {
    onlyWindows = null;
    eyeScale = 1.0;
    passthrough = true;
    lensPass = true;
    oneEye = false;
    snapshotWindows = snapshotDefault;
    spin = false;
    changed.value++;
  }

  static bool shows(String windowId) => onlyWindows == null || onlyWindows!.contains(windowId);

  static Map<String, Object?> toJson() => {
        'eye_scale': eyeScale,
        'passthrough': passthrough,
        'lens': lensPass,
        'one_eye': oneEye,
        'snapshot': snapshotWindows,
        'spin': spin,
        'only': onlyWindows?.join(','),
      };
}

/// How late the UI thread's event loop runs: a timer every 50 ms, how much
/// after its due time it fired. Large values with short builds mean the UI
/// thread is busy outside the frames (platform messages, decoding, logging),
/// which misses vsyncs that the frame timings do not show.
class UiLagProbe {
  Timer? _timer;
  final Stopwatch _clock = Stopwatch();
  int _lastUs = 0;
  final List<double> _lagMs = [];

  void start() {
    _clock.start();
    _lastUs = _clock.elapsedMicroseconds;
    _timer ??= Timer.periodic(const Duration(milliseconds: 50), (_) {
      // How much longer than 50 ms since the last call: a stall counts once,
      // at its full length. Before, the due time advanced 50 ms per call,
      // but a late periodic timer skips the ticks it missed, so after the
      // first stall every sample read 50 ms per skipped tick too late (the
      // emulator's sweep showed ui lag 100 to 170 ms even at floor).
      final now = _clock.elapsedMicroseconds;
      _lagMs.add(((now - _lastUs - 50000).clamp(0, 1 << 30)) / 1000);
      _lastUs = now;
      if (_lagMs.length > 400) _lagMs.removeAt(0);
    });
  }

  /// The p50 and p90 since the last call, ms.
  ({double p50, double p90, double max}) take() {
    if (_lagMs.isEmpty) return (p50: 0, p90: 0, max: 0);
    final s = [..._lagMs]..sort();
    _lagMs.clear();
    double r1(double v) => (v * 10).round() / 10;
    return (p50: r1(s[s.length ~/ 2]), p90: r1(s[((s.length - 1) * 0.9).round()]), max: r1(s.last));
  }
}

/// One step of the sweep: what it changes, and how long it settles before
/// the frames are measured.
class SweepStep {
  const SweepStep(this.name, this.enter, {this.settleMs = 2500});
  final String name;
  final Future<void> Function() enter;
  final int settleMs;
}

/// `perf:sweep`: steps through the frame's parts by itself (about 8 s each),
/// and logs one row per step (tag perf, `sweep`) with the frame times, the
/// frame intervals, the UI thread's lag and the hands' rate, then one table.
/// The figures stay in memory. The wearer's windows are
/// hidden (not closed) for the window steps and come back after; the
/// sweep's own windows are closed at the end. Hands and the switches go back
/// to what they were.
class PerfSweep {
  PerfSweep(this.rt);

  final OrionRuntime rt;
  static String? current;
  static bool running = false;

  final List<FrameTiming> _frames = [];

  void _onTimings(List<FrameTiming> t) => _frames.addAll(t);

  static const sysId = 'sweep-sys';
  static const sys2Id = 'sweep-sys2';
  static const webId = 'sweep-web';

  /// A static page and an animated one (a full-page canvas redrawn on every
  /// animation frame), both with no network.
  static const String staticPage = 'data:text/html;charset=utf-8,'
      '%3Chtml%3E%3Cbody%20style%3D%22margin%3A0%3Bbackground%3A%23223%3Bcolor%3A%23eee%3Bfont%3A40px%20sans-serif%22%3E'
      '%3Ch1%3EOrion%20sweep%3C%2Fh1%3E%3Cp%3EA%20static%20page.%3C%2Fp%3E%3C%2Fbody%3E%3C%2Fhtml%3E';

  static String animatedPage() => 'data:text/html;charset=utf-8,${Uri.encodeComponent('''
<html><body style="margin:0;background:#000"><canvas id="c" style="width:100vw;height:100vh;display:block"></canvas><script>
var c=document.getElementById('c'),g=c.getContext('2d'),t=0;
function f(){c.width=innerWidth;c.height=innerHeight;t++;var w=c.width,h=c.height;
for(var i=0;i<12;i++){g.fillStyle='hsl('+((t*3+i*30)%360)+',70%,50%)';g.fillRect((t*7+i*w/12)%w,0,w/12,h);}
g.fillStyle='#fff';g.font='48px sans-serif';g.fillText('frame '+t,40,80);requestAnimationFrame(f);}f();
</script></body></html>''')}';

  WindowSpec _sysSpec(String id, WindowSpec base) => WindowSpec(
        id: id,
        title: base.title,
        kind: base.kind,
        content: base.content,
        texturePx: base.texturePx,
        widthM: base.widthM,
      );

  Future<void> _setHands({String? delegate, double? maxHz, String? model}) async {
    final t = rt.handTunables;
    if (model != null) t.handsModel = model;
    if (delegate != null) t.handsDelegate = delegate;
    if (maxHz != null) t.handsMaxHz = maxHz;
    await rt.perf.apply();
  }

  Future<void> _farther(String id) async {
    final w = rt.windows.byId(id);
    if (w == null) return;
    final a = w.anchor;
    rt.windows.move(id, WindowAnchor(yaw: a.yaw, pitch: a.pitch, distanceM: 4.0, frame: a.frame));
  }

  Future<void> _nearer(String id, double distanceM) async {
    final w = rt.windows.byId(id);
    if (w == null) return;
    final a = w.anchor;
    rt.windows.move(id, WindowAnchor(yaw: a.yaw, pitch: a.pitch, distanceM: distanceM, frame: a.frame));
  }

  Future<List<Map<String, Object?>>> run({int measureMs = 6000}) async {
    if (running) return const [];
    running = true;
    final t = rt.handTunables;
    final keepDelegate = t.handsDelegate;
    final keepMaxHz = t.handsMaxHz;
    final keepModel = t.handsModel;
    final keepForce = t.forceStep;
    final keepSnapshot = PerfOverrides.snapshotWindows;
    // The quality step held where it is, so the ladder does not move under
    // the measurement.
    t.forceStep = rt.perf.step;
    final rows = <Map<String, Object?>>[];
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    final lag = UiLagProbe()..start();
    final settingsSpec = ShellWindows.settings(rt);
    final envSpec = ShellWindows.environments(rt.settings);
    var sysDistance = 1.2;
    final steps = <SweepStep>[
      SweepStep('base', () async {}),
      SweepStep('hands_gpu', () => _setHands(delegate: 'gpu', maxHz: 0), settleMs: 4000),
      SweepStep('hands_off', () => _setHands(maxHz: 0.05)),
      SweepStep('hands_cpu', () => _setHands(delegate: 'cpu', maxHz: 0), settleMs: 5000),
      // The lite landmark model on each delegate.
      SweepStep('hands_lite_cpu', () => _setHands(delegate: 'cpu', maxHz: 0, model: 'lite'), settleMs: 5000),
      SweepStep('hands_lite_gpu', () => _setHands(delegate: 'gpu', maxHz: 0, model: 'lite'), settleMs: 5000),
      SweepStep('win0', () async {
        await _setHands(delegate: keepDelegate, maxHz: keepMaxHz, model: keepModel);
        PerfOverrides.set('onlyWindows', 'none');
      }, settleMs: 4000),
      SweepStep('sys1', () async {
        // Drawn as widgets here (the snapshot is its own step below).
        PerfOverrides.set('snapshotWindows', 'off');
        PerfOverrides.set('onlyWindows', sysId);
        await rt.windows.open(_sysSpec(sysId, settingsSpec));
        sysDistance = rt.windows.byId(sysId)?.anchor.distanceM ?? 1.2;
      }, settleMs: 3000),
      SweepStep('sys1_far', () => _farther(sysId)),
      // The head moving (a synthetic sway): the window's perspective changes
      // every frame, as when worn; then the same with the window drawn once
      // into an image for both eyes.
      SweepStep('sys1_spin', () async {
        await _nearer(sysId, sysDistance);
        PerfOverrides.set('spin', 'on');
      }),
      SweepStep('sys1_spin_snap', () async => PerfOverrides.set('snapshotWindows', 'on')),
      SweepStep('web_static', () async {
        PerfOverrides.set('spin', 'off');
        PerfOverrides.set('snapshotWindows', 'off');
        PerfOverrides.set('onlyWindows', webId);
        await rt.windows.open(WindowSpec(id: webId, title: 'Sweep', kind: WindowKind.web, url: staticPage, texturePx: const Size(1280, 720), widthM: 0.9));
      }, settleMs: 6000),
      SweepStep('web_anim', () async {
        await rt.windows.navigate(webId, animatedPage());
      }, settleMs: 4000),
      SweepStep('web_anim_far', () => _farther(webId), settleMs: 4000),
      SweepStep('three', () async {
        PerfOverrides.set('snapshotWindows', 'off');
        await _nearer(webId, 1.2);
        await rt.windows.open(_sysSpec(sys2Id, envSpec));
        PerfOverrides.set('onlyWindows', '$sysId,$webId,$sys2Id');
      }, settleMs: 4000),
      SweepStep('three_spin', () async => PerfOverrides.set('spin', 'on')),
      SweepStep('three_spin_snap', () async => PerfOverrides.set('snapshotWindows', 'on')),
      SweepStep('base_again', () async {
        PerfOverrides.set('spin', 'off');
        PerfOverrides.set('snapshotWindows', keepSnapshot ? 'on' : 'off');
        for (final id in [sysId, sys2Id, webId]) {
          await rt.windows.close(id);
        }
        PerfOverrides.set('onlyWindows', 'all');
      }),
      SweepStep('eye_half', () async => PerfOverrides.set('eyeScale', '0.5')),
      SweepStep('no_passthrough', () async {
        PerfOverrides.set('eyeScale', '1');
        PerfOverrides.set('passthrough', 'off');
      }),
      SweepStep('no_lens', () async {
        PerfOverrides.set('passthrough', 'on');
        PerfOverrides.set('lensPass', 'off');
      }),
      SweepStep('one_eye', () async {
        PerfOverrides.set('lensPass', 'on');
        PerfOverrides.set('oneEye', 'on');
      }),
      SweepStep('floor', () async {
        // Nothing but the frame itself: no windows, no camera, no lens, no hands.
        PerfOverrides.set('oneEye', 'off');
        PerfOverrides.set('onlyWindows', 'none');
        PerfOverrides.set('passthrough', 'off');
        PerfOverrides.set('lensPass', 'off');
        await _setHands(maxHz: 0.05);
      }, settleMs: 3000),
    ];
    try {
      for (var i = 0; i < steps.length; i++) {
        final s = steps[i];
        current = s.name;
        try {
          await s.enter();
        } catch (_) {}
        await Future<void>.delayed(Duration(milliseconds: s.settleMs));
        _frames.clear();
        lag.take();
        rt.warpStats.take();
        final builds0 = _buildCount;
        final sw = Stopwatch()..start();
        await Future<void>.delayed(Duration(milliseconds: measureMs));
        final w = FrameWindow.of(List<FrameTiming>.of(_frames), rt.perf.budgetMs);
        final l = lag.take();
        final row = <String, Object?>{
          'i': i,
          'step': s.name,
          ...w.toJson(),
          'builds_s': ((_buildCount - builds0) * 1000 / sw.elapsedMilliseconds * 10).round() / 10,
          'ui_lag50': l.p50,
          'ui_lag90': l.p90,
          'ui_lag_max': l.max,
          'hands_hz': (rt.hands.rateHz * 10).round() / 10,
          'hands_ms': (rt.hands.inferenceMs * 10).round() / 10,
          'hands_delegate': rt.perf.handsStats['activeDelegate'],
          'hands_model': rt.perf.handsStats['model'],
          'windows_drawn': rt.windows.windows.where((x) => PerfOverrides.shows(x.id)).length,
          'thermal': rt.perf.thermal,
          'headroom': rt.perf.headroom,
          'refresh_hz': rt.perf.refreshHz,
          ...PerfOverrides.toJson(),
        };
        rows.add(row);
      }
    } finally {
      current = null;
      for (final id in [sysId, sys2Id, webId]) {
        if (rt.windows.byId(id) != null) await rt.windows.close(id);
      }
      PerfOverrides.reset();
      PerfOverrides.set('snapshotWindows', keepSnapshot ? 'on' : 'off');
      t.handsDelegate = keepDelegate;
      t.handsMaxHz = keepMaxHz;
      t.handsModel = keepModel;
      t.forceStep = keepForce;
      await rt.perf.apply();
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      running = false;
    }
    return rows;
  }

  /// Shell builds (the shell counts them; one per frame it asks for).
  static int _buildCount = 0;
  static void countBuild() => _buildCount++;
}
