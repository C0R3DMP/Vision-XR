import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/native_compositor.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:vector_math/vector_math_64.dart' show Matrix4;

void main() {
  testWidgets('Natural stereo grid matches the stationary native UV and lens mask', (tester) async {
    const size = ui.Size(1024, 945);
    final scene = SceneGeometry(
      eyeSize: size,
      viewer: ViewerProfile.g05,
      screen: const ScreenGeometry(sizeLogical: ui.Size(2048, 945), pixelRatio: 1, xdpi: 347.406),
      stereo: true,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 67.14,
      fillPassthrough: true,
    );
    final params = NativeCompositorClient.paramsFor(scene, dpr: 1, nativeCamera: true, rollSign: 1, camLatencyMs: 0);
    for (final left in [true, false]) {
      final eye = (params['eyes'] as List)[left ? 0 : 1] as Map;
      final cam = eye['camRect'] as List<double>;
      final lens = eye['lens'] as List<double>;
      final rect = scene.cameraRect(left);
      final warp = scene.warp(left)!;
      // Red grid over green camera, blue reference outside camera.
      final source = ui.PictureRecorder();
      final canvas = ui.Canvas(source);
      canvas.drawColor(const ui.Color(0xff0000ff), ui.BlendMode.src);
      canvas.clipRect(rect);
      canvas.drawRect(rect, ui.Paint()..color = const ui.Color(0xff00ff00));
      for (var i = 0; i < 16; i++) {
        final x = rect.left + i * rect.width / 16;
        canvas.drawLine(
          ui.Offset(x, rect.top),
          ui.Offset(x, rect.bottom),
          ui.Paint()
            ..color = const ui.Color(0xffff0000)
            ..strokeWidth = 2,
        );
        final y = rect.top + i * rect.height / 9;
        canvas.drawLine(
          ui.Offset(rect.left, y),
          ui.Offset(rect.right, y),
          ui.Paint()
            ..color = const ui.Color(0xffff0000)
            ..strokeWidth = 2,
        );
      }
      final pixels = await tester.runAsync(() async {
        final picture = source.endRecording();
        final image = await picture.toImage(1024, 945);
        final output = ui.PictureRecorder();
        final (pos, tex, idx) = warp.mesh(cols: 64, rows: 64);
        final mesh = ui.Vertices(ui.VertexMode.triangles, pos, textureCoordinates: tex, indices: idx);
        final shader = ui.ImageShader(image, ui.TileMode.decal, ui.TileMode.decal, Matrix4.identity().storage);
        ui.Canvas(output).drawVertices(mesh, ui.BlendMode.srcOver, ui.Paint()..shader = shader);
        final result = output.endRecording();
        final raster = await result.toImage(1024, 945);
        final bytes = await raster.toByteData();
        raster.dispose();
        result.dispose();
        mesh.dispose();
        shader.dispose();
        image.dispose();
        picture.dispose();
        return bytes!.buffer.asUint8List();
      });
      var mismatch = 0;
      var width = 0;
      var height = 0;
      for (var y = 0; y < 945; y += 4) {
        for (var x = 0; x < 1024; x++) {
          final i = (1024 * y + x) * 4;
          final actual = pixels![i + 3] < 128
              ? 0
              : pixels[i + 2] > 127
              ? 1
              : 2;
          if (actual == 2 && y == 472) width++;
          if (actual == 2 && x == lens[0].round()) height += 4;
          // NativeCompositor.kt with identity pose delta, at pixel centres.
          final dx = x + 0.5 - lens[0], dy = y + 0.5 - lens[1];
          final r = (dx * dx + dy * dy) / (lens[2] * lens[2]);
          final scale = lens[3] * (1 + lens[4] * r + lens[5] * r * r);
          final sx = lens[0] + dx * scale, sy = lens[1] + dy * scale;
          final masked = x + 0.5 < lens[6] || x + 0.5 > lens[8] || sx < 0 || sx > 1024 || sy < 0 || sy > 945;
          final u = (sx - cam[0]) / cam[2], v = (sy - cam[1]) / cam[3];
          final expected = masked
              ? 0
              : u >= 0 && u <= 1 && v >= 0 && v <= 1
              ? 2
              : 1;
          if (actual != expected) mismatch++;
        }
      }
      // ignore: avoid_print
      print('left=$left grid=${width}x$height mismatches=$mismatch/242688');
      expect(mismatch, lessThan(1200));
      expect(width, closeTo(693, 3));
      expect(height, closeTo(417, 5));
    }
  });
}
