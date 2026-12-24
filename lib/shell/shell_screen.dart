import '../core/throttled_listenable.dart';
import 'dart:math' as math;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:orion_glass/orion_glass.dart';

import '../app/di.dart';
import '../app/native_compositor.dart';
import '../app/tagged_natural.dart';
import '../core/geometry_strip.dart';
import '../app/perf_sweep.dart';
import 'stable_backdrop.dart';
import '../core/hand_tracker.dart' show HandClock;
import '../core/input.dart';
import '../core/platform/channels.dart';
import '../core/window_manager.dart';
import 'brand.dart';
import 'app_specs.dart';
import 'eye_view.dart';
import 'glass_adapter.dart';
import 'hand_mask.dart';
import 'head_locked.dart';
import 'lens_eye.dart';
import 'hud.dart';
import 'native_overlay.dart';
import 'presentation.dart';
import 'scene.dart';
import 'shell_windows.dart';
import 'touch_remap.dart';
import 'mouse_input.dart';
import 'tracking_hint.dart';

/// The whole screen: two eyes side by side, the touch remap over them.
class ShellScreen extends StatefulWidget {
  const ShellScreen({super.key, required this.runtime});
  final OrionRuntime runtime;

  @override
  State<ShellScreen> createState() => _ShellScreenState();
}

class _ShellScreenState extends State<ShellScreen> with WidgetsBindingObserver {
  OrionRuntime get rt => widget.runtime;
  bool _started = false;
  bool _settled = false;
  int _frames = 0;
  double _fps = 0;
  int _fpsStartMs = 0;
  Timer? _hudTimer;
  int _hudTicks = 0;
  StreamSubscription<String>? _cmdSub;
  late final GlassAdapter _glass;
  final HandMaskPredictor _maskPredictor = HandMaskPredictor();

  /// How much newer the passthrough on screen is than a hand's frame: the
  /// frame's age now minus the passthrough's own capture-to-texture time
  /// (about one camera frame and a half, 50 ms).
  int _maskLeadUs(HandState h) {
    final fixed = rt.handTunables.occlusionPredictMs;
    if (fixed >= 0) return fixed * 1000;
    final now = HandClock.instance.nowNativeUs();
    if (now == null || h.captureUs <= 0) return 0;
    return now - h.captureUs - 50000;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _glass = GlassAdapter(rt);
    _glass.install();
    rt.openHome = _openHome;
    _glass.keyboard.addListener(() => setState(() {}));
    _hudTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      // Kept window content refreshes once a second (EyeView.contentOf).
      if (++_hudTicks % 2 == 0) EyeView.contentEpoch++;
      setState(() {});
    });
    rt.comfort.addListener(_onComfort);
    _cmdSub = rt.debugCommand.stream.listen(_onDebugCommand);
    unawaited(_start());
  }

  Future<void> _start() async {
    final ok = await ShellChannel.requestPermissions();
    rt.permissionsGranted = ok;
    await rt.startSensors();
    if (mounted) setState(() => _started = true);
    // And a moment for the first windows to open: the compositor watches
    // Flutter's frames from its start (3 s without one turns it off).
    Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _settled = true);
    });
    // The home view sits in front of the wearer at start.
    unawaited(_openHome());
  }

  Future<void> _openHome() => rt.windows.open(
        WindowSpec(
          id: 'home',
          title: 'Home',
          kind: WindowKind.widget,
          texturePx: const Size(1100, 760),
          widthM: ShellScale.systemWindowM(0.7),
          // Rebuilt with every head pose (the parallax below): drawn as
          // widgets, never as a snapshot image remade each frame.
          snapshot: false,
          // The icons' parallax follows the head, so the Home View rebuilds
          // with the pose itself; its content widget is kept (EyeView).
          content: (context) => AnimatedBuilder(
            animation: _headPaced,
            builder: (context, _) => _glass.home(context),
          ),
        ),
      );

  /// adb shell am broadcast -a dev.orion.vision.COMMAND --es text "..."
  Future<void> _onDebugCommand(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    if (t.startsWith('comfort:')) {
      final cmd = t.substring(8).trim();
      if (cmd == 'reset') {
        rt.comfort.reset();
      } else if (cmd.startsWith('set ')) {
        for (final kv in cmd.substring(4).split(RegExp(r'\s+'))) {
          final i = kv.indexOf('=');
          if (i > 0) rt.comfort.set(kv.substring(0, i), kv.substring(i + 1));
        }
      }
      await rt.comfort.save();
      return;
    }
    if (t.startsWith('window:')) {
      await rt.windows.open(specForUrl(t.substring(7).trim()));
      return;
    }
  }

  void _onComfort() {
    if (mounted) setState(() {});
  }

  Future<void> _openSettings() => rt.windows.open(ShellWindows.settings(rt));

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      rt.head.start();
    } else {
      rt.taggedNatural.invalidate();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    rt.taggedNatural.invalidate();
    _hudTimer?.cancel();
    _cmdSub?.cancel();
    rt.comfort.removeListener(_onComfort);
    super.dispose();
  }

  List<String> _hudLines(SceneGeometry scene) {
    final h = rt.hub.head.value;
    final hands = rt.hub.hands.value;
    if (!rt.settings.hudFull) {
      // The short form: what matters in the headset, in narrow lines.
      return [
        'ui ${_fps.toStringAsFixed(0)} fps  hands ${rt.hands.rateHz.toStringAsFixed(0)} hz ${rt.hands.inferenceMs.toStringAsFixed(0)} ms',
        'cap>ptr ${rt.pointer.captureToPointer.medianMs.toStringAsFixed(0)} ms  presses ${rt.hands.presses}',
        ?rt.perf.warning,
        if (rt.cameraError != null) 'camera: ${rt.cameraError}',
      ];
    }
    return [
      'ui ${_fps.toStringAsFixed(0)} fps  head ${rt.head.rateHz.toStringAsFixed(0)} hz',
      'hands ${rt.perf.handsStats['activeDelegate'] ?? ''} ${rt.hands.rateHz.toStringAsFixed(0)} hz ${rt.hands.inferenceMs.toStringAsFixed(0)} ms  ${hands.length} seen${rt.hub.pinching.value ? '  pinch' : ''}'
          '  cap>ptr ${rt.pointer.captureToPointer.medianMs.toStringAsFixed(0)} ms  presses ${rt.hands.presses}',
      'yaw ${(h.yaw * 57.3).toStringAsFixed(0)}  pitch ${(h.pitch * 57.3).toStringAsFixed(0)}  roll ${(h.roll * 57.3).toStringAsFixed(0)}',
      'cam ${rt.cameraSize.width.toInt()}x${rt.cameraSize.height.toInt()}  focal ${scene.focalPx.toStringAsFixed(0)}  windows ${rt.windows.windows.length}',
      'viewer fov ${(2 * rt.viewer.profile.fovHalfDeg).toStringAsFixed(0)}  ipd ${(rt.viewer.profile.interLensM * 1000).toStringAsFixed(1)}  lens ${scene.lensCorrection ? 'on' : 'off'}',
      ?rt.perf.warning,
      if (rt.cameraError != null) 'camera: ${rt.cameraError}',
    ];
  }

  /// The head pose as the scene follows it: every change while Flutter
  /// draws the camera itself; with the native compositor on (it turns the
  /// last frame with the head at 60 Hz) 30 times a second, and 20 while the
  /// phone is hot (severe or worse).
  /// `perf:set uipace=off` passes every change again.
  late final ThrottledListenable _headPaced = ThrottledListenable(rt.hub.head, () {
    if (!PerfOverrides.uiPace || !rt.compositor.active) return 0;
    return rt.perf.level >= 1 ? 50 : 33;
  });

  /// Turns the native compositor on or off as spatial.json asks
  /// (`spatial:set passthrough=native`), and hands it the scene's geometry
  /// when that changes.
  Object? _compositorKey;
  TaggedNaturalScene? _taggedScene;
  void _syncCompositor(SceneGeometry scene, Size screenLogical, double dpr) {
    // Not before the shell has started: the start screen covers the pose
    // strip, which the compositor reads as a failure (found on the emulator
    // with the compositor on by default: off after 90 unreadable frames).
    // Off while the key setup shows on the flat screen, so it is seen as it is.
    final want = rt.spatial.passthrough == 'native' && _started && _settled;
    final projectionEpoch = rt.requestedViewportEpoch;
    final retiringEpoch = rt.retiringViewportEpoch;
    final key = (want, scene, screenLogical, dpr, rt.cameraMode, rt.spatial.rollSign, rt.settings.cameraLatencyMs, rt.spatial.ncPredictMs, rt.settings.environmentMode,
        rt.spatial.ncFlipCam, rt.spatial.ncFlipUi, PerfOverrides.lensPass, rt.compositor.epoch, projectionEpoch, retiringEpoch);
    if (key == _compositorKey) return;
    _compositorKey = key;
    final calibration = scene.cameraCalibration;
    _taggedScene = null;
    if (want && scene.stereo && !scene.cameraFrustum && calibration != null &&
        rt.cameraMode == 'arcore' && rt.settings.cameraVisible &&
        retiringEpoch == 0 && projectionEpoch == calibration.epoch) {
      final params = NativeCompositorClient.paramsFor(scene,
        dpr: dpr, nativeCamera: true, rollSign: rt.spatial.rollSign,
        camLatencyMs: rt.settings.cameraLatencyMs.toDouble(),
        predictMs: rt.spatial.ncPredictMs, flipCam: rt.spatial.ncFlipCam,
        flipUi: rt.spatial.ncFlipUi, environmentMode: rt.settings.environmentMode,
        requestedProjectionEpoch: projectionEpoch, retiringProjectionEpoch: retiringEpoch,
      );
      _taggedScene = TaggedNaturalScene(scene,params.toString(),calibration.epoch,calibration.revision);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _compositorKey != key) return;
      unawaited(rt.compositor.sync(
        want: want,
        scene: scene,
        screenLogical: screenLogical,
        dpr: dpr,
        arcore: rt.cameraMode == 'arcore',
        rollSign: rt.spatial.rollSign,
        camLatencyMs: rt.settings.cameraLatencyMs.toDouble(),
        predictMs: rt.spatial.ncPredictMs,
        flipCam: rt.spatial.ncFlipCam,
        flipUi: rt.spatial.ncFlipUi,
        environmentMode: rt.settings.environmentMode,
        requestedProjectionEpoch: projectionEpoch,
        retiringProjectionEpoch: retiringEpoch,
      ).then((_) {
        // A refusal or a later state change: look again next frame.
        if (_compositorKey == key && rt.compositor.active != want) _compositorKey = null;
      }));
    });
  }

  /// The native compositor's hand mask settings and, every frame Flutter
  /// draws, its overlay: the pointer, the pinch rings and the hands' depth
  /// hints, with the pose this frame is drawn with.
  final HandDepthGate _depthGate = HandDepthGate();
  void _sendNativeHands(SceneGeometry scene, HeadPose pose) {
    final nc = rt.compositor;
    unawaited(nc.handMask(rt.perf.nativeOcclusionConfig()));
    if (rt.taggedNatural.requested) {
      nc.overlay(poseUs: pose.timestampUs, cursors: const [], rings: const [], hints: const []);
      return;
    }
    if (!rt.perf.nativeOcclusion) return;
    final o = NativeOverlay.build(
      scene: scene,
      pose: pose,
      hands: rt.hub.mouseActive.value ? const [] : rt.hub.hands.value,
      pointers: rt.hub.handPointers.value,
      lastPressMs: rt.hub.lastPress.value,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      gate: _depthGate,
    );
    nc.overlay(poseUs: pose.timestampUs, cursors: o.cursors, rings: o.rings, hints: o.hints);
  }

  void _countFrame() {
    _frames++;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_fpsStartMs == 0) _fpsStartMs = now;
    if (now - _fpsStartMs >= 1000) {
      _fps = _frames * 1000 / (now - _fpsStartMs);
      _frames = 0;
      _fpsStartMs = now;
    }
  }

  @override
  Widget build(BuildContext context) {
    return OrionScope(
      windows: rt.windows,
      input: rt.hub,
      child: GlassApp(
        // The comfort theme: capped whites and the legible text setting.
        theme: rt.comfort.theme,
        // The kit's own text fields (the Settings key field) attach the
        // floating keyboard through this scope; web fields go through the
        // adapter's keyboard host.
        child: GlassKeyboardScope(
        controller: _glass.keyboard,
        child: Scaffold(
        // Transparent under the native compositor: the room shows through
        // wherever Flutter draws nothing.
        backgroundColor: rt.compositor.active ? const Color(0x00000000) : Orion.bg,
        body: LayoutBuilder(
          builder: (context, constraints) {
            final full = Size(constraints.maxWidth, constraints.maxHeight);
            final stereo = rt.settings.stereo;
            // The native compositor's layout once Flutter's surface is twice
            // the screen's height: the eyes' world layers on top, their
            // head-locked layers below.
            final screen = rt.compositor.screen;
            final nativeLayout = stereo && rt.compositor.active && screen != null && full.height > screen.height * 1.5;
            // Each row is the screen's height.
            final eyeSize = stereo ? Size(full.width / 2, nativeLayout ? screen.height : full.height) : full;
            rt.windows.eyeSize = eyeSize;
            return MouseInputScope(
              key: ObjectKey(rt.spatialInputFence),
              hub: rt.hub, registry: rt.registry, inputFence: rt.spatialInputFence,
              scene: () => rt.sceneFor(eyeSize), nativeLayout: nativeLayout,
              child: (mouse) => TouchRemap(
              eyeWidth: stereo ? eyeSize.width : full.width * 2,
              child: AnimatedBuilder(
                animation: Listenable.merge([_headPaced, rt.windows, rt.cameraTextureId, rt.settings, rt.viewer, rt.perf, PerfOverrides.changed, rt.compositor, rt.viewportChanges, rt.taggedNatural]),
                builder: (context, _) {
                  _countFrame();
                  PerfSweep.countBuild();
                  // perf:set passthrough=off (and the sweep): no camera image.
                  final environmentMode = rt.settings.environmentMode;
                  final virtualEnvironment = !rt.settings.cameraVisible;
                  final cameraTex = !virtualEnvironment && PerfOverrides.passthrough
                      ? rt.cameraTextureId.value : null;
                  // Inside the builder, so a Headset fit change redraws at
                  // once (the scene is cached until something changes).
                  final scene = rt.sceneFor(eyeSize);
                  _syncCompositor(scene, nativeLayout ? screen : full, MediaQuery.devicePixelRatioOf(context));
                  final sceneForTag = nativeLayout && !virtualEnvironment && rt.compositor.nativeCamera &&
                      !rt.compositor.debugCameraOn && !PerfOverrides.oneEye && PerfOverrides.passthrough
                      ? _taggedScene : null;
                  rt.taggedNatural.observe(sceneForTag);
                  final taggedCursor = nativeLayout && rt.taggedNatural.requested;
                  final suppressTaggedPointer = rt.taggedNatural.requested && rt.spatialInputFence.closed;
                  // The compositor draws the camera: Flutter draws none.
                  final nativeCam = nativeLayout && rt.compositor.cameraNative;
                  // And the hands in front of the windows, with the pointer
                  // in front of them.
                  final handsInFront = !rt.taggedNatural.requested && rt.perf.nativeOwnsPointer(
                    nativeCamera: !virtualEnvironment && nativeCam,
                    maskRunning: rt.compositor.handsInFront,
                  );
                  rt.registry.headLockedOrigin = nativeLayout ? Offset(0, eyeSize.height) : Offset.zero;
                  var pose = rt.head.drawPose(rt.settings.cameraLatencyMs * 1000);
                  if (PerfOverrides.spin && !nativeLayout) {
                    // perf:set spin=on: a 10 degree sway at 0.5 Hz, for measuring.
                    final t = DateTime.now().microsecondsSinceEpoch / 1e6;
                    pose = pose.copyWith(yaw: pose.yaw + 0.1745 * math.sin(2 * math.pi * 0.5 * t));
                  }
                  final geometryTag = nativeLayout && pose.timestampUs > 0 &&
                      pose.timestampUs <= GeometryStrip.max48
                      ? rt.taggedNatural.tagFor(sceneForTag) : null;
                  // The late rotation warp of the passthrough (sync=warp).
                  final ptPose = rt.head.warpPassthrough ? rt.head.passthroughPose(rt.settings.cameraLatencyMs * 1000) : null;
                  rt.warpStats.add(pose, ptPose);
                  if (nativeCam && !virtualEnvironment) _sendNativeHands(scene, pose);
                  final hud = !rt.settings.showHud
                      ? null
                      : ConstrainedBox(
                          // Narrow, at the left edge under the top bar, so it
                          // never covers the controls.
                          constraints: BoxConstraints(maxWidth: rt.settings.hudFull ? 260 : 150),
                          child: HudPanel(lines: _hudLines(scene), compact: !rt.settings.hudFull),
                        );
                  Widget eye(bool left, {bool native = false}) => EyeView(
                        isLeft: left,
                        scene: scene,
                        windows: rt.windows,
                        hub: rt.hub,
                        registry: rt.registry,
                        interaction: rt.interaction,
                        pose: pose,
                        cameraTextureId: native && nativeCam ? null : cameraTex,
                        background: native && (nativeCam || virtualEnvironment)
                            ? const Color(0x00000000) : Orion.bg,
                        environmentMode: environmentMode,
                        showSkeleton: rt.settings.showHandSkeleton,
                        hud: native ? null : hud,
                        keyboard: _glass.keyboard,
                        occlusion: !virtualEnvironment && rt.perf.occlusion,
                        occlusionWidth: rt.handTunables.occlusionWidth,
                        drawHands: false,
                        pageVeil: rt.comfort.pageVeil,
                        webMipmaps: rt.perf.webMipmaps,
                        passthroughPose: virtualEnvironment ? null : ptPose,
                      );
                  final toolbarBottom = HeadLockedBars.toolbarBottomFor(eyeSize, scene.legacyCameraRect(true));
                  Widget bars(bool left) => HeadLockedBars(
                        isLeft: left,
                        eyeSize: eyeSize,
                        scene: scene,
                        registry: rt.registry,
                        orionState: OrionState.off,
                        assistantControls: false,
                        onHome: () => _openHome(),
                        onRecenter: () => unawaited(rt.recenter(via: 'toolbar')),
                        keyboardShown: rt.hub.focusedText.value != null,
                        onDismissKeyboard: () => rt.hub.keyboard.dismiss(),
                        onMore: () => _openSettings(),
                        toolbarBottom: toolbarBottom,
                      );
                  // The hands go last in each eye, over the head-locked bars
                  // and the HUD too: the real hands are always in front.
                  Widget handsLayer(bool left, {bool separateHeadLockedCursor = false}) => EyeHandsLayer(
                        isLeft: left,
                        scene: scene,
                        hub: rt.hub,
                        pose: pose,
                        // No real hands over the windows under the native
                        // compositor (the camera is not in Flutter there).
                        cameraTextureId: nativeCam ? null : cameraTex,
                        showSkeleton: rt.settings.showHandSkeleton,
                        occlusion: !virtualEnvironment && rt.perf.occlusion,
                        occlusionWidth: rt.handTunables.occlusionWidth,
                        maskLeadUs: _maskLeadUs,
                        passthroughPose: virtualEnvironment ? null : ptPose,
                        maskPredictor: _maskPredictor,
                        segMask: rt.handTunables.occlusionSegment ? rt.handSeg.mask : null,
                        segGrow: rt.handTunables.occlusionSegGrow,
                        compositorDrawsPointer: handsInFront || suppressTaggedPointer,
                        separateHeadLockedCursor: separateHeadLockedCursor,
                      );
                  // One eye: the room and windows, the head-locked bars, the
                  // hands, laid out undistorted in the eye's px, then warped
                  // by the lens pass and cut to the visible band (LensEye).
                  // Only the left eye takes pointers; it sits at the origin,
                  // so its px are the screen's.
                  Widget eyeStack(bool left) {
                    if (!left && PerfOverrides.oneEye) {
                      return Positioned(left: eyeSize.width, top: 0, width: eyeSize.width, height: eyeSize.height, child: const ColoredBox(color: Color(0xFF000000)));
                    }
                    Widget content = SizedBox(
                      width: eyeSize.width,
                      height: eyeSize.height,
                      // One blur pass per eye for the bars and the capsule
                      // (the eye's windows have their own in EyeView).
                      child: StableBackdrop.group('bars-$left',
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Positioned.fill(child: RepaintBoundary(child: eye(left))),
                          Positioned.fill(child: bars(left)),
                          // No prompts to the wearer (2026-11-17): tracking
                          // settles by itself; `spatial:set hint=on` shows it.
                          if (rt.spatial.hint) TrackingHint(isLeft: left, scene: scene, state: rt.head.state, failure: () => rt.head.failure),
                          Positioned.fill(child: handsLayer(left)),
                          if (!suppressTaggedPointer) Positioned.fill(child: MouseCursorLayer(router: mouse, scene: scene, isLeft: left)),
                        ],
                      ),
                      ),
                    );
                    // perf:set eyeScale=0.5: the eye's content at a quarter of
                    // its pixels (the fill-rate test; the picture is small).
                    final es = PerfOverrides.eyeScale;
                    if (es < 1) {
                      content = SizedBox(
                        width: eyeSize.width,
                        height: eyeSize.height,
                        child: ClipRect(child: Transform.scale(scale: es, alignment: Alignment.topLeft, child: content)),
                      );
                    }
                    return Positioned(
                      left: left ? 0 : eyeSize.width,
                      top: 0,
                      width: eyeSize.width,
                      height: eyeSize.height,
                      child: LensEye(scene: scene, isLeft: left, child: left ? content : IgnorePointer(child: content)),
                    );
                  }

                  // The native compositor's layout for one eye: the world
                  // layer in the top row (no camera, no lens pass), the
                  // head-locked layer in the bottom row, the pose strip at
                  // the bottom left.
                  List<Widget> nativeEye(bool left) {
                    final x = left ? 0.0 : eyeSize.width;
                    final hudAt = scene.headLocked(left, EyeView.hudYawDeg, EyeView.hudPitchDeg);
                    return [
                      Positioned(
                        left: x,
                        top: 0,
                        width: eyeSize.width,
                        height: eyeSize.height,
                        child: IgnorePointer(
                          ignoring: !left,
                          child: ClipRect(
                            child: StableBackdrop.group('native-world-$left',
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned.fill(child: RepaintBoundary(child: eye(left, native: true))),
                                  Positioned.fill(child: handsLayer(left,
                                    separateHeadLockedCursor: virtualEnvironment || taggedCursor,
                                  )),
                                  if (!suppressTaggedPointer) Positioned.fill(child: MouseCursorLayer(router: mouse, scene: scene, isLeft: left)),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: x,
                        top: eyeSize.height,
                        width: eyeSize.width,
                        height: eyeSize.height,
                        child: IgnorePointer(
                          ignoring: !left,
                          child: ClipRect(
                            child: StableBackdrop.group('native-locked-$left',
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned.fill(child: bars(left)),
                                  if (hud != null)
                                    Positioned(
                                      left: hudAt.dx,
                                      top: hudAt.dy,
                                      child: IgnorePointer(
                                        child: Transform.scale(
                                          scale: scene.hudPxPerPt,
                                          alignment: Alignment.topLeft,
                                          child: hud,
                                        ),
                                      ),
                                    ),
                                  if (rt.spatial.hint) TrackingHint(isLeft: left, scene: scene, state: rt.head.state, failure: () => rt.head.failure),
                                  if ((virtualEnvironment || taggedCursor) && !suppressTaggedPointer) Positioned.fill(
                                    child: HeadLockedHandCursorLayer(scene: scene, isLeft: left, hub: rt.hub),
                                  ),
                                  if (!suppressTaggedPointer) Positioned.fill(child: MouseCursorLayer(router: mouse, scene: scene, isLeft: left, locked: true)),
                                  if (left) Positioned(left: 0, bottom: 0, child: PoseStrip(
                                    sensorUs: pose.timestampUs,
                                    seq: PoseStrip.frameSeq(rt.compositor.seq++, virtualEnvironment: virtualEnvironment),
                                    geometryGeneration: geometryTag?.generation,
                                  )),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ];
                  }

                  return GlassBackdropScope(
                    liveBlur: rt.perf.blur,
                    // The quality ladder's step 2 (PerfGovernor).
                    shadows: rt.perf.shadows,
                    // The control bars share their eye's blur pass.
                    child: StableBackdrop.group('shell',
                    child: Stack(
                    children: [
                      if (nativeLayout) ...[...nativeEye(true), ...nativeEye(false)] else ...[
                        eyeStack(true),
                        if (stereo) eyeStack(false),
                      ],
                      if (!_started)
                        const Positioned.fill(
                          child: ColoredBox(
                            color: Orion.bg,
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  OrionStar(size: 72),
                                  SizedBox(height: 12),
                                  Text('Orion', style: TextStyle(fontFamily: Orion.display, fontSize: 40, color: Orion.textWhite)),
                                  SizedBox(height: 6),
                                  Text('VISION', style: TextStyle(fontFamily: Orion.mono, fontSize: 12, letterSpacing: 5, color: Orion.cyanSoft)),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  ),
                  );
                },
              ),
              ),
            );
          },
        ),
      ),
      ),
      ),
    );
  }
}

/// System UI stays hidden in the headset.
Future<void> hideSystemUi() => SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
