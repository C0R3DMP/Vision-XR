import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:orion_glass/orion_glass.dart';

import '../app/di.dart';
import '../app/perf_governor.dart';
import '../app/perf_sweep.dart' show PerfOverrides;
import 'settings_panel.dart';

/// The pose gate presets: how many tracked
/// frames ARCore's pose needs before it moves anything, and the largest step
/// in one camera frame it may take.
const Map<String, (int, double)> poseGates = {
  'off': (1, 0),
  'normal': (15, 6),
  'strict': (30, 4),
};

/// What Settings > Developer reads and changes. [DeveloperControls.of] binds
/// it to the running app; tests give their own.
class DeveloperControls {
  DeveloperControls({
    required this.native,
    required this.nativeState,
    required this.setNative,
    required this.snapshots,
    required this.setSnapshots,
    required this.handsModel,
    required this.setHandsModel,
    required this.forceStep,
    required this.step,
    required this.setForceStep,
    required this.sync,
    required this.setSync,
    required this.camClock,
    required this.setCamClock,
    required this.rayFilter,
    required this.setRayFilter,
    required this.push,
    required this.setPush,
    required this.pushGain,
    required this.setPushGain,
    required this.gate,
    required this.setGate,
    required this.reset,
    String Function()? pinchSensitivity,
    void Function(String)? setPinchSensitivity,
    bool Function()? handsInFront,
    void Function(bool)? setHandsInFront,
    String Function()? handsInFrontState,
    String Function()? handsDelegate,
    void Function(String)? setHandsDelegate,
    bool Function()? holdStill,
    void Function(bool)? setHoldStill,
    String Function()? holdState,
    double Function()? leashM,
    void Function(double)? setLeashM,
  })  : holdStill = holdStill ?? (() => true),
        setHoldStill = setHoldStill ?? ((_) {}),
        holdState = holdState ?? (() => ''),
        leashM = leashM ?? (() => 4),
        setLeashM = setLeashM ?? ((_) {}),
        handsDelegate = handsDelegate ?? (() => 'gpu'),
        setHandsDelegate = setHandsDelegate ?? ((_) {}),
        pinchSensitivity = pinchSensitivity ?? (() => 'normal'),
        setPinchSensitivity = setPinchSensitivity ?? ((_) {}),
        handsInFront = handsInFront ?? (() => true),
        setHandsInFront = setHandsInFront ?? ((_) {}),
        handsInFrontState = handsInFrontState ?? (() => '');

  final bool Function() native;
  final String Function() nativeState;
  final void Function(bool) setNative;
  final bool Function() snapshots;
  final void Function(bool) setSnapshots;
  final String Function() handsModel;
  final void Function(String) setHandsModel;

  /// -1: the ladder decides.
  final int Function() forceStep;
  final int Function() step;
  final void Function(int) setForceStep;

  /// warp, smooth or frame (spatial `sync`).
  final String Function() sync;
  final void Function(String) setSync;

  /// auto, arcore or android (spatial `camClock`).
  final String Function() camClock;
  final void Function(String) setCamClock;

  /// new, previous or custom (HandTunables.rayFilter).
  final String Function() rayFilter;
  final void Function(String) setRayFilter;

  final bool Function() push;
  final void Function(bool) setPush;
  final double Function() pushGain;
  final void Function(double) setPushGain;

  /// off, normal or strict ([poseGates]); 'custom' when set otherwise.
  final String Function() gate;
  final void Function(String) setGate;

  final void Function() reset;

  /// The native compositor's hand mask and what it is doing.
  final bool Function() handsInFront;
  final void Function(bool) setHandsInFront;
  final String Function() handsInFrontState;

  /// Where the hand model runs: gpu or cpu.
  final String Function() handsDelegate;
  final void Function(String) setHandsDelegate;

  /// Hold the position while the wearer sits still (spatial `zupt`), what
  /// the motion reads now, and the leash in metres (spatial `leashM`, 0 off).
  final bool Function() holdStill;
  final void Function(bool) setHoldStill;
  final String Function() holdState;
  final double Function() leashM;
  final void Function(double) setLeashM;

  /// The leash choices, metres (0 off).
  static const List<double> leashChoices = [4, 6, 2, 0];

  /// normal or high.
  final String Function() pinchSensitivity;
  final void Function(String) setPinchSensitivity;


  factory DeveloperControls.of(OrionRuntime rt) {
    final t = rt.handTunables;
    void applyPerf() {
      unawaited(rt.perf.tick().then((_) => rt.perf.apply()));
      unawaited(t.save(rt.settings.dir));
    }

    // The same path as adb: saved, applied, and logged (tags spatial, hands).
    Future<void> spatial(String kv) => rt.spatialCommand('set $kv');
    Future<void> hands(String kv) async {
      await rt.handsCommand('set $kv');
      await rt.handsCommand('save');
    }

    late final DeveloperControls c;
    c = DeveloperControls(
      native: () => rt.spatial.passthrough == 'native',
      nativeState: () {
        final nc = rt.compositor;
        if (nc.active) return 'running';
        return rt.spatial.passthrough == 'native' ? 'not running (${nc.reason})' : 'off';
      },
      setNative: (v) {
        // Saved (on by default since 2026-11-18); a failing picture still
        // turns it off for the run by itself.
        unawaited(rt.setPassthroughSaved(v));
      },
      snapshots: () => rt.settings.snapshotWindows,
      setSnapshots: (v) {
        rt.settings.snapshotWindows = v;
        PerfOverrides.snapshotDefault = v;
        PerfOverrides.set('snapshotWindows', v ? 'on' : 'off');
      },
      handsModel: () => t.handsModel,
      setHandsModel: (m) {
        t.handsModel = m;
        applyPerf();
      },
      forceStep: () => t.forceStep,
      step: () => rt.perf.step,
      setForceStep: (s) {
        t.forceStep = s;
        applyPerf();
      },
      sync: () => rt.spatial.warp ? 'warp' : (rt.spatial.syncToFrame ? 'frame' : 'smooth'),
      setSync: (v) {
        unawaited(spatial('sync=$v'));
      },
      camClock: () => rt.spatial.camClock,
      setCamClock: (v) {
        unawaited(spatial('camClock=$v'));
      },
      rayFilter: () => t.rayFilter,
      setRayFilter: (v) {
        unawaited(hands('rayFilter=$v'));
      },
      push: () => t.pushEnabled,
      setPush: (v) {
        unawaited(hands('pushEnabled=$v'));
      },
      pushGain: () => t.pushGain,
      setPushGain: (g) {
        unawaited(hands('pushGain=$g'));
      },
      gate: () {
        for (final e in poseGates.entries) {
          if (rt.spatial.stableFrames == e.value.$1 && rt.spatial.maxStepCm == e.value.$2) return e.key;
        }
        return 'custom';
      },
      setGate: (g) {
        final (frames, cm) = poseGates[g] ?? poseGates['normal']!;
        unawaited(spatial('stableFrames=$frames').then((_) => spatial('maxStepCm=$cm')));
      },
      handsInFront: () => t.ncOcclusion,
      setHandsInFront: (v) {
        unawaited(hands('ncOcclusion=$v'));
      },
      handsInFrontState: () {
        final nc = rt.compositor;
        if (!t.ncOcclusion) return 'off';
        if (!nc.active) return 'needs the 60 Hz compositor';
        if (!nc.nativeCamera) return 'needs the ARCore camera';
        final m = nc.stats['hand_mask'];
        return m == null ? 'starting' : '$m';
      },
      holdStill: () => rt.spatial.zupt,
      setHoldStill: (v) {
        unawaited(spatial('zupt=${v ? 'on' : 'off'}'));
      },
      holdState: () {
        final h = rt.zuptStats();
        return '${h['ar_motion']}, ${h['ar_rej_cm_min']} cm held in the last minute, world corrected ${h['ar_offset_m']} m';
      },
      leashM: () => rt.spatial.leashM,
      setLeashM: (m) {
        unawaited(spatial('leashM=$m'));
      },
      handsDelegate: () => t.handsDelegate,
      setHandsDelegate: (v) {
        t.handsDelegate = v;
        applyPerf();
      },
      pinchSensitivity: () => t.pinchSensitivity,
      setPinchSensitivity: (v) {
        unawaited(hands('pinchSensitivity=$v'));
      },
      reset: () {
        c.setSnapshots(true);
        unawaited(rt.settings.save());
        if (!c.native()) c.setNative(true);
        c.setHandsModel('full');
        if (c.handsDelegate() != 'gpu') c.setHandsDelegate('gpu');
        c.setForceStep(-1);
        final (frames, cm) = poseGates['normal']!;
        unawaited(() async {
          await spatial('sync=warp');
          await spatial('camClock=auto');
          await spatial('stableFrames=$frames');
          await spatial('maxStepCm=$cm');
          await spatial('zupt=on');
          await spatial('leashM=4');
          await rt.handsCommand('set rayFilter=new');
          await rt.handsCommand('set pushEnabled=true');
          await rt.handsCommand('set pushGain=4');
          await rt.handsCommand('set pinchSensitivity=normal');
          await rt.handsCommand('set ncOcclusion=true');
          // The trained hand models: all off.
          await rt.handsCommand('set pinchModel=rule');
          await rt.handsCommand('set handMask=capsule');
          await rt.handsCommand('set handDetector=palm');
          await rt.handsCommand('set handModel=mediapipe');
          await rt.handsCommand('save');
        }());
      },
    );
    return c;
  }
}

/// Settings > Developer: the frame, tracking and hand switches the headset
/// needs without a cable, each with its value now. Every change is saved and
/// logged (tags perf, spatial and hands).
abstract final class DeveloperSection {
  static const String label = 'Developer';

  static void register(OrionRuntime rt) => registerWith(DeveloperControls.of(rt));

  static void registerWith(DeveloperControls c) => SettingsPanel.register(
        SettingsSection(
          label: label,
          icon: GlassIcons.gear,
          color: const Color(0xFF8E8E93),
          build: (context, r) => cards(r, c),
        ),
      );

  /// Cards other parts of the app add at the end (the hand models' figures).
  static final List<List<Widget> Function(SettingsRows r)> extraCards = <List<Widget> Function(SettingsRows r)>[];

  /// The next value of a choice, wrapping round.
  static String next(List<String> choices, String now) => choices[(choices.indexOf(now) + 1) % choices.length];

  static List<Widget> cards(SettingsRows r, DeveloperControls c) {
    final auto = c.forceStep() < 0;
    final step = c.step();
    final filter = c.rayFilter();
    return [
      r.card([
        r.toggle('60 Hz compositor', c.native(), c.setNative,
            detail: 'The room and the windows turned to the newest head pose at the display rate. '
                'On by default; it turns itself off for the run if the picture fails. Now: ${c.nativeState()}',
            save: false),
        r.toggle('Hands in front of windows', c.handsInFront(), c.setHandsInFront,
            detail: 'Your real hands drawn over the windows and the bars, cut from the camera at their edges. Now: ${c.handsInFrontState()}',
            save: false),
        r.toggle('Window snapshots', c.snapshots(), c.setSnapshots,
            detail: 'System windows drawn once into an image for both eyes: less work while the head moves'),
      ]),
      r.card([
        r.button('Head sync', c.sync(), () => c.setSync(next(const ['warp', 'smooth', 'frame'], c.sync())),
            detail: 'warp: windows at the newest head pose, the room turned to match; smooth: the newest pose, '
                'the room as captured; frame: all at the camera frame. Tap to change'),
        r.button('Camera clock', c.camClock(), () => c.setCamClock(next(const ['auto', 'arcore', 'android'], c.camClock())),
            detail: 'Which timestamp says when a camera frame was taken. Tap to change'),
        r.button('World windows wait for stable tracking', c.gate(), () => c.setGate(next(const ['normal', 'strict', 'off'], c.gate())),
            detail: 'normal: 15 tracked frames, faster than 6 cm a frame is taken out; strict: 30 frames, 4 cm; off: no wait. Tap to change'),
        r.toggle('Hold position while I sit still', c.holdStill(), c.setHoldStill,
            detail: 'While the phone feels no movement, the tracking cannot move you and the windows stay where you see them. '
                'Now: ${c.holdState()}',
            save: false),
        r.button('Leash', c.leashM() <= 0 ? 'off' : '${c.leashM().toStringAsFixed(0)} m', () {
          final i = DeveloperControls.leashChoices.indexOf(c.leashM());
          c.setLeashM(DeveloperControls.leashChoices[(i + 1) % DeveloperControls.leashChoices.length]);
        }, detail: 'A window placed within reach that ends this much farther away without you walking is drift: the view is corrected. Tap to change'),
      ]),
      r.card([
        r.toggle('Previous hand smoothing', filter == 'previous', (v) => c.setRayFilter(v ? 'previous' : 'new'),
            detail: filter == 'custom'
                ? 'Now: custom values set over adb'
                : 'On: 1.4 Hz, beta 0.035 (before 2026-11-17). Off: 1.0 Hz, beta 0.15. Now: $filter',
            save: false),
        r.button('Pinch sensitivity', c.pinchSensitivity(), () => c.setPinchSensitivity(next(const ['normal', 'high'], c.pinchSensitivity())),
            detail: 'normal: a pinch near the camera counts from 0.36 of the hand size, or when the fingers close fast and stop; '
                'high: a little sooner. Tap to change'),
        r.toggle('Lite hand model', c.handsModel() == 'lite', (v) => c.setHandsModel(v ? 'lite' : 'full'),
            detail: 'About twice as fast, landmarks a little less exact. Now: ${c.handsModel()}', save: false),
        r.button('Hand model on', c.handsDelegate().toUpperCase(), () => c.setHandsDelegate(next(const ['gpu', 'cpu'], c.handsDelegate())),
            detail: 'GPU: faster on this phone so far (35 to 45 ms against 72 to 85 ms on the CPU), shared with the '
                'compositor; CPU: off the GPU, slower. Tap to change'),
        r.toggle('Grab depth', c.push(), c.setPush,
            detail: 'Bring a held window nearer or push it away with the hand. Gain now ${c.pushGain().toStringAsFixed(1)}', save: false),
        if (c.push())
          r.slider('Grab depth gain ${c.pushGain().toStringAsFixed(1)}', c.pushGain().clamp(2.0, 6.0), 2, 6, 8, c.setPushGain),
      ]),
      r.card([
        r.toggle('Automatic quality', auto, (v) => c.setForceStep(v ? -1 : step),
            detail: 'Steps down when frames run late or the phone is hot. Heat protection remains active even in manual mode. Now step $step: ${PerfGovernor.stepName(step)}', save: false),
        if (!auto)
          r.slider('Quality step ${c.forceStep()}: ${PerfGovernor.stepName(c.forceStep())}', c.forceStep().clamp(0, 4).toDouble(), 0, 4, 4,
              (x) => c.setForceStep(x.round())),
      ]),
      r.card([
        r.button('Developer settings', 'Reset', c.reset,
            detail: 'Snapshots on, compositor on, hands in front, warp, clock auto, normal wait, hold while still, leash 4 m, new smoothing, grab depth on at 4, normal pinch, full model, automatic quality, the trained hand models off'),
      ]),
      for (final f in extraCards) ...f(r),
    ];
  }
}
