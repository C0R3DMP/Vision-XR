import 'dart:async';

import 'package:flutter/services.dart';

import '../../app/tagged_natural.dart';

/// Thin wrappers over the Kotlin modules. Nothing above lib/core calls these.
class ShellChannel {
  static const _m = MethodChannel('orion/shell');
  static const _keys = EventChannel('orion/keys');

  static Future<String?> externalFilesDir() => _m.invokeMethod<String>('externalFilesDir');
  static Future<void> keepScreenOn(bool on) => _m.invokeMethod('keepScreenOn', {'on': on});

  /// Camera and microphone. True when the camera is granted.
  static Future<bool> requestPermissions() async => (await _m.invokeMethod<bool>('requestPermissions')) ?? false;

  /// Opens an https address in the phone's own browser (the setup screen's
  /// "Get a key" links). False when nothing could open it.
  static Future<bool> openUrl(String url) async {
    try {
      return (await _m.invokeMethod<bool>('openUrl', {'url': url})) ?? false;
    } catch (_) {
      return false;
    }
  }
  static Future<Map<String, dynamic>> displayInfo() async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('displayInfo');
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  /// Asks the display for the mode nearest [hz] at the current resolution
  /// (0 = the highest); returns the rate it picked.
  static Future<double> refreshRate(double hz, {bool virtualEnvironment = false}) async => ((await _m.invokeMethod<num>('refreshRate', {'hz': hz, 'virtualEnvironment': virtualEnvironment})) ?? 0).toDouble();

  /// Volume and media keys: {key, down, t}.
  static Stream<Map<String, dynamic>> keys() =>
      _keys.receiveBroadcastStream().map((e) => (e as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v)));
}

class CameraChannel {
  static const _m = MethodChannel('orion/camera');
  static const _status = EventChannel('orion/camera/status');

  /// {textureId, width, height, mode ('arcore' or 'camerax'), ...}. With
  /// [arcore] the module starts ARCore with config [config] (from
  /// [arConfigs]); if that fails it starts CameraX and says why in
  /// 'fallback'.
  static Future<Map<String, dynamic>> start({bool arcore = false, int config = 0, bool autoFocus = true, int outWidth = 0, bool swapAsync = true}) async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('start', {
      'arcore': arcore,
      'swapAsync': swapAsync,
      'config': config,
      'autoFocus': autoFocus,
      'outWidth': outWidth,
    });
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  /// Whether ARCore can run and its camera configs: {available, reason, configs}.
  static Future<Map<String, dynamic>> arConfigs() async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('arConfigs');
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  /// Every camera of the phone and the sets that can stream together.
  static Future<Map<String, dynamic>> cameras() async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('cameras');
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  /// How wide the passthrough is drawn in physical px (ARCore sizes its
  /// surface to it).
  static Future<void> outputWidth(int px) => _m.invokeMethod('outputWidth', {'px': px});

  /// The capture clock: auto, android or arcore (ArCamera.captureTime).
  static Future<void> camClock(String mode) => _m.invokeMethod('camClock', {'mode': mode});

  static Future<void> stop() => _m.invokeMethod('stop');
  static Future<Map<String, dynamic>> stats() async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('stats');
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  static Stream<Map<String, dynamic>> status() =>
      _status.receiveBroadcastStream().map((e) => (e as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v)));
}

/// ARCore's per-frame pose (ArCamera): {t, seq, tracking, failure, pose}.
class SpatialChannel {
  static const _e = EventChannel('orion/spatial');

  static Stream<Map<Object?, Object?>> frames() => _e.receiveBroadcastStream().map((e) => e as Map<Object?, Object?>);
}

class HeadChannel {
  static const _e = EventChannel('orion/head');

  /// {m: rotation matrix 9 doubles, t: ns}.
  static Stream<Map<String, dynamic>> poses() =>
      _e.receiveBroadcastStream().map((e) => (e as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v)));
}

class HandsChannel {
  static const _e = EventChannel('orion/hands');
  static const _m = MethodChannel('orion/hands/control');
  static const _mask = EventChannel('orion/hands/mask');

  /// The hand segmentation for the occlusion: {rgba, w, h, l, t, r, b
  /// (the crop, normalised in the analysis image), captureNs, segMs}.
  static Stream<Map<String, dynamic>> masks() =>
      _mask.receiveBroadcastStream().map((e) => (e as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v)));

  /// The landmarker's delegate ('cpu' or 'gpu'), hands (1 or 2), frame cap
  /// (Hz, 0 = every camera frame), input size cap (px, 0 = as captured).
  /// A delegate, hand count or confidence change rebuilds the landmarker.
  /// [pad] and [padMode]: the close-hand padding;
  /// [minDetect], [minPresence], [minTracking]: MediaPipe's confidences.
  static Future<Map<String, dynamic>> configure({
    String? delegate,
    int? numHands,
    double? maxHz,
    int? inputMaxSide,
    bool? fastPrep,
    bool? padFit,
    bool? segment,
    double? segThreshold,
    double? pad,
    String? padMode,
    double? minDetect,
    double? minPresence,
    double? minTracking,
    String? model,
  }) async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('configure', {
      'model': ?model,
      'pad': ?pad,
      'padMode': ?padMode,
      'minDetect': ?minDetect,
      'minPresence': ?minPresence,
      'minTracking': ?minTracking,
      'segment': ?segment,
      'segThreshold': ?segThreshold,
      'delegate': ?delegate,
      'numHands': ?numHands,
      'maxHz': ?maxHz,
      'inputMaxSide': ?inputMaxSide,
      'fastPrep': ?fastPrep,
      'padFit': ?padFit,
    });
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  /// Rate, inference, frame age, preparation, dropped, throttled, stalls,
  /// errors, rebuilds and the running configuration.
  static Future<Map<String, dynamic>> stats() async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('stats');
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  /// {hands: [{landmarks: 63 doubles, hand}], t, width, height, rateHz, inferenceMs}.
  static Stream<Map<String, dynamic>> results() =>
      _e.receiveBroadcastStream().map((e) => (e as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v)));
}

typedef NativeSpatialDrainAck = ({
  int bridgeSession,
  int epoch,
  bool webDrained,
  bool externalDrained,
});

/// One control channel closes both native input participants atomically.
/// Tagged thaw/refresh requires the exact real native presentation receipt.
/// The full shell has no default tagged activation in this revision.
class NativeSpatialInputChannel {
  static const _m = MethodChannel('orion/spatial_input');

  static void onTaggedRetired(void Function(TaggedPrepare)? listener) {
    _m.setMethodCallHandler(listener == null ? null : (call) async {
      if (call.method == 'taggedNaturalRetired') {
        final args = call.arguments;
        final request = TaggedNaturalWire.request(args);
        if (request != null && args is Map && args['reason'] is String &&
            (args['reason'] as String).isNotEmpty) { listener(request); }
      }
      return null;
    });
  }

  static Future<TaggedThaw?> admitTagged(TaggedReceipt receipt,bool refresh) async {
    final raw = await _m.invokeMethod<Object?>(refresh ? 'refresh' : 'thaw',
        TaggedNaturalWire.proof(receipt));
    return TaggedNaturalWire.admitted(raw,receipt,refresh ? 'refreshed' : 'thawed');
  }

  static Future<bool> armTrial(int session) async {
    if (session <= 0) return false;
    final data = await _m.invokeMethod<Map<Object?, Object?>>('armTrial', {'bridgeSession':session});
    return data != null && data['bridgeSession'] is int &&
        data['bridgeSession'] == session && data['phase'] == 'trialArmed';
  }

  static Future<bool> endTrial(int session) async =>
      session > 0 && await _m.invokeMethod<bool>('endTrial', {'bridgeSession':session}) == true;

  static Future<int?> session() async {
    final data = await _m.invokeMethod<Map<Object?, Object?>>('session');
    final value = data?['bridgeSession'];
    return value is int && value > 0 ? value : null;
  }

  static Future<NativeSpatialDrainAck?> freeze(int session, int epoch) async {
    if (session <= 0 || epoch <= 0 || epoch > 0xFFFFFFFFFFFF) return null;
    final data = await _m.invokeMethod<Map<Object?, Object?>>('freeze', {
      'bridgeSession': session, 'epoch': epoch,
    });
    if (data == null || data['bridgeSession'] is! int || data['epoch'] is! int ||
        data['bridgeSession'] != session || data['epoch'] != epoch ||
        data['phase'] != 'drained' || data['webDrained'] != true ||
        data['externalDrained'] != true) {
      return null;
    }
    return (bridgeSession: session, epoch: epoch, webDrained: true, externalDrained: true);
  }
}

/// Immutable wire identity of an actual opened tagged spatial lease. Window
/// lifetime/contact identity is bound separately at the actual dispatch site.
final class SpatialWire {
  const SpatialWire({
    required this.bridgeSession, required this.epoch, required this.renderSession,
    required this.generation, required this.cameraEpoch, required this.cameraRevision,
    required this.mode,
  });
  final int bridgeSession, epoch, renderSession, generation, cameraEpoch, cameraRevision;
  final String mode;
  Map<String, Object> get envelope => {
    'bridgeSession': bridgeSession, 'epoch': epoch, 'renderSession': renderSession,
    'generation': generation, 'cameraEpoch': cameraEpoch, 'cameraRevision': cameraRevision,
    'mode': mode,
  };
  Map<String, Object> windowFields(int? lifetime, {int? contactId, bool raw = false}) {
    if (mode != 'natural' || bridgeSession <= 0 || epoch <= 0 ||
        renderSession <= 0 || generation <= 0 || cameraEpoch <= 0 || cameraRevision <= 0 ||
        lifetime == null || lifetime <= 0 || (raw && (contactId == null || contactId <= 0))) {
      throw ArgumentError('invalid tagged window identity');
    }
    return {'spatial': envelope, 'generation': lifetime, if (raw) 'contactId': contactId!};
  }
}

class WebChannel {
  static const _m = MethodChannel('orion/web');
  static const _e = EventChannel('orion/web/events');

  static Future<int> create(String id, {required int width, required int height, required int dpi, String? url}) async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('create', {'id': id, 'width': width, 'height': height, 'dpi': dpi, 'url': url});
    return (r!['textureId'] as num).toInt();
  }

  static Future<void> destroy(String id) => _m.invokeMethod('destroy', {'id': id});
  static Future<void> navigate(String id, String url) => _m.invokeMethod('navigate', {'id': id, 'url': url});
  static Future<bool> back(String id) async => (await _m.invokeMethod<bool>('back', {'id': id})) ?? false;
  static Future<void> reload(String id) => _m.invokeMethod('reload', {'id': id});
  static Future<void> touch(String id, String action, double x, double y,
      {SpatialWire? spatial, int? generation, int? contactId}) =>
      _m.invokeMethod('touch', {'id': id, 'action': action, 'x': x, 'y': y,
        if (spatial != null) ...spatial.windowFields(generation,contactId: contactId,raw: true)});
  /// A real wheel event, not a series of synthesized finger swipes.
  static Future<bool> mouseWheel(String id, int generation, double x, double y,
      double dx, double dy, {SpatialWire? spatial}) async =>
      (await _m.invokeMethod<bool>('mouseWheel', {'id': id, 'generation': generation,
        'x': x, 'y': y, 'dx': dx, 'dy': dy,
        if (spatial != null) ...spatial.windowFields(generation)})) ?? false;
  static Future<void> tap(String id, double x, double y,
      {int holdMs = 60, SpatialWire? spatial, int? generation}) =>
      _m.invokeMethod('tap', {'id': id, 'x': x, 'y': y, 'holdMs': holdMs,
        if (spatial != null) ...spatial.windowFields(generation)});
  static Future<void> swipe(String id, double x1, double y1, double x2, double y2,
      {int ms = 300, SpatialWire? spatial, int? generation}) =>
      _m.invokeMethod('swipe', {'id': id, 'x1': x1, 'y1': y1, 'x2': x2, 'y2': y2, 'ms': ms,
        if (spatial != null) ...spatial.windowFields(generation)});
  static Future<String?> type(String id, String text, {SpatialWire? spatial, int? generation}) =>
      _m.invokeMethod<String>('type', {'id': id, 'text': text, if (spatial != null) ...spatial.windowFields(generation)});
  static Future<String?> key(String id, String key, {SpatialWire? spatial, int? generation}) =>
      _m.invokeMethod<String>('key', {'id': id, 'key': key, if (spatial != null) ...spatial.windowFields(generation)});
  static Future<String?> eval(String id, String js) => _m.invokeMethod<String>('eval', {'id': id, 'js': js});
  static Future<Uint8List?> screenshot(String id, {int maxSide = 1024, bool png = false}) =>
      _m.invokeMethod<Uint8List>('screenshot', {'id': id, 'maxSide': maxSide, 'png': png});
  static Future<Map<String, dynamic>> info(String id) async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('info', {'id': id});
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  /// {id, event: started|finished|progress|title|error|focus|blur, ...}.
  static Stream<Map<String, dynamic>> events() =>
      _e.receiveBroadcastStream().map((e) => (e as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v)));
}

class ShizukuChannel {
  static const _m = MethodChannel('orion/shizuku');

  /// {installed, running, granted, bound}.
  static Future<Map<String, dynamic>> status() async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('status');
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  static Future<bool> requestPermission() async => (await _m.invokeMethod<bool>('requestPermission')) ?? false;
  static Future<bool> bind() async => (await _m.invokeMethod<bool>('bind')) ?? false;
  static Future<String?> exec(String command) => _m.invokeMethod<String>('exec', {'command': command});

  /// {textureId, displayId, launch}.
  static Future<Map<String, dynamic>> createWindow(String id, {required String package, required int width, required int height, int dpi = 320}) async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('createWindow', {'id': id, 'package': package, 'width': width, 'height': height, 'dpi': dpi});
    return r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
  }

  static Future<void> destroyWindow(String id) => _m.invokeMethod('destroyWindow', {'id': id});
  static Future<String?> input(String id, Map<String, Object?> args) => _m.invokeMethod<String>('input', {'id': id, ...args});
}

class PerfChannel {
  static const _m = MethodChannel('orion/perf');

  /// Frame work durations in ns, oldest first: the UI thread's builds and
  /// the raster thread's rasters.
  static Future<void> report({required List<int> ui, required List<int> raster}) =>
      _m.invokeMethod<void>('report', {'ui': ui, 'raster': raster});

  static Future<Map<String, dynamic>> enable(bool on) async =>
      ((await _m.invokeMethod<Map<Object?, Object?>>('enable', {'on': on})) ?? {}).map((k, v) => MapEntry(k.toString(), v));

  static Future<Map<String, dynamic>> sustained(bool on) async =>
      ((await _m.invokeMethod<Map<Object?, Object?>>('sustained', {'on': on})) ?? {}).map((k, v) => MapEntry(k.toString(), v));

  static Future<Map<String, dynamic>> stats() async =>
      ((await _m.invokeMethod<Map<Object?, Object?>>('stats')) ?? {}).map((k, v) => MapEntry(k.toString(), v));
}

/// The phone's heat for the performance governor (SystemStats.kt): the
/// thermal status and headroom, sampled on a Kotlin background thread; this
/// call returns the last sample. Nothing is stored or sent.
class SystemChannel {
  static const _m = MethodChannel('orion/system');

  static Future<Map<String, dynamic>> stats() async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('stats');
    return {for (final e in (r ?? const {}).entries) e.key.toString(): e.value};
  }
}
