import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;
import 'package:orion_glass/orion_glass.dart';

import '../core/input.dart';
import '../core/window_manager.dart';
import '../windows/window_manager_impl.dart';
import '../app/perf_sweep.dart' show PerfOverrides;
import 'brand.dart';
import 'comfort.dart';
import 'hand_mask.dart';
import 'interaction.dart';
import 'plain_chrome.dart';
import 'presentation.dart';
import 'ray_caster.dart';
import 'scene.dart';
import 'shell_windows.dart';
import 'stable_backdrop.dart';
import 'window_snapshot.dart';

/// One eye: the room, the windows at their places, the hands, the cursor
/// and the head-locked HUD. Both eyes build this with the same state.
class EyeView extends StatelessWidget {
  const EyeView({
    super.key,
    required this.isLeft,
    required this.scene,
    required this.windows,
    required this.hub,
    required this.registry,
    required this.interaction,
    required this.pose,
    required this.cameraTextureId,
    required this.showSkeleton,
    required this.hud,
    this.keyboard,
    this.background = Orion.bg,
    this.headPositionM = headAtOrigin,
    this.occlusion = false,
    this.occlusionWidth = 1.0,
    this.maskLeadUs,
    this.maskPredictor,
    this.drawHands = true,
    this.pageVeil = 0,
    this.webMipmaps = true,
    this.passthroughPose,
    this.environmentMode = 'camera',
  });

  /// The head's pose when the camera frame on screen was taken; the
  /// passthrough is turned from it to [pose] (the late rotation warp,
  /// [SceneGeometry.passthroughWarp]). Null draws it as it is.
  final HeadPose? passthroughPose;

  /// Web pages sampled with mipmaps where the backend has them (true) or
  /// bilinear (the quality ladder's step 2).
  final bool webMipmaps;

  /// A window's content widget, built once per window and spec and reused
  /// by both eyes and every frame (2026-11-17): the head pose redraws the
  /// shell up to 120 times a second, and building each window's content
  /// twice per frame cost most of the 9 to 12 ms build. The same widget
  /// instance makes Flutter skip the content's subtree; the content still
  /// rebuilds itself on its own state and inherited changes.
  /// `hands:set memoContent=false` builds it every frame as before.
  ///
  /// Kept per [contentEpoch]: the shell moves the epoch on once a second, so
  /// a panel that showed live figures through its parent's rebuild (a
  /// Settings row with a rate or a status) still refreshes, at 1 Hz instead
  /// of every frame.
  static final Expando<(int, Widget)> _contentMemo = Expando<(int, Widget)>('window content');
  static bool memoContent = true;
  static int contentEpoch = 0;

  static Widget contentOf(WindowState w, BuildContext context) {
    final build = w.spec.content;
    if (build == null) return const SizedBox();
    if (!memoContent) return build(context);
    final kept = _contentMemo[w.spec];
    if (kept != null && kept.$1 == contentEpoch) return kept.$2;
    final made = build(context);
    _contentMemo[w.spec] = (contentEpoch, made);
    return made;
  }

  /// Black over web pages, 1 - the comfort brightness (ComfortSettings).
  final double pageVeil;

  /// Draw the hands layer here (false when the shell draws [EyeHandsLayer]
  /// as its own last layer, over the head-locked UI).
  final bool drawHands;

  /// Draw the real hands over the windows (the passthrough inside a hand
  /// silhouette, [HandMask]).
  final bool occlusion;
  final double occlusionWidth;

  /// How far ahead of a hand's capture the passthrough on screen is, us.
  final int Function(HandState h)? maskLeadUs;
  final HandMaskPredictor? maskPredictor;

  /// An extra shift of the head in the world on top of the pose's own
  /// position (the look tests move it).
  final HeadPositionM headPositionM;

  final bool isLeft;
  final SceneGeometry scene;
  final WindowManagerImpl windows;
  final InputHub hub;
  final RegionRegistry registry;
  final WindowInteraction interaction;

  /// The (delayed) head pose the windows are drawn with.
  final HeadPose pose;
  final int? cameraTextureId;
  final bool showSkeleton;
  final Widget? hud;

  /// The glass keyboard, drawn below the window its target lives in.
  final GlassKeyboardController? keyboard;

  /// Only the native compositor renders the panorama. If it is unavailable,
  /// show a neutral room and never expose the tracking camera as fallback.
  final String environmentMode;

  /// Behind the camera image (transparent for the look tests).
  final Color background;

  /// Where the debug HUD's top left corner sits in the headset, degrees
  /// from straight ahead: left of the toolbar's region, under the top bar.
  static const double hudYawDeg = -30;
  static const double hudPitchDeg = 14;

  /// The keyboard's own layout width, nominal px.
  static const double keyboardWidth = 760;

  /// The window the floating keyboard sits under: the focused field's
  /// window, else the focused window.
  static WindowState? keyboardTarget(WindowManagerImpl windows, GlassKeyboardController kb) {
    final targetId = kb.target?.id;
    final target = targetId == null || targetId == 'shell' ? windows.focusedWindow : windows.byId(targetId);
    return target ?? windows.focusedWindow;
  }

  /// The keyboard's plane under [target]: its width and height in metres and
  /// how far its centre is below the window's centre. It lies in the
  /// window's plane, 70 nominal px below it, as wide as the window (within
  /// 0.6 to 1.4 of its own 760 px).
  static (double, double, double) keyboardPlane(WindowState target) {
    final nominal = target.spec.nominalSize;
    // The keyboard is the system's: 1.35 times larger under a web window
    // (a system window is that much larger in metres already, 2026-11-17).
    final mPerPx = target.widthM / nominal.width * ShellScale.barScaleFor(target.spec.kind == WindowKind.widget);
    final kbHeight = GlassKeyboard.heightFor(5, 56, width: keyboardWidth);
    final kbWidthM = keyboardWidth * (nominal.width / keyboardWidth).clamp(0.6, 1.4) * mPerPx;
    final kbHeightM = kbWidthM * kbHeight / keyboardWidth;
    final downM = target.heightM / 2 + 70 * mPerPx + kbHeightM / 2;
    return (kbWidthM, kbHeightM, downM);
  }

  /// A system window drawn once into an image for both eyes
  /// (`perf:set snapshotWindows=on`, [WindowSnapshot]); web and native
  /// windows are textures already and are drawn as they are.
  Widget _snapshot(BuildContext context, WindowState w, WindowQuad quad, double boxW, double boxH, Widget child) {
    // Always in the tree (switched by enabled), so turning it on or off
    // keeps the window's state (no open animation replayed).
    final on = PerfOverrides.snapshotWindows && w.spec.kind == WindowKind.widget && w.spec.snapshot;
    final scale = quad.bounds.width / w.spec.nominalSize.width;
    final ratio = on ? WindowSnapshot.ratioFor(MediaQuery.devicePixelRatioOf(context), scale, sideLogical: math.max(boxW, boxH)) : 1.0;
    return WindowSnapshot(id: '${w.id}/${identityHashCode(scene)}', producer: isLeft, pixelRatio: ratio, enabled: on, child: child);
  }

  @override
  Widget build(BuildContext context) {
    final eye = scene.eyeSize;
    final cam = scene.cameraRect(isLeft);
    final chrome = windows.chromeBuilder ?? plainChrome;
    final visibleCamera = environmentMode == 'camera' ? cameraTextureId : null;
    if (isLeft) {
      // The hands cast their rays against what this frame draws.
      registry.planes.clear();
      registry.drawnPose = pose;
    }
    final children = <Widget>[
      Positioned.fill(child: ColoredBox(color: background)),
      if (visibleCamera != null)
        if (passthroughPose == null)
          Positioned.fromRect(rect: cam, child: Texture(textureId: visibleCamera, filterQuality: FilterQuality.low))
        else
          Positioned.fill(
            child: Transform(
              transform: scene.passthroughWarp(isLeft, pose, passthroughPose!),
              child: Stack(
                clipBehavior: Clip.none,
                children: [Positioned.fromRect(rect: cam, child: Texture(textureId: visibleCamera, filterQuality: FilterQuality.low))],
              ),
            ),
          ),
      // The Environments window dims the room behind the windows.
      Positioned.fill(
        child: IgnorePointer(
          child: ValueListenableBuilder<double>(
            valueListenable: EnvironmentsPanel.roomDim,
            builder: (context, dim, _) => dim <= 0 ? const SizedBox.shrink() : ColoredBox(color: Color.fromRGBO(0, 0, 0, dim)),
          ),
        ),
      ),
      if (visibleCamera == null && background.a > 0)
        Positioned.fill(
          child: Center(
            child: Text(
              environmentMode == 'camera' ? 'camera starting' : 'Virtual environment requires native stereo',
              style: TextStyle(fontFamily: Orion.mono, fontSize: 11, color: Orion.textFaint)),
          ),
        ),
    ];
    var order = 0;
    for (final w in windows.windows) {
      order++;
      if (!PerfOverrides.shows(w.id)) {
        if (isLeft) {
          registry.frames[w.id] = const Rect.fromLTWH(-1e6, -1e6, 1, 1);
          registry.begin(w.id);
        }
        continue;
      }
      final quad = scene.windowQuad(isLeft, w, pose, headM: headPositionM);
      if (quad == null) {
        // Behind the eye: not drawn, and no frame to hit.
        if (isLeft) {
          registry.frames[w.id] = const Rect.fromLTWH(-1e6, -1e6, 1, 1);
          registry.begin(w.id);
        }
        continue;
      }
      final rect = quad.bounds;
      if (isLeft) {
        registry.frames[w.id] = rect;
        registry.begin(w.id);
        RayCaster.recordWindow(registry, w, order);
      }
      final nominal = w.spec.nominalSize;
      Widget content;
      if (w.spec.kind == WindowKind.web || w.spec.kind == WindowKind.native) {
        // The texture is rendered at its size on screen (RenderQuality), so
        // the one downscale stays inside bilinear's clean range; medium asks
        // for mipmaps where the backend has them. The page fades up from
        // dark when it first has pixels and stays under the comfort veil.
        // Until the page has its first pixels (or has loaded) the window is
        // its card with the spinner, not a black texture: a black pane
        // popping up and then the page read as the window flickering open
        // (my file at 66.5 s, Shorts opening).
        final hasPixels = w.textureId != null && (w.pageVisible || !w.loading || SoftPage.hasFaded(w.textureId!));
        content = hasPixels
            ? SoftPage(shown: true, veil: pageVeil, fadeKey: w.textureId, child: Texture(textureId: w.textureId!, filterQuality: webMipmaps ? FilterQuality.medium : FilterQuality.low))
            : const ColoredBox(color: Orion.bgCard, child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: Orion.cyan)));
      } else {
        // The left eye's copy takes the pointer; the right eye's lists
        // follow its scroll (StereoScroll).
        content = StereoScrollScope(id: w.id, leader: isLeft, child: contentOf(w, context));
      }
      content = WindowRegion(
        kind: WindowRegionKind.content,
        child: SizedBox(
          width: nominal.width,
          height: nominal.height,
          // Both eyes keep the content's own layer, so a pose change that
          // only moves the window's transform repaints none of it.
          child: RepaintBoundary(key: isLeft ? registry.boundaryOf(w.id) : null, child: content),
        ),
      );
      // The layout box is the content plus room below it for the bar and
      // ornaments, so the pointer can reach them. It is laid out at the
      // window's nominal size and mapped onto the window's plane in the
      // world with one perspective transform (a homography), so the chrome
      // in the plane foreshortens with the content. The transform covers
      // the whole eye, so hits anywhere in the eye reach the plane.
      const bottomRoom = 160.0;
      const sideRoom = 80.0;
      final boxW = nominal.width + 2 * sideRoom;
      final boxH = nominal.height + bottomRoom;
      final local = Rect.fromLTWH(sideRoom, 0, nominal.width, nominal.height);
      children.add(
        Positioned(
          // Keyed by window: an element follows its window when another one
          // opens, closes or comes to the front, so no window's subtree (its
          // page fade, its snapshot) is rebuilt by a neighbour's change.
          key: ValueKey<String>('window:${w.id}'),
          left: 0,
          top: 0,
          width: math.max(boxW, eye.width),
          height: math.max(boxH, eye.height),
          child: Transform(
            transform: quad.homographyFrom(local),
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: 0,
              maxWidth: double.infinity,
              minHeight: 0,
              maxHeight: double.infinity,
              child: _snapshot(
                context,
                w,
                quad,
                boxW,
                boxH,
                SizedBox(
                  width: boxW,
                  height: boxH,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: sideRoom,
                        top: 0,
                        child: WindowRegionScope(
                          windowId: w.id,
                          registry: registry,
                          record: isLeft,
                          handler: interaction,
                          child: w.spec.chromeless ? content : chrome(context, w, content),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    // The floating keyboard under the window that holds the focused field.
    final kb = keyboard;
    if (kb != null && kb.visible) {
      final target = keyboardTarget(windows, kb);
      if (target != null) {
        const kbWidth = keyboardWidth;
        final kbHeight = GlassKeyboard.heightFor(5, 56, width: kbWidth);
        final (kbWidthM, kbHeightM, downM) = keyboardPlane(target);
        final kbFrame = SceneGeometry.windowFrame(target, pose);
        final quad = scene.planeQuad(isLeft, target.anchor, kbWidthM, kbHeightM, pose, downM: downM, headM: headPositionM, frame: kbFrame);
        if (quad != null) {
          if (isLeft) {
            registry.frames['keyboard'] = quad.bounds;
            RayCaster.recordKeyboard(registry, target.anchor, kbWidthM, kbHeightM, downM, frame: kbFrame);
          }
          children.add(
            Positioned(
              left: 0,
              top: 0,
              width: math.max(kbWidth, eye.width),
              height: math.max(kbHeight, eye.height),
              child: Transform(
                transform: quad.homographyFrom(Rect.fromLTWH(0, 0, kbWidth, kbHeight)),
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: 0,
                  maxWidth: double.infinity,
                  minHeight: 0,
                  maxHeight: double.infinity,
                  child: SizedBox(width: kbWidth, height: kbHeight, child: GlassKeyboard(controller: kb, width: kbWidth)),
                ),
              ),
            ),
          );
        }
      }
    }
    if (hud != null) {
      if (scene.stereo) {
        // Head-locked in angles: its top left corner [hudYawDeg] left and
        // [hudPitchDeg] up, its points at the HUD's own angular size.
        final at = scene.headLocked(isLeft, hudYawDeg, hudPitchDeg);
        children.add(
          Positioned(
            left: at.dx,
            top: at.dy,
            child: IgnorePointer(child: Transform.scale(scale: scene.hudPxPerPt, alignment: Alignment.topLeft, child: hud!)),
          ),
        );
      } else {
        children.add(Positioned(left: 6, top: 62, child: IgnorePointer(child: hud!)));
      }
    }
    // The hands (occlusion, skeleton, hit rings). The shell draws them as
    // its last layer instead, over the head-locked bars too.
    if (drawHands) {
      children.add(
        Positioned.fill(
          child: EyeHandsLayer(
            isLeft: isLeft,
            scene: scene,
            hub: hub,
            pose: pose,
            cameraTextureId: visibleCamera,
            showSkeleton: showSkeleton,
            occlusion: environmentMode == 'camera' && occlusion,
            occlusionWidth: occlusionWidth,
            maskLeadUs: maskLeadUs,
            maskPredictor: maskPredictor,
          ),
        ),
      );
    }
    // One backdrop group per eye: every glass surface shares one blur pass.
    return SizedBox(
      width: eye.width,
      height: eye.height,
      child: ClipRect(child: StableBackdrop.group('eye-$isLeft-${identityHashCode(scene)}', child: Stack(clipBehavior: Clip.none, children: children))),
    );
  }
}

/// The hands in one eye, drawn over everything else: the real hands (the
/// passthrough again inside the hand silhouette, [HandMask]), then the
/// skeleton, the ring between the fingers, the hit ring and the press flash.
/// Sized to the eye; ignores pointers.
class EyeHandsLayer extends StatelessWidget {
  const EyeHandsLayer({
    super.key,
    required this.isLeft,
    required this.scene,
    required this.hub,
    required this.pose,
    required this.cameraTextureId,
    required this.showSkeleton,
    this.occlusion = false,
    this.occlusionWidth = 1.0,
    this.passthroughPose,
    this.maskLeadUs,
    this.maskPredictor,
    this.segMask,
    this.segGrow = 1.6,
    this.compositorDrawsPointer = false,
    this.separateHeadLockedCursor = false,
  });

  /// The native compositor draws the hands in front of the windows and the
  /// pointer and pinch ring in front of the hands: this layer leaves them out.
  final bool compositorDrawsPointer;

  /// Native VR composites head-locked controls after the world layer and does
  /// not warp them with the world pose. Draw their cursor in that layer too.
  final bool separateHeadLockedCursor;

  /// The hands' segmentation (the hand's own pixels); null or stale: the
  /// landmark silhouette alone.
  final ValueListenable<SegMask?>? segMask;

  /// The silhouette that bounds the segmentation (no face or other skin),
  /// this much wider than the plain one.
  final double segGrow;

  final bool isLeft;
  final SceneGeometry scene;
  final InputHub hub;
  final HeadPose pose;
  final int? cameraTextureId;
  final bool showSkeleton;
  final bool occlusion;
  final double occlusionWidth;
  final int Function(HandState h)? maskLeadUs;

  /// The camera frame's pose: the hands' passthrough copy is turned with the
  /// room's (EyeView.passthroughPose).
  final HeadPose? passthroughPose;
  final HandMaskPredictor? maskPredictor;

  @override
  Widget build(BuildContext context) {
    final cam = scene.cameraRect(isLeft);
    final tex = cameraTextureId;
    return IgnorePointer(
      child: ClipRect(
        child: ValueListenableBuilder<List<HandState>>(
          valueListenable: hub.hands,
          builder: (context, hands, _) {
            final layers = <Widget>[];
            final present = [for (final h in hands) if (h.present && h.landmarks.length >= 21) h];
            if (occlusion && tex != null && present.isNotEmpty) {
              final pts = [
                for (final h in present) maskPredictor == null ? h.landmarks : maskPredictor!.predict(h, maskLeadUs?.call(h) ?? 0),
              ];
              // The predicted shift of the first hand, for the segmentation.
              final shift = pts[0][0] - present[0].landmarks[0];
              final seg = segMask?.value;
              final newest = present.map((h) => h.captureUs).reduce(math.max);
              final fresh = seg != null && (newest - seg.captureUs).abs() < 150000;
              Widget passthrough = Stack(
                clipBehavior: Clip.none,
                children: [Positioned.fromRect(rect: cam, child: Texture(textureId: tex, filterQuality: FilterQuality.low))],
              );
              final Path path;
              if (fresh) {
                // The hand's own pixels, bounded by a wider silhouette so no
                // face or other skin passes.
                final a = scene.cameraPoint(isLeft, seg.crop.topLeft + shift);
                final b = scene.cameraPoint(isLeft, seg.crop.bottomRight + shift);
                final m = Matrix4.identity()
                  ..translateByDouble(a.dx, a.dy, 0, 1)
                  ..scaleByDouble((b.dx - a.dx) / seg.image.width, (b.dy - a.dy) / seg.image.height, 1, 1);
                passthrough = ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (_) => ImageShader(seg.image, TileMode.decal, TileMode.decal, m.storage, filterQuality: FilterQuality.medium),
                  child: passthrough,
                );
                path = HandMask.build(pts, (q) => scene.cameraPoint(isLeft, q), width: occlusionWidth * segGrow);
              } else {
                path = HandMask.build(pts, (q) => scene.cameraPoint(isLeft, q), width: occlusionWidth);
              }
              Widget occluder = ClipPath(clipper: _PathClipper(path), child: passthrough);
              final pp = passthroughPose;
              if (pp != null) occluder = Transform(transform: scene.passthroughWarp(isLeft, pose, pp), child: occluder);
              layers.add(Positioned.fill(child: occluder));
            }
            layers.add(
              Positioned.fill(
                child: ValueListenableBuilder<Offset?>(
                  valueListenable: hub.pointerPosition,
                  builder: (context, pointer, _) => ValueListenableBuilder<bool>(
                    valueListenable: hub.mouseActive,
                    builder: (_, mouseActive, _) => CustomPaint(
                    painter: _HandPainter(
                      hands: hands,
                      scene: scene,
                      isLeft: isLeft,
                      pointer: pointer,
                      pinching: hub.pinching.value,
                      showSkeleton: showSkeleton,
                      mouseActive: mouseActive,
                      gaze: scene.gazeCursor(isLeft),
                      pointers: hub.handPointers.value,
                      pose: pose,
                      lastPressMs: hub.lastPress.value,
                      skipPointer: compositorDrawsPointer,
                      separateHeadLockedCursor: separateHeadLockedCursor,
                    ),
                  ),
                  ),
                ),
              ),
            );
            return Stack(clipBehavior: Clip.none, children: layers);
          },
        ),
      ),
    );
  }
}

class _HandPainter extends CustomPainter {
  _HandPainter({
    required this.hands,
    required this.scene,
    required this.isLeft,
    required this.pointer,
    required this.pinching,
    required this.mouseActive,
    required this.showSkeleton,
    required this.gaze,
    this.pointers = const [],
    this.pose = HeadPose.zero,
    this.lastPressMs = 0,
    this.skipPointer = false,
    this.separateHeadLockedCursor = false,
  });

  /// The compositor draws the pinch ring and the hit cursor (native mode).
  final bool skipPointer;
  final bool separateHeadLockedCursor;

  /// When the last press went down: a ring flashes out from the hit point.
  final int lastPressMs;

  /// Where each hand's ray meets a window: the hit cursor, drawn in both
  /// eyes at the window's depth.
  final List<HandPointer> pointers;
  final HeadPose pose;

  final List<HandState> hands;
  final SceneGeometry scene;
  final bool isLeft;
  final Offset? pointer;
  final bool pinching;
  final bool mouseActive;
  final bool showSkeleton;
  final Offset gaze;

  static const _bones = [
    [0, 1], [1, 2], [2, 3], [3, 4],
    [0, 5], [5, 6], [6, 7], [7, 8],
    [5, 9], [9, 10], [10, 11], [11, 12],
    [9, 13], [13, 14], [14, 15], [15, 16],
    [13, 17], [17, 18], [18, 19], [19, 20], [0, 17],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    // Ring and cursor sizes in angles in the headset: one unit is 0.12
    // degrees (the look these had at the old 476 px per tan).
    final u = scene.stereo ? scene.focalPx * math.tan(0.12 * math.pi / 180) : 1.0;
    final line = Paint()
      ..color = Orion.cyan.withValues(alpha: 0.55)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    final dot = Paint()..color = Orion.textWhite.withValues(alpha: 0.8);
    for (final h in hands) {
      if (!h.present) continue;
      final pts = [for (final p in h.landmarks) scene.cameraPoint(isLeft, p)];
      if (showSkeleton) {
        for (final b in _bones) {
          canvas.drawLine(pts[b[0]], pts[b[1]], line);
        }
        for (final p in pts) {
          canvas.drawCircle(p, 2.2, dot);
        }
      }
      // The pointer ring between the pinching tips.
      if (skipPointer || mouseActive) continue;
      final c = scene.cameraPoint(isLeft, h.pointer);
      final r = (14 - 8 * h.pinch) * u;
      canvas.drawCircle(c, r, Paint()..color = Orion.glow(0.25)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..color = h.pinching ? Orion.cyan : Orion.textWhite
          ..style = PaintingStyle.stroke
          ..strokeWidth = h.pinching ? 2.5 : 1.5,
      );
    }
    for (final p in skipPointer || mouseActive ? const <HandPointer>[] : pointers) {
      if (separateHeadLockedCursor && HeadLockedHandCursorLayer.position(scene, isLeft, p) != null) continue;
      final w = p.hitWorld;
      if (w == null) continue;
      final c = scene.projectWorld(isLeft, Vector3(w.x, w.y, w.z), pose);
      if (c == null) continue;
      _paintHitCursor(canvas, p, c, u, lastPressMs);
    }
    if (hands.isEmpty && !mouseActive) {
      // The gaze cursor: a small ring straight ahead.
      final p = isLeft ? gaze : scene.gazeCursor(false);
      canvas.drawCircle(p, 5 * u, Paint()..color = Orion.glow(0.3)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
      canvas.drawCircle(p, 4 * u, Paint()..color = Orion.textWhite.withValues(alpha: 0.9)..style = PaintingStyle.stroke..strokeWidth = 1.5);
    }
  }

  @override
  bool shouldRepaint(covariant _HandPainter old) => true;
}

/// The bottom-row cursor in native VR. This layer contains no camera image or
/// skeleton and cannot consume touches. Its coordinates are from the actual
/// Flutter hit-test, not the world point reprojected with a newer head pose.
class HeadLockedHandCursorLayer extends StatelessWidget {
  const HeadLockedHandCursorLayer({
    super.key,
    required this.scene,
    required this.isLeft,
    required this.hub,
  });

  final SceneGeometry scene;
  final bool isLeft;
  final InputHub hub;

  /// HandPointer.eyePx is in the two-row Flutter surface. A head-locked hit
  /// has a non-null hitWorld (the ray's fallback point), no window ID, and
  /// the head-locked row origin (0, eyeHeight) already included by RayCaster.
  /// Right-eye head-locked controls are translated by the same stereo offset
  /// as the left controls; apply it directly without introducing a pose warp.
  static Offset? position(SceneGeometry scene, bool isLeft, HandPointer p) {
    final h = scene.eyeSize.height;
    if (p.hitWorld == null || p.windowId != null ||
        !p.eyePx.isFinite || p.eyePx.dy < h || p.eyePx.dy >= 2 * h) {
      return null;
    }
    final left = p.eyePx - Offset(0, h);
    return isLeft ? left :
        left + (scene.headLocked(false, 0, 0) - scene.headLocked(true, 0, 0));
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: AnimatedBuilder(
      animation: Listenable.merge([hub.handPointers, hub.lastPress]),
      builder: (_, _) => CustomPaint(
        painter: _HeadLockedHandCursorPainter(
          scene, isLeft, hub.handPointers.value, hub.lastPress.value,
        ),
      ),
    ),
  );
}

class _HeadLockedHandCursorPainter extends CustomPainter {
  const _HeadLockedHandCursorPainter(this.scene, this.isLeft, this.pointers, this.lastPressMs);
  final SceneGeometry scene;
  final bool isLeft;
  final List<HandPointer> pointers;
  final int lastPressMs;

  @override
  void paint(Canvas canvas, Size size) {
    final u = scene.stereo ? scene.focalPx * math.tan(0.12 * math.pi / 180) : 1.0;
    for (final p in pointers) {
      final c = HeadLockedHandCursorLayer.position(scene, isLeft, p);
      if (c != null) _paintHitCursor(canvas, p, c, u, lastPressMs);
    }
  }

  @override
  bool shouldRepaint(covariant _HeadLockedHandCursorPainter old) => true;
}

void _paintHitCursor(Canvas canvas, HandPointer p, Offset c, double u, int lastPressMs) {
  // A ring while hovering, a dot while pressed, as on HoloLens; a soft
  // dark halo keeps it visible on light glass and on the room.
  canvas.drawCircle(c, 9 * u, Paint()..color = const Color(0x55000000)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
  if (p.pressing || p.poking) {
    canvas.drawCircle(c, 6 * u, Paint()..color = Orion.cyan);
    canvas.drawCircle(c, 6 * u, Paint()..color = Orion.textWhite..style = PaintingStyle.stroke..strokeWidth = 1.5);
  } else {
    canvas.drawCircle(
      c,
      8 * u,
      Paint()
        ..color = Orion.textWhite.withValues(alpha: 0.95)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2,
    );
  }
  // The press flash: a ring that grows and fades over 300 ms.
  final age = DateTime.now().millisecondsSinceEpoch - lastPressMs;
  if (p.pressing && age >= 0 && age < 300) {
    final t = age / 300;
    canvas.drawCircle(
      c,
      (8 + 22 * t) * u,
      Paint()
        ..color = Orion.cyan.withValues(alpha: 0.9 * (1 - t))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3 * (1 - t) + 1,
    );
  }
}

class _PathClipper extends CustomClipper<Path> {
  _PathClipper(this.path);
  final Path path;

  @override
  Path getClip(Size size) => path;

  @override
  bool shouldReclip(covariant _PathClipper old) => !identical(old.path, path);
}
