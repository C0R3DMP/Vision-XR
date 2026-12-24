import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Shell settings, stored as settings.json in the app's external files dir.
class ShellSettings extends ChangeNotifier {
  ShellSettings(this.dir);

  final Directory dir;
  Future<void> _saveTail = Future<void>.value();

  /// How far behind the sensors the camera image is shown. Windows are
  /// placed with the head pose of that long ago so they move with the room.
  int cameraLatencyMs = 80;

  /// The landmark skeleton over the hands: a debug view, off by default
  /// (it was on by default before 2026-11-18 and showed in the headset and
  /// in every recording). Only a choice saved under [_skeletonKey] counts.
  /// Never drawn while a recording runs (the eyes' layer is the video's).
  bool showHandSkeleton = false;
  static const String _skeletonKey = 'handSkeleton2026_11_18';

  /// The debug HUD (left edge, under the top bar): off, or the short form
  /// (rates, latency, log, heat), or [hudFull] for every line.
  bool showHud = true;
  bool hudFull = false;
  bool shizukuEnabled = false;
  bool stereo = true;

  /// The visible background, independent of the camera used for tracking.
  static const environmentModes = ['camera', 'home', 'beach'];
  static const environmentLabels = {
    'camera': 'Passthrough',
    'home': 'Home',
    'beach': 'Beach',
  };

  String _environmentMode = 'home';
  String get environmentMode => _environmentMode;
  bool get cameraVisible => environmentMode == 'camera';

  static String normalizeEnvironmentMode(Object? value, {String fallback = 'camera'}) =>
      value is String && environmentModes.contains(value) ? value : fallback;

  Future<void> selectEnvironment(String mode) async {
    if (!environmentModes.contains(mode) || mode == _environmentMode) return;
    _environmentMode = mode;
    // Switch the live compositor immediately, rather than waiting on disk.
    changed();
    await save();
  }

  /// Horizontal field of view of the passthrough camera, degrees. Sets the
  /// scale at which the room is drawn and so the scale of everything placed
  /// in it.
  double cameraHfovDeg = 75;

  /// Replace [cameraHfovDeg] with the field of view the camera reports for
  /// its lens (CameraModule's intrinsics) when they arrive. Off when the
  /// settings file pins a value.
  bool cameraHfovFromDevice = true;

  /// Draws the passthrough enlarged to fill the eye instead of at its true
  /// angular size with black borders.
  bool fillPassthrough = true;
  String keyboardLanguage = 'en';

  /// System windows drawn once into an image for both eyes (WindowSnapshot);
  /// Settings > Developer. A settings.json from before this key reads as on.
  bool snapshotWindows = true;

  /// Tells the listeners a value changed without writing the file.
  void changed() => notifyListeners();

  File get file => File('${dir.path}/settings.json');

  Future<void> load() async {
    try {
      if (await file.exists()) {
        final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        cameraLatencyMs = j['cameraLatencyMs'] as int? ?? cameraLatencyMs;
        showHandSkeleton = j[_skeletonKey] as bool? ?? showHandSkeleton;
        showHud = j['showHud'] as bool? ?? showHud;
        hudFull = j['hudFull'] as bool? ?? hudFull;
        shizukuEnabled = j['shizukuEnabled'] as bool? ?? shizukuEnabled;
        stereo = j['stereo'] as bool? ?? stereo;
        _environmentMode = normalizeEnvironmentMode(j['environmentMode'], fallback: 'home');
        cameraHfovDeg = (j['cameraHfovDeg'] as num?)?.toDouble() ?? cameraHfovDeg;
        cameraHfovFromDevice = j['cameraHfovFromDevice'] as bool? ?? cameraHfovFromDevice;
        fillPassthrough = j['fillPassthrough'] as bool? ?? fillPassthrough;
        keyboardLanguage = j['keyboardLanguage'] as String? ?? keyboardLanguage;
        snapshotWindows = j['snapshotWindows'] as bool? ?? snapshotWindows;
      }
    } catch (_) {}
    notifyListeners();
  }

  /// Writes the complete temporary snapshot before publication.
  @protected
  Future<void> writeTemporarySettings(File temporary, String data) async {
    await temporary.writeAsString(data, flush: true);
  }

  Future<void> save() async {
    final j = {
      'cameraLatencyMs': cameraLatencyMs,
      _skeletonKey: showHandSkeleton,
      'showHud': showHud,
      'hudFull': hudFull,
      'shizukuEnabled': shizukuEnabled,
      'stereo': stereo,
      'environmentMode': environmentMode,
      'cameraHfovDeg': cameraHfovDeg,
      'cameraHfovFromDevice': cameraHfovFromDevice,
      'fillPassthrough': fillPassthrough,
      'keyboardLanguage': keyboardLanguage,
      'snapshotWindows': snapshotWindows,
    };
    final data = const JsonEncoder.withIndent('  ').convert(j);
    // Every save captures its invocation snapshot, and commits in that order.
    final saved = _saveTail.then((_) async {
      await dir.create(recursive: true);
      // A unique temporary directory within the destination directory
      // ensures the file is on the same filesystem for atomic replacement.
      final staging = await dir.createTemp('.settings-');
      try {
        final temporary = File('${staging.path}/settings.json');
        await writeTemporarySettings(temporary, data);
        await temporary.rename(file.path);
      } finally {
        try {
          await staging.delete(recursive: true);
        } catch (_) {
          // Cleanup failure does not turn a committed save into a failure.
        }
      }
      notifyListeners();
    });
    // A failed save still fails for its caller, but never poisons the queue.
    _saveTail = saved.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    await saved;
  }
}
