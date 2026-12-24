import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../core/viewer.dart';
import '../app/perf_sweep.dart' show PerfOverrides;
import 'scene.dart';

/// One eye as the lens shows it: everything the eye draws (the room, the
/// windows, the head-locked controls, the hands) laid out undistorted in the
/// eye's own px, then warped once by the lens pass (shaders/lens.frag, the
/// barrel pre-distortion of [LensWarp]) and cut to the visible band, black
/// outside. Layout and hit testing stay in the undistorted px, so the hand
/// rays, the touch fallback and the registries never see the warp, exactly
/// as Cardboard renders each eye first and distorts at the end.
///
/// Without the shader (no Impeller, or the program failed to load) the eye
/// is still cut to its band, drawn linear.
class LensEye extends StatelessWidget {
  const LensEye({super.key, required this.scene, required this.isLeft, required this.child});

  final SceneGeometry scene;
  final bool isLeft;
  final Widget child;

  static ui.FragmentProgram? _program;
  static String status = 'not loaded';

  /// Loads the lens program once (at start; the shell draws linear until it
  /// is in).
  static Future<void> load() async {
    if (_program != null) return;
    if (!ui.ImageFilter.isShaderFilterSupported) {
      status = 'shader filters unsupported on this renderer, drawn linear';
      return;
    }
    try {
      _program = await ui.FragmentProgram.fromAsset('shaders/lens.frag');
      status = 'lens shader loaded';
    } catch (e) {
      status = 'lens shader failed: $e';
    }
  }

  /// Whether the warp is drawn now.
  static bool get active => _program != null;

  static ui.ImageFilter? filterFor(LensWarp warp, Size eye, {double originPx = 0}) {
    final program = _program;
    if (program == null) return null;
    final shader = program.fragmentShader();
    final u = warp.uniforms(eye);
    for (var i = 0; i < u.length; i++) {
      // Floats 0 and 1 are u_size, which the engine sets.
      shader.setFloat(2 + i, u[i]);
    }
    shader.setFloat(2 + u.length, originPx);
    return ui.ImageFilter.shader(shader);
  }

  @override
  Widget build(BuildContext context) {
    final eye = scene.eyeSize;
    if (!scene.stereo) return SizedBox(width: eye.width, height: eye.height, child: ClipRect(child: child));
    final band = scene.band(isLeft);
    final warp = scene.warp(isLeft);
    final originPx = isLeft ? 0.0 : eye.width * MediaQuery.devicePixelRatioOf(context);
    final filter = warp == null || !PerfOverrides.lensPass ? null : filterFor(warp, eye, originPx: originPx);
    // The layer the filter reads is exactly the eye: an opaque black ground
    // under the content and a clip to the eye's box.
    final layer = SizedBox(
      width: eye.width,
      height: eye.height,
      child: ClipRect(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            const Positioned.fill(child: ColoredBox(color: Color(0xFF000000))),
            Positioned.fill(child: filter == null ? ClipRect(clipper: _BandClipper(band), child: child) : child),
          ],
        ),
      ),
    );
    if (filter == null) return layer;
    return SizedBox(width: eye.width, height: eye.height, child: ImageFiltered(imageFilter: filter, child: layer));
  }
}

class _BandClipper extends CustomClipper<Rect> {
  const _BandClipper(this.band);
  final Rect band;

  @override
  Rect getClip(Size size) => band;

  @override
  bool shouldReclip(covariant _BandClipper old) => old.band != band;
}
