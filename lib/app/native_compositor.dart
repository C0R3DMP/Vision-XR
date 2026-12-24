import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../core/geometry_strip.dart';
import '../core/settings.dart';
import '../core/viewport_calibration.dart';
import '../shell/scene.dart';
import 'perf_sweep.dart' show PerfOverrides;
import 'tagged_natural.dart';

/// The Dart side of the native passthrough compositor: turns it on and off,
/// hands it each eye's geometry, and reads its figures for Settings >
/// Developer (in memory only).
///
/// On (`spatial:set passthrough=native`), the shell lays itself out twice
/// the screen's height: the top row each eye's world layer (no camera, no
/// lens pass), the bottom row each eye's head-locked layer, and a pose
/// strip ([PoseStrip]) the compositor reads to know which head rotation a
/// frame was drawn with.
class NativeCompositorClient extends ChangeNotifier {
  NativeCompositorClient({MethodChannel? channel, this.markerFile}) : _ch = channel ?? const MethodChannel('orion/compositor') {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'autoOff') {
        final why = (call.arguments as Map?)?['reason']?.toString() ?? 'unknown';
        _onAutoOff(why);
      } else if (call.method == 'legacyViewportPresented') {
        final body = call.arguments;
        final value = body is Map ? body['epoch'] : null;
        final retired = value is String ? int.tryParse(value) : null;
        if (retired != null && retired > 0 && active) {
          lastProjectionReceipt = null;
          onLegacyViewport?.call(retired);
        }
      } else if (call.method == 'taggedNaturalPresented') {
        final receipt = TaggedNaturalWire.receipt(call.arguments);
        if (receipt != null && active && nativeCamera && !_leaving && !debugCameraOn) {
          onTaggedNaturalReceipt?.call(receipt);
        }
      } else if (call.method == 'projectionPresented') {
        final stamp = ViewportCalibration.decodeStamp(call.arguments);
        final before = lastProjectionReceipt;
        if (stamp != null && active && nativeCamera && !_leaving && (before == null ||
              stamp.epoch > before.epoch ||
              (stamp.epoch == before.epoch && stamp.revision >= before.revision &&
                stamp.timestampNs > before.timestampNs))) {
          lastProjectionReceipt = stamp;
          onLiveProjection?.call(stamp);
        }
      }
      return null;
    });
  }

  final MethodChannel _ch;
  CameraStamp? lastProjectionReceipt;
  void Function(CameraStamp)? onLiveProjection;
  void Function(int)? onLegacyViewport;
  VoidCallback? onProjectionLost;
  void Function(TaggedReceipt)? onTaggedNaturalReceipt;

  /// A file that counts native starts not yet seen running; three in a row
  /// (a crash at start each time) and native mode is not tried again until
  /// it is asked for anew.
  final File? markerFile;

  /// The compositor runs and the shell must draw the native layout.
  bool active = false;

  /// The compositor draws the camera (ARCore runs); else Flutter draws it in
  /// the world layer.
  bool nativeCamera = false;

  /// Why it is off (or 'on').
  String reason = 'off';

  /// The screen's logical size when it went on: the shell uses the native
  /// layout only once Flutter's own size is twice this height.
  Size? screen;

  /// The pose strip's frame counter.
  int seq = 0;

  Map<String, dynamic> stats = const {};

  /// Bumped when it turns itself off and when it is asked for again: the
  /// shell's sync key includes it, so a retry after an automatic return
  /// reaches [sync] even when nothing else changed (found on the emulator:
  /// `spatial:set passthrough=native` after a forced failure did nothing).
  int epoch = 0;
  bool _busy = false;
  bool _leaving = false;
  Future<void> Function()? _queuedSync;
  String _sentSig = '';
  bool _blocked = false;

  /// The shell's call every frame: what is wanted and the geometry.
  Future<void> sync({
    required bool want,
    required SceneGeometry scene,
    required Size screenLogical,
    required double dpr,
    required bool arcore,
    required double rollSign,
    required double camLatencyMs,
    required double predictMs,
    required bool flipCam,
    required bool flipUi,
    String environmentMode = 'camera',
    int requestedProjectionEpoch = 0,
    int retiringProjectionEpoch = 0,
  }) async {
    Future<void> operation() => _syncNow(
      want: want, scene: scene, screenLogical: screenLogical, dpr: dpr, arcore: arcore,
      rollSign: rollSign, camLatencyMs: camLatencyMs, predictMs: predictMs,
      flipCam: flipCam, flipUi: flipUi, environmentMode: environmentMode, requestedProjectionEpoch: requestedProjectionEpoch,
      retiringProjectionEpoch: retiringProjectionEpoch,
    );
    if (_busy) {
      // Timeout/cancel is not optional. Keep the newest complete geometry
      // packet and send it as soon as the previous Android call settles.
      _queuedSync = operation;
      return;
    }
    _busy = true;
    try {
      await operation();
      while (_queuedSync != null) {
        final next = _queuedSync!;
        _queuedSync = null;
        await next();
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _syncNow({
    required bool want,
    required SceneGeometry scene,
    required Size screenLogical,
    required double dpr,
    required bool arcore,
    required double rollSign,
    required double camLatencyMs,
    required double predictMs,
    required bool flipCam,
    required bool flipUi,
    String environmentMode = 'camera',
    int requestedProjectionEpoch = 0,
    int retiringProjectionEpoch = 0,
  }) async {
    final wantNow = want && scene.stereo && !_blocked;
    if (!wantNow) {
      if (active) await leave(want ? 'not stereo' : 'switched off');
      return;
    }
    final params = paramsFor(scene, dpr: dpr, nativeCamera: arcore, rollSign: rollSign, camLatencyMs: camLatencyMs, predictMs: predictMs, flipCam: flipCam, flipUi: flipUi, environmentMode: environmentMode, requestedProjectionEpoch: arcore ? requestedProjectionEpoch : 0, retiringProjectionEpoch: retiringProjectionEpoch);
    final sig = params.toString();
    try {
      if (!active) {
        if (await _tooManyStarts()) {
          _blocked = true;
          reason = 'not started: it stopped the app three times at start (spatial:set passthrough=native again to retry)';
          notifyListeners();
          return;
        }
        await _marker(add: true);
        final err = await _ch.invokeMethod<String>('enter', params);
        if (err != null) {
          reason = err;
          _blocked = true;
          await _marker(clear: true);
          notifyListeners();
          return;
        }
        active = true;
        nativeCamera = arcore;
        screen = screenLogical;
        reason = 'on';
        _sentSig = sig;
        // Seen running for 5 s: not a crash at start.
        Timer(const Duration(seconds: 5), () => unawaited(_marker(clear: true)));
        notifyListeners();
      } else if (sig != _sentSig) {
        _sentSig = sig;
        nativeCamera = arcore;
        await _ch.invokeMethod('update', params);
        notifyListeners();
      }
    } catch (e) {
      _blocked = true;
      await _settleLeave('error: $e', evenIfInactive: true);
    }
  }

  bool taggedNaturalReady(String signature) => active && nativeCamera &&
      !debugCameraOn && !_leaving && !_busy && _queuedSync == null &&
      signature.isNotEmpty && _sentSig == signature;

  Future<TaggedNaturalOwner?> taggedNaturalOwner(String signature) async {
    if (!taggedNaturalReady(signature)) return null;
    final lifetime = epoch;
    try {
      final raw = await _ch.invokeMethod<Object?>('taggedNaturalOwner');
      return lifetime == epoch && taggedNaturalReady(signature) ?
          TaggedNaturalWire.owner(raw) : null;
    } catch (_) { return null; }
  }

  Future<bool> prepareTaggedNatural(String signature, TaggedPrepare request) async {
    if (!taggedNaturalReady(signature) || TaggedNaturalWire.request(TaggedNaturalWire.encode(request)) != request) return false;
    final lifetime = epoch;
    try {
      final raw = await _ch.invokeMethod<Object?>('prepareTaggedNatural',
          TaggedNaturalWire.encode(request));
      return lifetime == epoch && taggedNaturalReady(signature) &&
          TaggedNaturalWire.prepared(raw,request);
    } catch (_) { return false; }
  }

  /// The hand mask's tunables (HandTunables.ncOcclusionConfig), sent when
  /// they change and at every start.
  Map<String, Object>? _maskSent;
  int _maskEpoch = -1;
  Future<void> handMask(Map<String, Object> config) async {
    if (!active) return;
    if (_maskEpoch == epoch && _maskSent != null && mapEquals(_maskSent, config)) return;
    _maskSent = config;
    _maskEpoch = epoch;
    try {
      await _ch.invokeMethod('handMask', config);
    } catch (_) {}
  }

  /// The hands are drawn in front of the windows by the compositor (its mask
  /// program runs): the shell then leaves the pointer and the pinch ring to
  /// it, since they must be in front of the hands.
  bool get handsInFront => active && cameraNative && maskRunning;

  /// The compositor draws the camera: ARCore's, or the debug picture.
  bool get cameraNative => nativeCamera || debugCameraOn;

  /// `spatial:ncfakecam` is drawing a still picture as the camera.
  bool debugCameraOn = false;

  /// The compositor's own word on the mask: 'on', 'off', 'no camera',
  /// 'no shader' or 'failed: ...' (stats `hand_mask`). Only 'on' draws the
  /// pointer there; anything else leaves it to the shell.
  bool get maskRunning => stats['hand_mask'] == 'on';

  /// The pointer, the pinch rings and the hands' depth hints for the frame
  /// Flutter is drawing. Sent without waiting;
  /// an unchanged empty overlay is not sent again.
  bool _overlayEmpty = false;
  void overlay({required int poseUs, required List<double> cursors, required List<double> rings, required List<double> hints}) {
    if (!active) return;
    // The mask's state comes with the stats (the metrics row reads them each
    // second; without it, here).
    if (DateTime.now().millisecondsSinceEpoch - _statsAtMs > 1500) unawaited(readStats());
    final empty = cursors.every((v) => v == 0) && rings.isEmpty && hints.isEmpty;
    if (empty && _overlayEmpty) return;
    _overlayEmpty = empty;
    unawaited(_ch.invokeMethod('overlay', {
      'poseUs': poseUs,
      'cursors': Float64List.fromList(cursors),
      'rings': Float64List.fromList(rings),
      'hints': Float64List.fromList(hints),
    }).catchError((_) => null));
  }

  /// `hands:fake`: the synthetic hands (passthrough-normalised points) into
  /// the compositor's hand feed, as the hand model's would come.
  void fakeHands(List<List<Offset>> hands, int captureUs) {
    if (!active) return;
    unawaited(_ch.invokeMethod('fakeHands', {
      'captureNs': captureUs * 1000,
      'hands': [
        for (final h in hands) Float64List.fromList([for (final p in h) ...[p.dx, p.dy]]),
      ],
    }).catchError((_) => null));
  }

  /// `spatial:ncfakecam`: a still picture as the camera (the emulator).
  Future<String> debugCamera(String? path) async {
    try {
      final r = await _ch.invokeMethod<String>('debugCamera', {'path': path}) ?? 'no answer';
      debugCameraOn = path != null && r.startsWith('debug camera ') && !r.startsWith('debug camera off');
      notifyListeners();
      return r;
    } catch (e) {
      return 'debug camera failed: $e';
    }
  }

  /// Asked again (adb): a block from failures or start crashes is lifted.
  Future<void> retry() async {
    _blocked = false;
    epoch++;
    await _marker(clear: true);
    notifyListeners();
  }

  /// `spatial:ncfail <stall|strip|egl|throw>`: forces one failure so the
  /// automatic return to Flutter can be tested on a device.
  Future<void> debugFail(String kind) async {
    try {
      await _ch.invokeMethod('debugFail', {'kind': kind});
    } catch (_) {}
  }

  Future<void> leave(String why) => _settleLeave(why);

  Future<void> _settleLeave(String why, {bool evenIfInactive = false}) async {
    if (_leaving || (!active && !evenIfInactive)) return;
    _leaving = true;
    lastProjectionReceipt = null;
    try {
      // Android removes the native SurfaceView synchronously for this call.
      // Do not tell input that Flutter owns presentation before the reply.
      await _ch.invokeMethod('leave', {'reason': why});
      active = false;
      debugCameraOn = false;
      reason = why;
      onProjectionLost?.call();
      notifyListeners();
    } catch (e) {
      // Keep the already-cleared hand input blocked if presentation ownership
      // could not be confirmed. The user can still use ordinary touch/leave.
      reason = 'native leave not confirmed: $e';
      notifyListeners();
    } finally {
      _leaving = false;
    }
  }

  /// Turned itself off for a pause of Flutter's frames in the app's first
  /// minute (the start's heaviest work): tried once more by itself.
  int _autoRetries = 0;

  /// It turned itself off at least once this session (a recording's start looks at it).
  bool get wasAutoOff => _autoRetries > 0;

  void _onAutoOff(String why) {
    lastProjectionReceipt = null;
    active = false;
    onProjectionLost?.call();
    debugCameraOn = false;
    _blocked = true;
    epoch++;
    reason = why;
    // A pause of Flutter's frames (the start's heaviest work, a page
    // loading, a recording ending on a hot phone) is not a reason to stay
    // off for the session: tried again by itself, a few times.
    if (_autoRetries < 5 && why.contains('no Flutter frame')) {
      final wait = const [3, 6, 15, 30, 60][_autoRetries++];
      Timer(Duration(seconds: wait), () => unawaited(retry()));
    }
    notifyListeners();
  }

  int _statsAtMs = 0;
  Future<Map<String, dynamic>> readStats() async {
    _statsAtMs = DateTime.now().millisecondsSinceEpoch;
    try {
      final r = await _ch.invokeMethod<Map<Object?, Object?>>('stats');
      stats = r?.map((k, v) => MapEntry(k.toString(), v)) ?? const {};
    } catch (_) {}
    return stats;
  }

  /// The metrics row's fields (`nc_*`).
  Map<String, Object?> metrics() {
    final s = stats;
    return {
      'nc_state': active ? 'on' : (s['state'] ?? 'off'),
      if (!active) 'nc_reason': reason,
      if (active) ...{
        'nc_fps': s['fps'],
        'nc_miss': s['miss'],
        'nc_ui_fps': s['ui_fps'],
        'nc_cam_fps': s['cam_fps'],
        'nc_ms': s['ms'],
        'nc_ms90': s['ms90'],
        'nc_latch_ms': s['latch_ms'],
        'nc_read_ms': s['read_ms'],
        'nc_swap_ms': s['swap_ms'],
        'nc_ui_warp_ms': s['ui_warp_ms'],
        'nc_ui_warp_deg': s['ui_warp_deg'],
        'nc_cam_warp_ms': s['cam_warp_ms'],
        'nc_cam_warp_deg': s['cam_warp_deg'],
        'nc_mtp_ms': s['mtp_ms'],
        'nc_ui_waited': s['ui_waited'],
        'nc_cam_waited': s['cam_waited'],
        'nc_bad_strip': s['bad_strip'],
        'nc_clock_fallbacks': s['cam_clock_fallbacks'],
        'nc_prio': s['prio'],
        // The hands in front of the windows.
        'nc_hand_mask': s['hand_mask'],
        'nc_hand_n': s['hand_n'],
        'nc_hand_cov': s['hand_cov'],
        'nc_hand_conf': s['hand_conf'],
        'nc_hand_age_ms': s['hand_age_ms'],
        'nc_hand_lead_ms': s['hand_lead_ms'],
        'nc_hand_q': s['hand_q'],
        'nc_hand_mask_ms': s['hand_mask_ms'],
        'nc_gpu_ms': s['gpu_ms'],
        'nc_gpu_hands_ms': s['gpu_hands_ms'],
        // The mask pass: pixels shaded per second,
        // passes per second, its resolution divisor; the colour model's CPU
        // time per update.
        'nc_hand_mask_px': s['hand_mask_px'],
        'nc_hand_mask_hz': s['hand_mask_hz'],
        'nc_hand_mask_scale': s['hand_mask_scale'],
        'nc_colour_ms': s['colour_ms'],
        // The recording drawn here: the pass's CPU time on the compositor thread (and
        // its GPU time where the driver has timer queries), the frames it
        // drew this second, the rate it records at, frames left out because
        // the encoder was behind.
        if (s['rec'] == 'on') ...{
          'nc_rec_ms': s['rec_ms'],
          'nc_rec90_ms': s['rec90_ms'],
          'nc_rec_draw_ms': s['rec_draw_ms'],
          'nc_rec_swap_ms': s['rec_swap_ms'],
          'nc_rec_swap90_ms': s['rec_swap90_ms'],
          'nc_rec_gpu_ms': s['rec_gpu_ms'],
          'nc_rec_fps': s['rec_fps'],
          'nc_rec_target_fps': s['rec_target_fps'],
          'nc_rec_backlog_drops': s['rec_backlog_drops'],
          // The file's frames this second that were new pictures (the rest
          // repeat the one before for a slot the display skipped), slots
          // given up, display frames that waited for the encoder, and how
          // far the file was behind real time.
          'nc_rec_new_fps': s['rec_new_fps'],
          'nc_rec_repeats': s['rec_repeats'],
          'rec_left_out': s['rec_left_out'],
          'nc_rec_deferred': s['rec_deferred'],
          'nc_rec_lag_ms': s['rec_lag_ms'],
        },
      },
    };
  }

  /// Each eye's geometry for the compositor, logical px: the projection's
  /// axis and focal length, where the camera image goes, the lens pass.
  /// No strip under the two rows: this build has no screen recording.
  static bool recordStrip = false;

  static Map<String, Object?> paramsFor(
    SceneGeometry scene, {
    required double dpr,
    required bool nativeCamera,
    required double rollSign,
    required double camLatencyMs,
    double predictMs = 0,
    bool flipCam = false,
    bool flipUi = false,
    String environmentMode = 'camera',
    int requestedProjectionEpoch = 0,
    int retiringProjectionEpoch = 0,
  }) {
    // The experimental geometry must not be presented until the native
    // renderer and input share the same accepted geometry generation.
    if (scene.cameraFrustum) {
      throw StateError('camera frustum presentation is not yet wired');
    }
    double r3(double v) => (v * 1000).round() / 1000;
    Map<String, Object?> eye(bool left) {
      final e = scene.eye(left);
      final cam = scene.legacyCameraRect(left);
      final warp = scene.warp(left);
      return {
        'axis': [r3(e.axis.dx), r3(e.axis.dy)],
        'focal': r3(scene.focalPx),
        'camRect': [r3(cam.left), r3(cam.top), r3(cam.width), r3(cam.height)],
        'lens': warp == null || !PerfOverrides.lensPass ? null : [for (final u in warp.uniforms(scene.eyeSize).sublist(2)) r3(u)],
      };
    }

    return {
      'eyeW': scene.eyeSize.width,
      'eyeH': scene.eyeSize.height,
      'dpr': dpr,
      'eyes': [eye(true), eye(false)],
      'rollSign': rollSign,
      'camLatencyMs': camLatencyMs,
      'predictMs': predictMs,
      'nativeCamera': nativeCamera,
      'environmentMode': ShellSettings.normalizeEnvironmentMode(environmentMode),
      if (nativeCamera && requestedProjectionEpoch > 0)
        'projectionEpoch': requestedProjectionEpoch.toString(),
      // Only the actual calibrated scene built after the native presentation
      // receipt may acknowledge the requested epoch. A mere offer cannot.
      if (nativeCamera && scene.stereo && requestedProjectionEpoch > 0 &&
          retiringProjectionEpoch == 0 &&
          scene.cameraCalibration?.epoch == requestedProjectionEpoch)
        'acceptedProjectionEpoch': requestedProjectionEpoch.toString(),
      if (nativeCamera && scene.stereo && requestedProjectionEpoch > 0 &&
          retiringProjectionEpoch == 0 &&
          scene.cameraCalibration?.epoch == requestedProjectionEpoch)
        'acceptedProjectionRevision': scene.cameraCalibration!.revision.toString(),
      if (retiringProjectionEpoch > 0)
        'retiringProjectionEpoch': retiringProjectionEpoch.toString(),
      'flipCam': flipCam,
      'flipUi': flipUi,
      // Flutter's surface gets the record HUD strip under its two rows.
      'recordStrip': recordStrip,
    };
  }

  Future<bool> _tooManyStarts() async {
    final f = markerFile;
    if (f == null) return false;
    try {
      if (!await f.exists()) return false;
      return (int.tryParse((await f.readAsString()).trim()) ?? 0) >= 3;
    } catch (_) {
      return false;
    }
  }

  Future<void> _marker({bool add = false, bool clear = false}) async {
    final f = markerFile;
    if (f == null) return;
    try {
      if (clear) {
        if (await f.exists()) await f.delete();
        return;
      }
      if (add) {
        final n = await f.exists() ? (int.tryParse((await f.readAsString()).trim()) ?? 0) : 0;
        await f.writeAsString('${n + 1}', flush: true);
      }
    } catch (_) {}
  }
}

/// The pose strip: four legacy cells (six for a tagged geometry) of 4 x 4 logical
/// px at the bottom left of the shell in the native layout, read back by the
/// compositor from every Flutter frame: a magic colour, the head rotation
/// sample's sensor time in microseconds (low 24 bits, next 24 bits) and a
/// frame number. Tagged geometry appends a 48-bit generation. The colours
/// are exact (opaque, no blending, no gradient).
class PoseStrip extends StatelessWidget {
  const PoseStrip({super.key, required this.sensorUs, required this.seq, this.geometryGeneration});

  final int sensorUs;
  final int seq;
  // Null until the EGL geometry handoff is integrated.
  final int? geometryGeneration;

  static const double cell = 4;
  static const int magic = GeometryStrip.magicV1;

  /// Top bit of the 24-bit frame sequence confirms that Flutter rendered no
  /// real-camera pixels. Native VR waits for a marked frame after switching
  /// modes, so it cannot composite a queued passthrough layer.
  static int frameSeq(int sequence, {required bool virtualEnvironment}) =>
      (sequence & 0x7fffff) | (virtualEnvironment ? 0x800000 : 0);

  /// The cell colours, as RGB.
  static List<int> codes(int sensorUs, int seq) => [magic, sensorUs & 0xFFFFFF, (sensorUs >> 24) & 0xFFFFFF, seq & 0xFFFFFF];

  /// The sensor time back from the cells (the compositor's decoding).
  static int? decode(List<int> rgb) => rgb.length < 3 || rgb[0] != magic ? null : (rgb[2] << 24) | rgb[1];

  @override
  Widget build(BuildContext context) {
    final generation = geometryGeneration;
    final rgb = generation == null
        ? codes(sensorUs, seq)
        : GeometryStrip.encodeV2(sensorUs, seq, generation);
    return IgnorePointer(
      child: SizedBox(width: cell * rgb.length, height: cell,
          child: CustomPaint(painter: _StripPainter(rgb))),
    );
  }
}

class _StripPainter extends CustomPainter {
  _StripPainter(this.codes);
  final List<int> codes;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < codes.length; i++) {
      canvas.drawRect(Rect.fromLTWH(i * PoseStrip.cell, 0, PoseStrip.cell, PoseStrip.cell), Paint()..color = Color(0xFF000000 | codes[i])..isAntiAlias = false);
    }
  }

  @override
  bool shouldRepaint(covariant _StripPainter old) => !listEquals(old.codes, codes);
}
