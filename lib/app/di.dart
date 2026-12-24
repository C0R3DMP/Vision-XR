import 'dart:async';
import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import '../core/apps.dart';
import '../core/camera_geometry.dart';
import '../core/hand_geometry.dart';
import '../core/geometry_transaction.dart';
import '../core/spatial_input_fence.dart';
import '../core/hand_tracker.dart';
import '../core/hand_replay.dart';
import '../core/viewport_calibration.dart' show ViewportCalibration, CameraStamp;
import '../core/live_viewport_admission.dart';
import '../core/hand_tunables.dart';
import '../core/head_tracker.dart';
import '../core/input.dart';
import '../core/platform/channels.dart';
import '../core/settings.dart';
import '../core/places.dart';
import '../core/spatial.dart' show AnchorMode, ArFrame, DriftLeash, Motion, RigidFrame, worldFrameOf;
import '../core/spatial_settings.dart';
import '../core/viewer.dart';
import '../core/viewer_settings.dart';
import '../core/window_manager.dart';
import '../shell/app_specs.dart';
import '../shell/hand_grid_panel.dart';
import '../shell/hand_mask.dart';
import '../shell/interaction.dart';
import '../shell/lens_eye.dart';
import '../shell/mouse_input.dart';
import '../shell/notes_panel.dart';
import '../shell/pointer_synth.dart';
import '../shell/presentation.dart';
import '../shell/comfort.dart';
import '../shell/render_quality.dart';
import '../shell/scene.dart';
import '../shell/shell_windows.dart';
import '../windows/window_manager_impl.dart';
import 'fake_hands.dart';
import 'hand_models.dart';
import 'perf_governor.dart';
import 'native_compositor.dart';
import 'tagged_natural.dart';
import 'perf_sweep.dart';

/// Everything the shell runs on, created once at start.
class OrionRuntime {
  OrionRuntime._();

  static Future<OrionRuntime> create() async {
    final r = OrionRuntime._();
    await r._init();
    return r;
  }

  final InputHub hub = InputHub();
  final GeometryTransaction geometryTransaction = GeometryTransaction();
  GeometryTag? presentedInputSceneTag;
  late final SpatialInputFence spatialInputFence = SpatialInputFence(
    transaction: geometryTransaction,
    nowNs: () {
      final us = HandClock.instance.nowNativeUs();
      return us == null ? null : us * 1000;
    },
    sceneTag: () => presentedInputSceneTag,
  );
  late final ShellSettings settings;

  /// The headset fit (viewer.json): the lens profile, the lens pass, the
  /// head-locked angular sizes.
  late final ViewerSettings viewer;

  /// Brightness, dark pages and legible text (lib/shell/comfort.dart).
  late final ComfortSettings comfort;

  /// ARCore and the passthrough switches, and the windows' anchor modes
  /// (spatial.json).
  late final SpatialSettings spatial;
  late final HeadTracker head;
  late final HandTracker hands;

  /// `hands:fake`: the synthetic hand for devices with no hand model.
  FakeHands? fakeHands;
  final HandTunables handTunables = HandTunables();
  late final PerfGovernor perf = PerfGovernor(
    handTunables,
    virtualEnvironment: () => !settings.cameraVisible,
    nativeStatsSource: () => compositor.readStats(),
  );

  /// The trained hand models' switches and figures.
  late final HandModelsBridge handModels = HandModelsBridge(handTunables);

  /// The hands' segmentation for the occlusion.
  final SegMaskSource handSeg = SegMaskSource();
  late final WindowManagerImpl windows;
  late final RegionRegistry registry;
  late final PointerSynth pointer;
  late final WindowInteraction interaction;
  Map<String, dynamic> display = {};
  ScreenGeometry screen = ScreenGeometry.s22Ultra;
  SpatialInputLease? _drainingLease;
  Future<bool>? _drainFuture;

  void _onSpatialInputFence() {
    if (!spatialInputFence.closed || _runtimeDisposed) return;
    final lease = spatialInputFence.lease;
    unawaited(drainFlutterSpatial(lease));
  }

  /// Await the complete Dart/local contact barrier before native prepare.
  /// WebView scheduled work and the external executor are separately fenced
  /// natively; this method never claims those acknowledgements.
  Future<bool> drainFlutterSpatial(SpatialInputLease lease) {
    if (_runtimeDisposed || !spatialInputFence.ownsClosed(lease)) {
      return Future<bool>.value(false);
    }
    final pending = _drainFuture;
    if (pending != null && identical(_drainingLease, lease)) return pending;
    // A superseded lease still owns its in-flight raw cancel. Serialize
    // the next drain behind it, rather than interpreting an empty map as ACK.
    final next = (pending ?? Future<bool>.value(false)).then(
      (_) => _performFlutterDrain(lease),
      onError: (Object _, StackTrace _) => _performFlutterDrain(lease),
    );
    _drainingLease = lease;
    _drainFuture = next;
    unawaited(next.then<void>((_) {
      if (identical(_drainFuture, next)) {
        _drainFuture = null;
        _drainingLease = null;
      }
    }, onError: (Object _, StackTrace _) {
      if (identical(_drainFuture, next)) {
        _drainFuture = null;
        _drainingLease = null;
      }
    }));
    return next;
  }

  Future<bool> _performFlutterDrain(SpatialInputLease lease) async {
    await Future<void>.value();
    bool owns() => !_runtimeDisposed && spatialInputFence.ownsClosed(lease);
    if (!owns()) return false;
    try {
      fakeHands?.stop();
      hands.cancelLiveContacts();
      if (!owns() || !pointer.drainSpatial(lease)) return false;
      if (!await interaction.cancelActive() || !owns()) return false;
      if (!await windows.drainSpatial(lease) || !owns()) return false;
      if (!await OrionBinding.drainPhysicalPointers(lease) || !owns()) return false;
      return spatialInputFence.acknowledgeFlutterDrain(lease);
    } catch (_) {
      return false;
    }
  }

  int? _nativeBridgeSession;
  int? _trialBridge;
  bool _trialUsed = false;

  /// Explicit internal QA entry only. No persisted toggle, launch call,
  /// user-facing control or adb command activates this trial.
  Future<bool> beginTaggedNaturalTrialForTesting() async {
    if (_runtimeDisposed || _trialUsed || !taggedNatural.canBegin || !spatialInputFence.legacy) {
      return false;
    }
    _trialUsed = true;
    try {
      final bridge = await NativeSpatialInputChannel.session().timeout(const Duration(seconds:2));
      if (_runtimeDisposed || bridge == null || !taggedNatural.canBegin) return false;
      _trialBridge = bridge;
      _nativeBridgeSession = bridge;
      // A failed or timed-out ACK may still mean native armed; retire
      // that exact bridge and never retry on this Activity.
      if (!await NativeSpatialInputChannel.armTrial(bridge).timeout(const Duration(seconds:2)) ||
          _runtimeDisposed || !taggedNatural.canBegin) {
        _endTaggedNaturalTrial();
        return false;
      }
      final prepared = await taggedNatural.begin();
      if (!prepared) _endTaggedNaturalTrial();
      return prepared;
    } catch (_) {
      _endTaggedNaturalTrial();
      return false;
    }
  }

  void _endTaggedNaturalTrial() {
    final bridge = _trialBridge;
    if (bridge == null) return;
    _trialBridge = null;
    // Schedule platform work (an abort can occur within the shell build).
    scheduleMicrotask(() {
      unawaited(NativeSpatialInputChannel.endTrial(bridge)
          .then<void>((_) {}, onError:(Object _,StackTrace _) {}));
    });
  }
  // Deliberately dormant: the full app has no call to begin until native
  // proof-bound thaw/refresh and all presentation gates are implemented.
  late final TaggedNaturalCoordinator taggedNatural = TaggedNaturalCoordinator(
    transaction: geometryTransaction, fence: spatialInputFence,
    nowNs: () {
      final us = HandClock.instance.nowNativeUs();
      return us == null ? null : us*1000;
    },
    drainNative: drainNativeSpatial, bridgeSession: () => _nativeBridgeSession,
    ready: (snapshot) {
      final s = snapshot.scene;
      final active = _activeViewport;
      return !_runtimeDisposed && s is SceneGeometry && identical(s,sceneFor(s.eyeSize)) &&
          active != null && identical(s.cameraCalibration,active) && active.epoch == snapshot.cameraEpoch &&
          active.revision == snapshot.cameraRevision && settings.cameraVisible &&
          requestedViewportEpoch == active.epoch && retiringViewportEpoch == 0 &&
          compositor.taggedNaturalReady(snapshot.signature);
    },
    owner: compositor.taggedNaturalOwner, prepare: compositor.prepareTaggedNatural,
    admitNative: NativeSpatialInputChannel.admitTagged,
    onAbort: _endTaggedNaturalTrial,
    presentedScene: (tag) { presentedInputSceneTag = tag; },
  );


  /// Native close+drain is an explicit second barrier. The real tagged
  /// compositor preparation must wait for this result. No caller activates
  /// tagged geometry yet. If a raw local cancel was uncertain, only the
  /// exact native ACK can resolve that uncertainty.
  Future<bool> drainNativeSpatial(SpatialInputLease lease) async {
    bool owns() => !_runtimeDisposed && spatialInputFence.ownsClosed(lease);
    if (!owns()) return false;
    try {
      // Start local cancellation, but close native admission promptly; a
      // slow raw CANCEL must not delay closure of scheduled gestures.
      final local = drainFlutterSpatial(lease).timeout(const Duration(seconds: 3), onTimeout: () => false);
      final session = _nativeBridgeSession ?? await NativeSpatialInputChannel.session();
      if (session == null || !owns()) return false;
      _nativeBridgeSession = session;
      final ack = await NativeSpatialInputChannel.freeze(session, lease.epoch)
          .timeout(const Duration(seconds: 3), onTimeout: () => null);
      if (ack == null || !owns()) return false;
      await local;
      if (!owns()) return false;
      if (!windows.resolveNativeCancel(lease) || !interaction.resolveNativeCancel(lease)) {
        return false;
      }
      if (!spatialInputFence.hasFlutterDrain(lease) && !await drainFlutterSpatial(lease)) {
        return false;
      }
      return owns() && spatialInputFence.acknowledgeWebDrain(lease) &&
          spatialInputFence.acknowledgeExternalDrain(lease) && spatialInputFence.drained(lease);
    } catch (_) {
      return false;
    }
  }

  final ValueNotifier<int?> cameraTextureId = ValueNotifier(null);
  final ValueNotifier<int> viewportChanges = ValueNotifier(0);
  final LiveViewportAdmission _viewport = LiveViewportAdmission();
  Timer? _viewportWatchdog;
  Timer? _viewportRetireWatchdog;
  int retiringViewportEpoch = 0;
  StreamSubscription<Map<String, dynamic>>? _cameraStatus;
  // Flutter texture IDs are unique within this engine. Remember a bounded
  // set of early failures so a delayed start reply cannot resurrect one.
  final Map<int, String> _failedCameraTextures = {};
  bool _runtimeDisposed = false;
  Future<void> _cameraOperations = Future<void>.value();

  Future<void> _runCameraSerially(Future<void> Function() operation) {
    final result = _cameraOperations.then((_) async {
      if (!_runtimeDisposed) await operation();
    });
    _cameraOperations = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  bool get _viewportAllowed => settings.stereo && cameraMode == 'arcore' &&
      spatial.passthrough == 'native' && compositor.active &&
      compositor.nativeCamera && !compositor.debugCameraOn && PerfOverrides.passthrough;
  int get requestedViewportEpoch => _viewportAllowed ? _viewport.pendingEpoch : 0;
  ViewportCalibration? get _activeViewport => _viewportAllowed ? _viewport.active : null;

  void _cancelViewport() {
    taggedNatural.invalidate();
    _viewportWatchdog?.cancel();
    _viewportWatchdog = null;
    final previous = _viewport.pendingEpoch;
    if (_viewport.cancel()) {
      retiringViewportEpoch = previous;
      hands.resetViewportTracking();
      viewportChanges.value++;
      _viewportRetireWatchdog?.cancel();
      _viewportRetireWatchdog = Timer(const Duration(milliseconds: 1200), () {
        if (retiringViewportEpoch != previous) return;
        if (compositor.active) {
          unawaited(compositor.leave('calibrated viewport cancel timed out'));
        } else {
          _releaseLegacyAfterFlutterFrame();
        }
      });
      if (!compositor.active) _releaseLegacyAfterFlutterFrame();
    }
  }

  void _legacyViewportPresented(int epoch) {
    if (epoch == 0 || epoch != retiringViewportEpoch) return;
    _viewportRetireWatchdog?.cancel();
    _viewportRetireWatchdog = null;
    retiringViewportEpoch = 0;
    viewportChanges.value++;
  }

  void _releaseLegacyAfterFlutterFrame() {
    final expected = retiringViewportEpoch;
    if (expected == 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!compositor.active) _legacyViewportPresented(expected);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _viewportRendererLost() {
    _cancelViewport();
    _releaseLegacyAfterFlutterFrame();
  }

  void _viewportTimer() {
    _viewportWatchdog?.cancel();
    final now = HandClock.instance.nowNativeUs();
    if (now == null) {
      _cancelViewport();
      return;
    }
    final remainingUs = ((_viewport.deadlineNs - 1000 * now) / 1000).ceil();
    _viewportWatchdog = Timer(Duration(microseconds: remainingUs > 0 ? remainingUs : 0), _cancelViewport);
  }

  void _offerViewport(Map<String, dynamic> packet) {
    if (!_viewportAllowed || retiringViewportEpoch != 0) return;
    final proposal = ViewportCalibration.decode(packet);
    final captured = ViewportCalibration.decodeStamp(packet);
    final now = HandClock.instance.nowNativeUs();
    if (proposal == null || captured == null || now == null ||
        now * 1000 < captured.timestampNs || now * 1000 - captured.timestampNs > LiveViewportAdmission.liveNs ||
        !_viewport.offer(proposal, now * 1000)) {
      return;
    }
    hands.resetViewportTracking();
    viewportChanges.value++;
    _viewportTimer();
  }

  void _confirmViewport(CameraStamp receipt) {
    if (!_viewportAllowed) { _cancelViewport(); return; }
    final now = HandClock.instance.nowNativeUs();
    final before = _viewport.active;
    if (now == null || !_viewport.receive(receipt, now * 1000)) return;
    if (!identical(before, _viewport.active)) {
      hands.resetViewportTracking();
      viewportChanges.value++;
    }
    _viewportTimer();
  }

  HandFrame? _handInViewport(Map<String, dynamic> message) {
    if (retiringViewportEpoch != 0) return null;
    if (_viewport.requested == null) {
      // A native surface can submit its first offer before Flutter's enter
      // result and HandClock sync reach Dart. A later provenance-bearing
      // inference packet is a fresh offer from the same real source.
      final sourceLens = message['intrinsics'];
      final basis = sourceLens is Map ? sourceLens['viewportBasis'] : null;
      if (basis is Map) _offerViewport(Map<String, dynamic>.from(basis));
      if (_viewport.requested == null) return HandFrame.fromChannelInView(message);
    }
    if (!_viewportAllowed) { _cancelViewport(); return null; }
    final active = _activeViewport;
    if (active == null || !identical(_scene?.cameraCalibration, active)) return null;
    final legacy = message['intrinsics'];
    final basis = legacy is Map ? legacy['viewportBasis'] : null;
    final exact = ViewportCalibration.decodeStamp(basis);
    final now = HandClock.instance.nowNativeUs();
    if (exact == null || now == null || message['captureNs'] != exact.timestampNs ||
        (legacy as Map)['projectionInputEpoch'] != exact.epoch.toString() ||
        legacy['projectionInputRevision'] != exact.revision.toString()) {
      return null;
    }
    final geometry = HandInputGeometry.fromMap(message['input'] as Map<Object?, Object?>?);
    final image = CameraIntrinsics.fromMap((basis as Map)['imageK'] as Map<Object?, Object?>?);
    if (geometry == null || image == null || image.width <= 0 || image.height <= 0 ||
        ![image.fx, image.fy, image.cx, image.cy, image.width, image.height].every((x) => x.isFinite) ||
        !_viewport.permitsHand(exact, now * 1000)) {
      return null;
    }
    final target = active.imageK;
    final corrected = CameraIntrinsics(
      fx: target.fx, fy: target.fy, cx: target.cx, cy: target.cy,
      width: active.width.toDouble(), height: active.height.toDouble(), source: 'arcore-live-viewport',
    );
    return frameToView(HandFrame.fromChannel(message), geometry, image, corrected);
  }
  Size cameraSize = const Size(1280, 720);
  String? cameraError;
  bool permissionsGranted = false;
  StreamSubscription<Map<String, dynamic>>? _keys;

  /// Commands typed over adb for smoke tests (see MainActivity).
  final StreamController<String> debugCommand = StreamController.broadcast();
  SceneGeometry? _scene;

  /// The passthrough's late warp per drawn frame (the metrics row).
  final WarpStats warpStats = WarpStats();

  /// The native passthrough compositor: on
  /// unless spatial.json says `passthroughMode: flutter`.
  late final NativeCompositorClient compositor;

  /// The drift leash, checked twice a second.
  final DriftLeash leash = DriftLeash();
  Timer? _leashTimer;

  void _checkLeash() {
    final pose = hub.head.value;
    final list = <({String id, Object anchor, Vector3 centre})>[];
    for (final w in windows.windows) {
      if (w.anchorMode != AnchorMode.world) continue;
      final frame = worldFrameOf(w.anchorMode, w.anchor.frame, pose);
      list.add((id: w.id, anchor: w.anchor, centre: windowWorldPose(frame, w.anchor.yaw, w.anchor.pitch, w.anchor.distanceM).centre));
    }
    head.checkLeash(leash, list);
  }

  /// The hold's figures, for Settings > Developer.
  Map<String, Object?> zuptStats() {
    double r2(double v) => (v * 100).roundToDouble() / 100;
    final m = head.motionNow;
    return {
      'ar_still': m == Motion.unknown ? null : (m == Motion.still ? 1 : 0),
      'ar_motion': m.name,
      'ar_rej_cm_min': head.rejectedCmLastMinute.round(),
      'ar_offset_m': r2(head.offset.length),
      'ar_acc_rms': r2(head.motion.accRms),
      'ar_gyr_rms': r2(head.motion.gyroRms),
      'ar_path_m': r2(head.acceptedPathM),
      'ar_hold': spatial.zupt,
    };
  }

  /// Where each placed window is in the room (lib/core/places.dart). Kept in
  /// memory for this run only: nothing reads a stored room back yet, so
  /// nothing is written to the phone.
  late final PlaceStore places = PlaceStore(
    MemoryPlaceDb(),
    poseOf: (id) {
      final w = windows.byId(id);
      if (w == null) return null;
      final frame = worldFrameOf(w.anchorMode, w.anchor.frame, hub.head.value);
      final p = windowWorldPose(frame, w.anchor.yaw, w.anchor.pitch, w.anchor.distanceM);
      return (centre: p.centre, rotation: p.rotation, mode: w.anchorMode);
    },
  );

  /// The places and the drift leash follow the windows' events.
  void _startPlaces() {
    windows.events.listen((e) {
      if (!spatial.places) return;
      switch (e) {
        case WindowOpened():
          places.placed(e.id);
        case WindowMoved():
          places.moved(e.id);
        case WindowAnchorModeChanged():
          places.placed(e.id);
        case WindowClosed():
          places.closed(e.id);
        default:
      }
    });
    _leashTimer?.cancel();
    _leashTimer = Timer.periodic(const Duration(milliseconds: 500), (_) => _checkLeash());
  }

  SceneGeometry sceneFor(Size eyeSize) {
    final s = _scene;
    final lens = viewer.lensCorrection && LensEye.active;
    final calibration = _activeViewport;
    if (s != null &&
        s.eyeSize == eyeSize &&
        s.stereo == settings.stereo &&
        s.cameraHfovDeg == settings.cameraHfovDeg &&
        s.fillPassthrough == settings.fillPassthrough &&
        s.cameraAspect == cameraSize.aspectRatio &&
        identical(s.cameraCalibration, calibration) &&
        s.viewer == viewer.profile &&
        identical(s.screen, screen) &&
        s.lensCorrection == lens &&
        s.uiDegPerPt == ShellScale.uiOf(viewer) &&
        s.hudDegPerPt == ShellScale.hudOf(viewer)) {
      return s;
    }
    final built = _scene = SceneGeometry(
      eyeSize: eyeSize,
      viewer: viewer.profile,
      screen: screen,
      stereo: settings.stereo,
      cameraAspect: cameraSize.aspectRatio,
      cameraCalibration: calibration,
      cameraHfovDeg: settings.cameraHfovDeg,
      fillPassthrough: settings.fillPassthrough,
      lensCorrection: lens,
      uiDegPerPt: ShellScale.uiOf(viewer),
      hudDegPerPt: ShellScale.hudOf(viewer),
    );
    // A new size of the passthrough in the eye: ARCore's surface follows.
    scheduleMicrotask(_sendPassthroughWidth);
    return built;
  }

  SceneGeometry get scene => _scene ?? sceneFor(const Size(441, 411));

  Future<void> _init() async {
    final dirPath = await ShellChannel.externalFilesDir();
    settings = ShellSettings(Directory(dirPath ?? '/sdcard/Android/data/dev.orion.vision.os/files'));
    await settings.load();
    // The debug panel starts off: it is drawn every frame and is not for the
    // wearer (Settings > Developer turns it on for a run).
    settings.showHud = false;
    PerfOverrides.snapshotDefault = settings.snapshotWindows;
    PerfOverrides.snapshotWindows = settings.snapshotWindows;
    viewer = ViewerSettings(settings.dir);
    await viewer.load();
    compositor = NativeCompositorClient(markerFile: File('${settings.dir.path}/native_compositor_starts.txt'));
    comfort = ComfortSettings(settings.dir);
    await comfort.load();
    spatial = SpatialSettings(settings.dir);
    await spatial.load();
    await LensEye.load();
    try {
      display = await ShellChannel.displayInfo();
      final w = (display['widthPx'] as num).toDouble();
      final h = (display['heightPx'] as num).toDouble();
      final density = (display['density'] as num).toDouble();
      final xdpi = (display['xdpi'] as num).toDouble();
      final long = w > h ? w : h;
      final short = w > h ? h : w;
      // The whole panel (the app may not cover it all, e.g. beside a
      // cutout): the glass's centre relative to the surface's centre.
      var shift = 0.0;
      final panelW = (display['panelWidthPx'] as num?)?.toDouble();
      final panelH = (display['panelHeightPx'] as num?)?.toDouble();
      final winLeft = (display['windowLeftPx'] as num?)?.toDouble();
      final winTop = (display['windowTopPx'] as num?)?.toDouble();
      if (panelW != null && panelH != null && winLeft != null && winTop != null) {
        final panelLong = panelW > panelH ? panelW : panelH;
        final offset = w > h ? winLeft : winTop;
        shift = (panelLong / 2 - offset - long / 2) / density;
      }
      screen = ScreenGeometry(
        sizeLogical: Size(long / density, short / density),
        pixelRatio: density,
        xdpi: xdpi > 100 ? xdpi : 500,
        centreShiftLogical: shift.abs() < 200 ? shift : 0,
      );
    } catch (_) {
      // No display info: the S22 Ultra's geometry stays.
    }
    head = HeadTracker(hub, displayRotation: (display['rotation'] as num?)?.toInt() ?? 1);
    await handTunables.load(settings.dir);
    // And the lighter hand model (about half the graphics time a detection).
    handTunables.handsModel = 'lite';
    head.rollSign = handTunables.headRollSign;
    final mount = CameraMount.s22UltraInG10(displayRotation: (display['rotation'] as num?)?.toInt() ?? 1);
    head.aligner.mount = mount.offset;
    _applySpatial();
    spatial.addListener(_applySpatial);
    head.onStateChange = (from, to, why) {
      // The room frame of this ARCore session: the first time it tracks.
      if (to == SpatialState.tracking && places.room == null && spatial.places) {
        final align = head.aligner.alignment;
        unawaited(places.startRoom(align == null ? RigidFrame.identity : align.inverse(), openIds: [for (final w in windows.windows) w.id]));
      }
    };
    hands = HandTracker(
      hub,
      inputFence: spatialInputFence,
      tunables: handTunables,
      poseAtCapture: (tUs) => head.poseAt(tUs),
      fallbackPose: () => head.poseAgo(settings.cameraLatencyMs * 1000),
      // The pointer ray goes through the pinhole the passthrough is drawn
      // with, so it meets what the wearer sees behind the fingers.
      drawIntrinsics: (w, h) => CameraIntrinsics.fromHfov(settings.cameraHfovDeg, w, h),
      mount: mount,
      passthroughLatencyMs: () => settings.cameraLatencyMs,
    );
    registry = RegionRegistry();
    windows = WindowManagerImpl(input: hub, inputFence: spatialInputFence,
      currentGaze: () => (hub.head.value.yaw, hub.head.value.pitch),
      spatialWireFor: (lease) {
        final request = taggedNatural.openedRequestFor(lease);
        if (request == null) return null;
        final tag = request.tag;
        return SpatialWire(bridgeSession:request.bridgeSession,epoch:request.inputEpoch,
          renderSession:tag.session,generation:tag.generation,cameraEpoch:tag.cameraEpoch,
          cameraRevision:tag.cameraRevision,mode:tag.mode.name);
      });
    windows.rememberedModes.addAll(spatial.anchorModes);
    windows.onModesChanged = (modes) {
      spatial.anchorModes
        ..clear()
        ..addAll(modes);
      unawaited(spatial.save());
    };
    installWebQuality(windows, comfort, () => scene, () => screen.pixelRatio);
    windows.shellTypeHandler = ShellFieldRouter.type;
    windows.shellKeyHandler = ShellFieldRouter.key;
    interaction = WindowInteraction(windows: windows, hub: hub, scene: () => scene, registry: registry, inputFence: spatialInputFence);
    pointer = PointerSynth(
      hub: hub,
      windows: windows,
      registry: registry,
      scene: () => scene,
      interaction: interaction,
      inputFence: spatialInputFence,
      tunables: handTunables,
    );
    spatialInputFence.addListener(_onSpatialInputFence);
    hub.gazeHitResolver = () => windows.hitTest(scene.gazeCursor(true), registry);
    windows.registry = registry;
    windows.eyeSize = const Size(441, 411);
    windows.widgetTap = pointer.tapAt;
    windows.widgetDrag = pointer.dragFromTo;
    windows.widgetScreenshot = _widgetScreenshot;
    windows.start();
    _startPlaces();
    head.start();
    _keys = ShellChannel.keys().listen((e) {
      if (e['key'] == 'COMMAND') {
        final text = (e['text'] as String? ?? '').trim();
        if (text.startsWith('hands:')) {
          unawaited(handsCommand(text.substring(6).trim()));
          return;
        }
        if (text.startsWith('perf:')) {
          // perf:set k=v (the performance tunables), perf:probe, perf:stats.
          final c = text.substring(5).trim();
          unawaited(handsCommand(c == 'stats' ? 'perf' : c));
          return;
        }
        if (text.startsWith('viewer:')) {
          unawaited(viewerCommand(text.substring(7).trim()));
          return;
        }
        if (text.startsWith('spatial:')) {
          unawaited(spatialCommand(text.substring(8).trim()));
          return;
        }
        if (text.startsWith('window:')) {
          windowCommand(text.substring(7).trim());
          return;
        }
        debugCommand.add(text);
        return;
      }
    });

  }

  /// The Shizuku route (M3b): when the switch is on, asks Shizuku for the
  /// permission and binds the shell service; apps with a package then open
  /// natively. Returns the status map for the settings panel.
  int _shizukuRequest = 0;
  Future<Map<String, dynamic>> applyShizuku() async {
    final request = ++_shizukuRequest;
    bool current() => !_runtimeDisposed && request == _shizukuRequest;
    if (_runtimeDisposed) return shizukuStatus;
    if (!settings.shizukuEnabled) hub.nativeApps = false;
    var status = <String, dynamic>{};
    var bound = false;
    try {
      status = await ShizukuChannel.status();
      if (!current()) return shizukuStatus;
      if (settings.shizukuEnabled && status['running'] == true) {
        final granted = status['granted'] == true || await ShizukuChannel.requestPermission();
        if (!current()) return shizukuStatus;
        if (settings.shizukuEnabled && granted) {
          bound = status['bound'] == true || await ShizukuChannel.bind();
          if (!current()) return shizukuStatus;
          status = await ShizukuChannel.status();
        }
      }
    } catch (_) {
      bound = false;
    }
    if (!current()) return shizukuStatus;
    hub.nativeApps = settings.shizukuEnabled && bound;
    shizukuStatus = status;
    return status;
  }

  Map<String, dynamic> shizukuStatus = {};

  /// A widget window's pixels from the left eye's RepaintBoundary, as PNG.
  Future<Uint8List?> _widgetScreenshot(String id, int maxSide) async {
    final key = registry.boundaries[id];
    final boundary = key?.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;
    final size = boundary.size;
    if (size.isEmpty) return null;
    final ratio = (maxSide / size.longestSide).clamp(0.1, 3.0);
    final image = await boundary.toImage(pixelRatio: ratio);
    final data = await image.toByteData(format: ImageByteFormat.png);
    image.dispose();
    return data?.buffer.asUint8List();
  }

  void _publishCameraFailure(String reason, {bool retry = false}) {
    _cancelViewport();
    hands.cancelLiveContacts();
    cameraTextureId.value = null;
    cameraMode = 'camerax';
    cameraInfo = const {};
    cameraError = reason;
    head.setArRunning(false, why: reason);
    if (retry) _scheduleArRetry();
  }

  /// Start camera and hand tracking after requesting permissions.
  Future<void> startSensors() async {
    await _cameraStatus?.cancel();
    if (_runtimeDisposed) return;
    _cameraStatus = CameraChannel.status().listen((e) {
      if (_runtimeDisposed) return;
      if (e['event'] == 'cameraError') {
        final id = e['textureId'];
        if (id is int) {
          final reason = e['reason']?.toString() ?? 'Camera preview unavailable';
          _failedCameraTextures[id] = reason;
          while (_failedCameraTextures.length > 32) {
            _failedCameraTextures.remove(_failedCameraTextures.keys.first);
          }
          if (cameraMode == 'camerax' && cameraTextureId.value == id) {
            _publishCameraFailure(reason, retry: true);
          }
        }
        return;
      }
      if (e['event'] == 'cameraCalibration') _offerViewport(e);
      if (e['event'] == 'fallbackError') {
        final previousId = (e['previousTextureId'] as num?)?.toInt();
        if (cameraMode == 'arcore' && cameraTextureId.value == previousId) {
          _publishCameraFailure(e['reason']?.toString() ?? 'Camera fallback failed', retry: true);
        }
        return;
      }
      if (e['event'] == 'fallback') {
        final previousId = (e['previousTextureId'] as num?)?.toInt();
        if (cameraMode != 'arcore' || cameraTextureId.value != previousId) return;
        final id = (e['textureId'] as num?)?.toInt();
        final failure = id == null ? null : _failedCameraTextures[id];
        if (failure != null) {
          // This fallback matches the stopped AR texture but its new
          // CameraX texture already failed. Neither may remain published.
          _publishCameraFailure(failure, retry: true);
          return;
        }
        _cancelViewport();
        hands.cancelLiveContacts();
        // ARCore failed while running: CameraX took over (a new texture).
        cameraTextureId.value = id;
        cameraError = null;
        final w = (e['width'] as num?)?.toDouble() ?? 0;
        final h = (e['height'] as num?)?.toDouble() ?? 0;
        if (w > 0 && h > 0) cameraSize = Size(w, h);
        cameraMode = 'camerax';
        cameraInfo = e;
        head.setArRunning(false, why: 'fallback: ${e['reason']}');
        // The app survived ARCore's failure: not a crash loop.
        unawaited(_arStartMarker(clear: true));
        _scheduleArRetry();
      }
      if (e['event'] == 'intrinsics') {
        final k = CameraIntrinsics.fromMap(e);
        if (k != null) _applyLens(k);
      }
      if (e['event'] == 'preview') {
        final w = (e['width'] as num).toDouble();
        final h = (e['height'] as num).toDouble();
        if (w > 0 && h > 0) cameraSize = Size(w, h);
      }
    });
    await _runCameraSerially(_startCamera);
    if (_runtimeDisposed) return;
    if (spatial.camClock != 'auto') unawaited(CameraChannel.camClock(spatial.camClock).catchError((Object _) {}));
    hands.onLens = _applyLens;
    handModels.lastPressBy = () => hands.lastPinchBy;
    unawaited(handModels.apply());
    hands.decodeViewportFrame = _handInViewport;
    compositor.onTaggedNaturalReceipt = taggedNatural.receive;
    NativeSpatialInputChannel.onTaggedRetired(taggedNatural.retired);
    compositor.onLiveProjection = _confirmViewport;
    compositor.onProjectionLost = _viewportRendererLost;
    compositor.onLegacyViewport = _legacyViewportPresented;
    hands.start();
    handSeg.start(HandsChannel.masks());
    perf.start();
    pointer.start();
    if (settings.shizukuEnabled) unawaited(applyShizuku());
  }

  /// adb shell am broadcast -a dev.orion.vision.COMMAND --es text "hands:..."
  /// `set <name>=<value>`, `save` (writes hands_tunables.json), `fake ...`,
  /// `grid`, `sweep`, `probe`, `perf`.
  Future<String> handsCommand(String cmd) async {
    final space = cmd.indexOf(' ');
    final verb = space < 0 ? cmd : cmd.substring(0, space);
    final rest = space < 0 ? '' : cmd.substring(space + 1).trim();
    String out;
    switch (verb) {
      case 'fake':
        if (!spatialInputFence.legacy) {
          out = 'fake hands disabled for tagged input';
          break;
        }
        // A synthetic hand fed live into the tracker (lib/app/fake_hands.dart).
        fakeHands ??= FakeHands(tracker: hands, windows: windows, head: () => hub.head.value, toCompositor: compositor.fakeHands)
          ..annotate = handModels.annotate
          ..annotateWhen = (() => handTunables.pinchModel != 'rule');
        out = fakeHands!.command(rest.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList());
      case 'set' when rest.indexOf('=') > 0 && PerfOverrides.keys.contains(rest.substring(0, rest.indexOf('=')).trim()):
        // The frame's parts for measuring (PerfOverrides, not saved).
        final i = rest.indexOf('=');
        PerfOverrides.set(rest.substring(0, i).trim(), rest.substring(i + 1).trim());
        out = 'set $rest: ${PerfOverrides.toJson()}';
      case 'sweep':
        // Every part of the frame in turn, about 8 s each (PerfSweep).
        final rows = await PerfSweep(this).run();
        out = 'sweep ${rows.map((r) => '${r['step']}: ${r['fps']} fps raster ${r['r50']}/${r['r90']}').join('; ')}';
      case 'set':
        final i = rest.indexOf('=');
        final ok = i > 0 && handTunables.set(rest.substring(0, i).trim(), rest.substring(i + 1).trim());
        head.rollSign = handTunables.headRollSign;
        await perf.apply();
        await handModels.apply();
        out = ok ? 'set $rest' : 'unknown tunable: $rest';
      case 'grid':
        HandGridPanel.log.clear();
        await windows.open(
          WindowSpec(
            id: 'handgrid',
            title: 'Hand grid',
            kind: WindowKind.widget,
            texturePx: const Size(900, 700),
            widthM: 0.6,
            content: (_) => const HandGridPanel(),
          ),
        );
        out = 'grid open';
      case 'perf':
        await perf.tick();
        out = 'perf ${perf.summary()} thermal ${perf.thermal} headroom ${perf.headroom} frame ${perf.window.describe()} kotlin ${perf.handsStats}';
      case 'probe':
        // The frame times of each quality step, 5 s each (PerfGovernor.probe).
        final rows = await perf.probe();
        out = 'probe ${rows.map((r) => 'step ${r['step']}: raster ${r['r50']}/${r['r90']} build ${r['b50']}/${r['b90']}').join('; ')}';
      case 'save':
        await handTunables.save(settings.dir);
        out = 'saved hands_tunables.json';
      default:
        out = handsStats();
    }
    return out;
  }

  /// Settings > Developer: the native compositor on or off for this run
  /// only (not saved), the same path as `spatial:set passthrough=...`.
  Future<void> setPassthroughForRun(bool native) async {
    spatial.setSessionPassthrough(native ? 'native' : 'flutter');
    if (native) await compositor.retry();
    _applySpatial();
  }

  /// Settings > Developer's compositor switch: the choice is saved
  /// (spatial.json `passthroughMode`); a failing picture still turns it off
  /// for the run by itself.
  Future<void> setPassthroughSaved(bool native) async {
    spatial.set('passthrough', native ? 'native' : 'flutter');
    await spatial.save();
    if (native) await compositor.retry();
    _applySpatial();
  }

  void _applySpatial() {
    // Warp draws at the sensor's rate, so the frame sync is off with it.
    head.syncToFrame = spatial.syncToFrame && !spatial.warp;
    // The native compositor turns the world layer from the newest rotation
    // sample Flutter drew with: it needs the warp's draw pose.
    head.warpPassthrough = spatial.warp || spatial.passthrough == 'native';
    head.blendUs = spatial.blendMs * 1000;
    head.stableFrames = spatial.stableFrames;
    head.maxStepM = spatial.maxStepCm / 100;
    head.reanchorM = spatial.reanchorCm / 100;
    head.reanchorDeg = spatial.reanchorDeg;
    head.holdWhileStill = spatial.zupt;
    head.holdOnReturn = spatial.holdReturn;
    head.motion
      ..stillAcc = spatial.stillAcc
      ..moveAcc = spatial.moveAcc
      ..stillGyro = spatial.stillGyro;
    leash.leashM = spatial.leashM;
    head.aligner.rollSign = spatial.rollSign;
    head.aligner.resetJumpM = spatial.rebaseM > 0 ? spatial.rebaseM : double.infinity;
  }

  /// The shell's Home View opener (it owns the Home View's spec).
  Future<void> Function()? openHome;

  /// Recenter the view and bring the existing Home View in front.
  Future<String> recenter({String via = 'toolbar'}) async {
    head.recenter();
    await openHome?.call();
    return 'Recentred: the Home View is in front of you.';
  }

  /// adb shell am broadcast -a dev.orion.vision.COMMAND --es text "spatial:..."
  /// `set <key>=<value>` ([SpatialSettings]), `save`, `stats`, `restart`
  /// (the camera with the current switches), `mode <id> <mode>`.
  Future<String> spatialCommand(String cmd) async {
    final space = cmd.indexOf(' ');
    final verb = space < 0 ? cmd : cmd.substring(0, space);
    final rest = space < 0 ? '' : cmd.substring(space + 1).trim();
    String out;
    switch (verb) {
      case 'set':
        final i = rest.indexOf('=');
        final ok = i > 0 && spatial.set(rest.substring(0, i).trim(), rest.substring(i + 1).trim());
        out = ok ? 'set $rest' : 'unknown spatial setting: $rest';
        if (ok) await spatial.save();
        // Switched on by hand: the crash-loop count starts again.
        if (ok && rest.startsWith('arcore')) await _arStartMarker(clear: true);
        if (ok && rest.startsWith('passthrough')) {
          // Asked for by hand: a block from an earlier failure is lifted.
          await compositor.retry();
          _applySpatial();
        }
        if (ok && rest.startsWith('camClock')) await CameraChannel.camClock(spatial.camClock);
      case 'save':
        await spatial.save();
        out = 'saved spatial.json';
      case 'restart':
        await restartCamera();
        out = 'camera restarted';
      case 'mode':
        out = windowCommand('mode $rest');
      case 'recenter':
        out = await recenter(via: 'adb');
      case 'ncfail':
        await compositor.debugFail(rest);
        out = 'native compositor: forced failure "$rest"';
      case 'ncfakecam':
        // A still picture (and its hands) as the camera, for a device without
        // ARCore's camera: `spatial:ncfakecam <file in the app's files> | off`.
        out = await compositor.debugCamera(rest == 'off' || rest.isEmpty ? null : (rest.startsWith('/') ? rest : '${settings.dir.path}/$rest'));
      default:
        out = 'stats';
    }
    return out;
  }

  /// The camera: ARCore (6DoF, the passthrough and the hands from the same
  /// frames) when it is switched on and installed, with the config
  /// [chooseArConfig] picks; else CameraX and rotation only. Every step is
  /// logged under the tag `camera`.
  Future<void> _startCamera() async {
    if (_runtimeDisposed) return;
    try {
      Map<String, dynamic> r;
      ArCameraConfig? chosen;
      String? why;
      final crashLoop = spatial.arcore && await _arCrashLoop();
      if (_runtimeDisposed) return;
      if (crashLoop) {
        spatial.arcore = false;
        await spatial.save();
      }
      if (spatial.arcore) {
        if (_runtimeDisposed) return;
        await _arStartMarker(add: true);
        if (_runtimeDisposed) return;
        var list = await CameraChannel.arConfigs();
        if (_runtimeDisposed) return;
        // ARCore's first availability answer can be "still checking".
        for (var i = 0; i < 10 && list['transient'] == true; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (_runtimeDisposed) return;
          list = await CameraChannel.arConfigs();
          if (_runtimeDisposed) return;
        }
        rearArIds = {
          for (final c in (list['configs'] as List? ?? const []).whereType<Map>())
            if (c['cameraId'] != null) c['cameraId'].toString(),
        };
        final configs = [
          for (final c in (list['configs'] as List? ?? const [])) ?ArCameraConfig.fromMap(c as Map<Object?, Object?>),
        ];
        chosen = list['available'] == true
            ? chooseArConfig(configs, aspect: spatial.aspect, maxWidth: spatial.maxWidth, cpuWidth: spatial.cpuWidth, smallCpuImage: spatial.smallCpu)
            : null;
        why = list['available'] == true ? (chosen == null ? 'no ARCore config runs at 30 fps' : null) : '${list['reason']}';
      } else {
        why = 'switched off (spatial:set arcore=off)';
      }
      if (_runtimeDisposed) return;
      if (chosen != null) {
        r = await CameraChannel.start(arcore: true, config: chosen.index, autoFocus: spatial.autoFocus, outWidth: _passthroughPx(), swapAsync: spatial.swapAsync);
      } else {
        r = await CameraChannel.start();
      }
      if (_runtimeDisposed) return;
      final texture = (r['textureId'] as num?)?.toInt();
      final failure = texture == null ? null : _failedCameraTextures[texture];
      if (failure != null && r['mode'] != 'arcore') throw StateError(failure);
      cameraTextureId.value = texture;
      final w = (r['width'] as num?)?.toDouble() ?? 0;
      final h = (r['height'] as num?)?.toDouble() ?? 0;
      if (w > 0 && h > 0) cameraSize = Size(w, h);
      cameraMode = '${r['mode'] ?? 'camerax'}';
      cameraError = null;
      final fallback = r['fallback'] as String?;
      head.setArRunning(cameraMode == 'arcore', why: cameraMode == 'arcore' ? 'arcore started' : (fallback ?? why ?? 'camerax'));
      if (cameraMode == 'arcore') {
        _arFramesSeen = 0;
        _listenSpatial();
      } else {
        unawaited(_arStartMarker(clear: true));
      }
      cameraInfo = r;
    } catch (e) {
      if (_runtimeDisposed) return;
      _publishCameraFailure('camera failed: $e');
    }
  }

  /// The crash-loop breaker: a file counts ARCore starts that have not yet
  /// reached 5 s of frames. Two in a row (a native crash at the camera's
  /// start kills the app before any adb switch can arrive) turn ARCore off.
  File get _arMarker => File('${settings.dir.path}/arcore_starting');

  Future<bool> _arCrashLoop() async {
    try {
      if (!await _arMarker.exists()) return false;
      return (int.tryParse((await _arMarker.readAsString()).trim()) ?? 0) >= 2;
    } catch (_) {
      return false;
    }
  }

  Future<void> _arStartMarker({bool add = false, bool clear = false}) async {
    try {
      if (clear) {
        if (await _arMarker.exists()) await _arMarker.delete();
        return;
      }
      if (add) {
        final n = await _arMarker.exists() ? (int.tryParse((await _arMarker.readAsString()).trim()) ?? 0) : 0;
        await _arMarker.writeAsString('${n + 1}', flush: true);
      }
    } catch (_) {}
  }


  /// 'arcore' or 'camerax'.
  String cameraMode = 'camerax';
  Set<String> rearArIds = {};
  Map<String, dynamic> cameraInfo = const {};
  StreamSubscription<Map<Object?, Object?>>? _spatialSub;
  int _passthroughSentPx = 0;
  int _arFramesSeen = 0;

  void _listenSpatial() {
    _spatialSub ??= SpatialChannel.frames().listen((e) {
      // ARCore ran (tracked or not): after about 5 s of frames the start
      // counts as good for the crash-loop breaker.
      if (++_arFramesSeen == 150) unawaited(_arStartMarker(clear: true));
      final f = ArFrame.fromMap(e);
      if (f != null) head.onArFrame(f);
    }, onError: (Object _) {});
  }

  /// The passthrough's drawn width in physical px (0 before the first
  /// layout, or when the surface keeps the texture's own size).
  int _passthroughPx() {
    if (!spatial.outputFit) return 0;
    final s = _scene;
    if (s == null) return 0;
    return (s.legacyCameraRect(true).width * screen.pixelRatio).round();
  }

  /// Tells ARCore how wide the passthrough is drawn when that changed by
  /// more than 3 percent (the Headset fit's size changes it).
  void _sendPassthroughWidth() {
    if (cameraMode != 'arcore') return;
    final px = _passthroughPx();
    if (px <= 0 || (_passthroughSentPx > 0 && (px - _passthroughSentPx).abs() < _passthroughSentPx * 0.03)) return;
    _passthroughSentPx = px;
    unawaited(CameraChannel.outputWidth(px).catchError((Object _) {}));
  }

  /// ARCore failed while running and CameraX took over: ARCore is tried
  /// again by itself (after 6 s, then 20 s, then 60 s), because without it
  /// the windows only turn with the head, the compositor has no camera and
  /// a recording falls to Flutter's slow path.
  int _arRetries = 0;
  Timer? _arRetryTimer;
  bool _arRestoring = false;
  void _scheduleArRetry() {
    if (_runtimeDisposed || !spatial.arcore || _arRetries >= 3) return;
    final wait = const [6, 20, 60][_arRetries];
    _arRetryTimer?.cancel();
    _arRetryTimer = Timer(Duration(seconds: wait), () => unawaited(restoreArcore('retry ${_arRetries + 1} after the fallback')));
  }

  /// Back to ARCore from CameraX. True when ARCore runs afterwards.
  Future<bool> restoreArcore(String why) async {
    if (cameraMode == 'arcore') return true;
    if (!spatial.arcore || _arRestoring) return false;
    _arRestoring = true;
    _arRetryTimer?.cancel();
    _arRetries++;
    try {
      await restartCamera();
    } finally {
      _arRestoring = false;
    }
    final ok = cameraMode == 'arcore';
    if (!ok) _scheduleArRetry();
    return ok;
  }

  /// Stops and starts the camera (a changed ARCore switch takes effect).
  Future<void> restartCamera() => _runCameraSerially(() async {
    // Only legacy input is suspended across the stop/start await. The
    // calibrated camera keeps its existing admission/retirement protocol.
    final legacy = cameraMode == 'camerax';
    if (legacy) {
      hands.suspendLiveContacts();
    } else {
      hands.cancelLiveContacts();
    }
    try {
      try {
        await CameraChannel.stop();
      } catch (_) {}
      if (!_runtimeDisposed) await _startCamera();
    } finally {
      if (legacy && !_runtimeDisposed) hands.resumeLiveContacts();
    }
  });

  /// adb shell am broadcast -a dev.orion.vision.COMMAND --es text "window:..."
  /// `mode <id|focused> world|follow|screen`, `modes`.
  String windowCommand(String cmd) {
    final parts = cmd.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    String out;
    if (parts.length == 3 && parts[0] == 'mode') {
      final id = parts[1] == 'focused' ? (windows.focusedWindow?.id ?? '') : parts[1];
      final mode = AnchorMode.parse(parts[2]);
      if (mode == null || windows.byId(id) == null) {
        out = 'window: unknown window or mode: $cmd';
      } else {
        windows.setAnchorMode(id, mode);
        out = 'window: $id is ${windows.anchorModeOf(id).name}';
      }
    } else if (parts.length >= 2 && parts[0] == 'open') {
      // window:open <app id or name | settings | photos | files | keyboard |
      // environments | shorts | a URL>: what a tile on the Home View opens.
      final what = parts.sublist(1).join(' ');
      final spec = _specFor(what);
      if (spec == null) {
        out = 'window: nothing to open for "$what"';
      } else {
        unawaited(windows.open(spec));
        out = 'window: open ${spec.id}';
      }
    } else if (parts.length == 2 && parts[0] == 'close') {
      final ids = parts[1] == 'all' ? windows.windows.map((w) => w.id).where((id) => id != 'home').toList() : [parts[1]];
      for (final id in ids) {
        unawaited(windows.close(id));
      }
      out = 'window: close ${ids.join(', ')}';
    } else if (parts.isNotEmpty && parts[0] == 'list') {
      out = 'window: ${windows.windows.map((w) => '${w.id} ${w.spec.kind.name} ${windows.anchorModeOf(w.id).name} '
          'yaw ${(w.anchor.yaw * 180 / math.pi).toStringAsFixed(1)} d ${w.anchor.distanceM.toStringAsFixed(2)}').join('; ')}';
    } else {
      out = 'window: modes ${{for (final e in windows.anchorModes.value.entries) e.key: e.value.name}}';
    }
    return out;
  }

  WindowSpec? _specFor(String what) {
    switch (what) {
      case 'settings':
        return ShellWindows.settings(this);
      case 'photos':
        return ShellWindows.photos(this);
      case 'files':
        return ShellWindows.files(this);
      case 'keyboard':
        return ShellWindows.keyboard();
      case 'environments':
        return ShellWindows.environments(settings);
      case 'shorts':
        return youtubeShortsSpec();
    }
    if (what.contains('://')) return specForUrl(what);
    final app = AppCatalog.find(what);
    return app == null ? null : specForApp(app, native: hub.nativeApps);
  }

  /// adb shell am broadcast -a dev.orion.vision.COMMAND --es text "viewer:..."
  /// `set <key>=<value>` (see [ViewerSettings]), `save`, `reset`, `stats`.
  Future<String> viewerCommand(String cmd) async {
    final space = cmd.indexOf(' ');
    final verb = space < 0 ? cmd : cmd.substring(0, space);
    final rest = space < 0 ? '' : cmd.substring(space + 1).trim();
    String out;
    switch (verb) {
      case 'set':
        final i = rest.indexOf('=');
        final key = i > 0 ? rest.substring(0, i).trim() : '';
        final x = i > 0 ? double.tryParse(rest.substring(i + 1).trim()) : null;
        if (key == 'systemScale' && x != null && x >= 0.5 && x <= 2) {
          // The system windows (opened from now on), the window bars and the
          // keyboard: 1.35 by default (2026-11-17), 1 for the e9b9e51 sizes.
          ShellScale.systemScale = x;
          out = 'set $rest';
        } else {
          final ok = i > 0 && viewer.set(key, rest.substring(i + 1).trim());
          out = ok ? 'set $rest' : 'unknown viewer setting: $rest';
        }
      case 'save':
        await viewer.save();
        out = 'saved viewer.json';
      case 'reset':
        viewer.reset();
        out = 'reset to ${viewer.profile.name}';
      default:
        out = 'stats';
    }
    return out;
  }

  /// Draws the room at the lens's true angle, so a turn of the head moves
  /// the windows as far as it moves the room.
  void _applyLens(CameraIntrinsics k) {
    hands.deviceIntrinsics ??= k;
    final hfov = k.hfovDeg;
    if (settings.cameraHfovFromDevice && (hfov - settings.cameraHfovDeg).abs() > 0.2 && hfov > 30 && hfov < 120) {
      settings.cameraHfovDeg = hfov;
      settings.changed();
    }
  }

  /// The hand numbers for the HUD and the log.
  String handsStats() {
    final lens = hands.deviceIntrinsics;
    final perHand = [
      for (final h in hub.hands.value)
        'hand ${h.id} ${h.hand.name}: d ${h.pinchDistanceM == null ? '-' : (h.pinchDistanceM! * 100).toStringAsFixed(1)} cm, '
            'depth ${h.depthM == null ? '-' : h.depthM!.toStringAsFixed(2)} m, score ${h.score.toStringAsFixed(2)}, '
            'quality ${h.quality}, armed ${h.armed}, pinching ${h.pinching}',
    ].join('; ');
    final grid = HandGridPanel.summary();
    final gw = windows.byId('handgrid');
    final gridText = grid.n == 0 || gw == null
        ? ''
        : ', grid ${grid.n} taps ${(grid.hitShare * 100).round()}% inside, median '
            '${windowPxToDeg(grid.medianPx, widthM: gw.widthM, nominalWidth: gw.spec.nominalSize.width, distanceM: gw.anchor.distanceM).toStringAsFixed(2)} deg '
            '(p95 ${windowPxToDeg(grid.p95Px, widthM: gw.widthM, nominalWidth: gw.spec.nominalSize.width, distanceM: gw.anchor.distanceM).toStringAsFixed(2)} deg)';
    return 'rate ${hands.rateHz.toStringAsFixed(1)} Hz, inference ${hands.inferenceMs.toStringAsFixed(1)} ms, '
        'capture-state ${hands.captureToState.medianMs.toStringAsFixed(0)} ms (p95 ${hands.captureToState.p95Ms.toStringAsFixed(0)}), '
        'capture-pointer ${pointer.captureToPointer.medianMs.toStringAsFixed(0)} ms (p95 ${pointer.captureToPointer.p95Ms.toStringAsFixed(0)}), '
        'capture-sent ${hands.captureToSent.medianMs.toStringAsFixed(0)} ms, presses ${hands.presses}, '
        'lens ${lens == null ? 'not reported' : lens.toString()}$gridText${perHand.isEmpty ? '' : '; $perHand'}';
  }

  void dispose() {
    _runtimeDisposed = true;
    _endTaggedNaturalTrial();
    fakeHands?.stop();
    compositor.onTaggedNaturalReceipt = null;
    NativeSpatialInputChannel.onTaggedRetired(null);
    final taggedWasRequested = taggedNatural.requested;
    taggedNatural.dispose();
    // Runtime teardown cannot complete another local drain, but invalidate
    // native admission now even while Dart is disposing its participants.
    final bridge = _nativeBridgeSession;
    if (taggedWasRequested && bridge != null && spatialInputFence.lease.epoch > 0) {
      unawaited(NativeSpatialInputChannel.freeze(bridge,spatialInputFence.lease.epoch)
          .then<void>((_) {}, onError:(Object _,StackTrace _) {}));
    }
    spatialInputFence.removeListener(_onSpatialInputFence);
    spatialInputFence.invalidateTagged();
    spatialInputFence.dispose();
    _arRetryTimer?.cancel();
    unawaited(_spatialSub?.cancel());
    _viewportWatchdog?.cancel();
    _viewportRetireWatchdog?.cancel();
    retiringViewportEpoch = 0;
    unawaited(_cameraStatus?.cancel());
    compositor.onLiveProjection = null;
    compositor.onProjectionLost = null;
    compositor.onLegacyViewport = null;
    viewportChanges.dispose();
    _leashTimer?.cancel();
    places.dispose();
    perf.stop();
    handSeg.stop();
    _keys?.cancel();
    pointer.stop();
    unawaited(interaction.cancelActive());
    hands.stop();
    head.stop();
    windows.dispose();
    hub.dispose();
  }
}
