import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'spatial.dart';

/// The spatial switches and the windows' anchor modes, stored as
/// spatial.json in the app's external files dir and changed over adb:
///
///     adb shell am broadcast -a dev.orion.vision.COMMAND --es text "spatial:set arcore=off"
///
/// Keys: `arcore` on/off (off: CameraX and the rotation sensor, as before
/// 6DoF; takes effect at the next camera start, `spatial:restart`), `sync`
/// frame/smooth (what the windows are drawn with while ARCore tracks),
/// `rollSign` 1/-1 (ARCore's roll), `focus` auto/fixed, `aspect`
/// auto/4:3/16:9 (the passthrough stream's shape), `maxWidth` (the
/// passthrough's widest stream, px), `cpuWidth` (the hands' image, px),
/// `output` fit/texture (the passthrough surface sized to what the eye
/// shows, or the full texture).
/// Verbs: `set`, `save`, `stats`, `restart`, `mode <id> <mode>` (also
/// `window:mode`).
class SpatialSettings extends ChangeNotifier {
  SpatialSettings(this.dir);

  final Directory dir;

  bool arcore = true;
  bool syncToFrame = true;

  /// `sync=warp` (the default since 2026-11-17): the windows at the newest
  /// sensor pose every display frame, the passthrough turned to match.
  bool warp = true;
  double rollSign = 1;
  bool autoFocus = true;

  /// 'auto' (the most pixels, 4:3 before 16:9 at a tie), '4:3' or '16:9'.
  String aspect = 'auto';
  int maxWidth = 1920;
  int cpuWidth = 640;
  /// 'fit': ARCore's surface is as wide as the passthrough is drawn (one
  /// resample in Kotlin with four taps, then about one to one); 'texture':
  /// the texture's own size (Flutter scales it).
  bool outputFit = true;

  /// A jump of the head across a tracking loss larger than this (metres)
  /// is taken as a new ARCore world and re-anchored; 0 never (the default:
  /// ARCore keeps its world through a loss, and a walk while lost is real).
  double rebaseM = 0;

  /// The passthrough surface never blocks ARCore's thread on Flutter
  /// (eglSwapInterval 0; `spatial:set swapAsync=off` waits as before).
  bool swapAsync = true;

  /// After a tracking loss, the head's pose eases from the one the rotation
  /// sensor carried to ARCore's over this long (ms; 0 jumps at once).
  int blendMs = 300;

  /// Kept for older spatial.json files; this build logs nothing.
  double poseLogS = 2;

  /// Placed windows remembered in memory for this run (lib/core/places.dart).
  bool places = true;

  /// Pose gating (HeadTracker): tracking frames in a row before ARCore's
  /// pose is used, the largest head step per camera frame (cm), and the jump
  /// at a return that re-anchors silently (cm).
  int stableFrames = 15;
  double maxStepCm = 6;
  double reanchorCm = 15;
  double reanchorDeg = 5;

  /// Hold the position while the wearer sits still, the leash
  /// (m; 0 off), the re-anchor on every return, and the still detector's
  /// thresholds (m/s^2 RMS still and moving, rad/s RMS still).
  bool zupt = true;
  double leashM = 4;
  bool holdReturn = true;
  double stillAcc = 0.25;
  double moveAcc = 0.6;
  double stillGyro = 0.8;

  /// The "move the phone slowly" hint in the view (off: no prompts, the
  /// my rule of 2026-11-17).
  bool hint = false;

  /// The ARCore config with the CPU image nearest [cpuWidth] first (ARCore
  /// tracks from that stream); off: its shape first, as before.
  bool smallCpu = true;

  /// Who draws the room at the display's rate:
  /// 'native' (the default since 2026-11-18, after my run of
  /// fd47deb at 59.6 fps: the native compositor draws the camera and the
  /// lens pass at 60 Hz and turns Flutter's layer to the newest head
  /// rotation every display frame) or 'flutter' (Flutter draws everything).
  /// It still turns itself off for the run when the picture fails.
  String passthrough = 'native';

  /// What spatial.json keeps for [passthrough] (key `passthroughMode`).
  /// Settings > Developer and `spatial:set passthrough=...` set both. A file
  /// from before (key `passthrough`) held 'flutter', the old default, not a
  /// choice; its 'native' was one (set over adb) and is kept.
  String passthroughSaved = 'native';

  /// [passthrough] for this run only, not saved.
  void setSessionPassthrough(String v) {
    if (v != 'flutter' && v != 'native') return;
    passthrough = v;
    notifyListeners();
  }

  /// The native compositor's prediction of the head's rotation ahead of the
  /// newest sensor sample (ms; 0 none), and its texture flips (false: the
  /// buffers' first row is the picture's top, as Android's are).
  double ncPredictMs = 0;
  bool ncFlipCam = false;
  bool ncFlipUi = false;

  /// The camera frame's capture clock: 'auto' (the Android camera's
  /// timestamp when its source is REALTIME and sane, else ARCore's), 'android'
  /// or 'arcore' (ArCamera.captureTime).
  String camClock = 'auto';

  /// Each window's anchor mode by window id (a window opened again comes
  /// back in its last mode).
  final Map<String, AnchorMode> anchorModes = {};

  File get file => File('${dir.path}/spatial.json');

  Map<String, Object> toJson() => {
        'arcore': arcore,
        // 'syncMode' since sync=warp became the default: every spatial.json
        // before it holds 'sync': 'frame', the old default, not a choice.
        'syncMode': warp ? 'warp' : (syncToFrame ? 'frame' : 'smooth'),
        'rollSign': rollSign,
        'focus': autoFocus ? 'auto' : 'fixed',
        'aspect': aspect,
        'maxWidth': maxWidth,
        'cpuWidth': cpuWidth,
        'output': outputFit ? 'fit' : 'texture',
        'rebaseM': rebaseM,
        'swapAsync': swapAsync,
        'blendMs': blendMs,
        'poseLogS': poseLogS,
        'places': places,
        'stableFrames': stableFrames,
        'maxStepCm': maxStepCm,
        'reanchorCm': reanchorCm,
        'reanchorDeg': reanchorDeg,
        'zupt': zupt,
        'leashM': leashM,
        'holdReturn': holdReturn,
        'stillAcc': stillAcc,
        'moveAcc': moveAcc,
        'stillGyro': stillGyro,
        'hint': hint,
        'smallCpu': smallCpu,
        'passthroughMode': passthroughSaved,
        'ncPredictMs': ncPredictMs,
        'ncFlipCam': ncFlipCam,
        'ncFlipUi': ncFlipUi,
        'camClock': camClock,
        'anchorModes': {for (final e in anchorModes.entries) e.key: e.value.name},
      };

  void apply(Map<String, dynamic> j) {
    final mode = j['syncMode'] ?? (j['sync'] == 'smooth' ? 'smooth' : null);
    if (mode != null) set('sync', '$mode', notify: false);
    for (final k in ['arcore', 'rollSign', 'focus', 'aspect', 'maxWidth', 'cpuWidth', 'output', 'rebaseM', 'swapAsync', 'blendMs', 'poseLogS', 'places', 'stableFrames', 'maxStepCm', 'reanchorCm', 'reanchorDeg', 'zupt', 'leashM', 'holdReturn', 'stillAcc', 'moveAcc', 'stillGyro', 'hint', 'smallCpu', 'ncPredictMs', 'ncFlipCam', 'ncFlipUi', 'camClock']) {
      final v = j[k];
      if (v != null) set(k, '$v', notify: false);
    }
    // The compositor's choice: `passthroughMode` since it became the default;
    // an older file's `passthrough` counts only when it says 'native'.
    final pm = j['passthroughMode'] ?? (j['passthrough'] == 'native' ? 'native' : null);
    if (pm != null) set('passthrough', '$pm', notify: false);
    final m = j['anchorModes'];
    if (m is Map) {
      for (final e in m.entries) {
        final mode = AnchorMode.parse('${e.value}');
        if (mode != null) anchorModes['${e.key}'] = mode;
      }
    }
  }

  Future<void> load() async {
    try {
      if (await file.exists()) apply(jsonDecode(await file.readAsString()) as Map<String, dynamic>);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> save() async {
    try {
      await dir.create(recursive: true);
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(toJson()));
    } catch (_) {}
  }

  static bool _on(String v) => v == 'on' || v == 'true' || v == '1' || v == 'yes';

  /// One setting from text (adb). Returns false when the key or value is not
  /// understood.
  bool set(String key, String value, {bool notify = true}) {
    final v = value.trim().toLowerCase();
    switch (key) {
      case 'arcore':
        arcore = _on(v);
      case 'sync':
        if (v != 'frame' && v != 'smooth' && v != 'warp') return false;
        warp = v == 'warp';
        syncToFrame = v == 'frame';
      case 'rollSign':
        final x = double.tryParse(v);
        if (x == null || x == 0) return false;
        rollSign = x < 0 ? -1 : 1;
      case 'focus':
        if (v != 'auto' && v != 'fixed') return false;
        autoFocus = v == 'auto';
      case 'aspect':
        if (v != 'auto' && v != '4:3' && v != '16:9') return false;
        aspect = v;
      case 'maxWidth':
        final x = int.tryParse(v);
        if (x == null || x < 320) return false;
        maxWidth = x;
      case 'cpuWidth':
        final x = int.tryParse(v);
        if (x == null || x < 160) return false;
        cpuWidth = x;
      case 'rebaseM':
        final x = double.tryParse(v);
        if (x == null || x < 0) return false;
        rebaseM = x;
      case 'output':
        if (v != 'fit' && v != 'texture') return false;
        outputFit = v == 'fit';
      case 'swapAsync':
        swapAsync = _on(v);
      case 'blendMs':
        final x = int.tryParse(v);
        if (x == null || x < 0) return false;
        blendMs = x;
      case 'poseLogS':
        final x = double.tryParse(v);
        if (x == null || x < 0) return false;
        poseLogS = x;
      case 'places':
        places = _on(v);
      case 'stableFrames':
        final x = int.tryParse(v);
        if (x == null || x < 1) return false;
        stableFrames = x;
      case 'maxStepCm':
        final x = double.tryParse(v);
        if (x == null || x < 0) return false;
        maxStepCm = x;
      case 'reanchorCm':
        final x = double.tryParse(v);
        if (x == null || x < 0) return false;
        reanchorCm = x;
      case 'reanchorDeg':
        final x = double.tryParse(v);
        if (x == null || x < 0) return false;
        reanchorDeg = x;
      case 'zupt':
        zupt = _on(v);
      case 'leashM':
        final x = double.tryParse(v);
        if (x == null || x < 0) return false;
        leashM = x;
      case 'holdReturn':
        holdReturn = _on(v);
      case 'stillAcc' || 'moveAcc' || 'stillGyro':
        final x = double.tryParse(v);
        if (x == null || x <= 0) return false;
        if (key == 'stillAcc') stillAcc = x;
        if (key == 'moveAcc') moveAcc = x;
        if (key == 'stillGyro') stillGyro = x;
      case 'hint':
        hint = _on(v);
      case 'smallCpu':
        smallCpu = _on(v);
      case 'passthrough':
        if (v != 'flutter' && v != 'native') return false;
        passthrough = v;
        passthroughSaved = v;
      case 'ncPredictMs':
        final x = double.tryParse(v);
        if (x == null || x < 0 || x > 60) return false;
        ncPredictMs = x;
      case 'ncFlipCam':
        ncFlipCam = _on(v);
      case 'ncFlipUi':
        ncFlipUi = _on(v);
      case 'camClock':
        if (v != 'auto' && v != 'android' && v != 'arcore') return false;
        camClock = v;
      default:
        return false;
    }
    if (notify) notifyListeners();
    return true;
  }

  @override
  String toString() =>
      'arcore ${arcore ? 'on' : 'off'}, sync ${warp ? 'warp' : (syncToFrame ? 'frame' : 'smooth')}, roll sign ${rollSign.toInt()}, focus ${autoFocus ? 'auto' : 'fixed'}, '
      'aspect $aspect, max width $maxWidth, cpu width $cpuWidth, output ${outputFit ? 'fit' : 'texture'}, ${anchorModes.length} window modes';
}
