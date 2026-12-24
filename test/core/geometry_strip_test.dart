import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/geometry_strip.dart';
import 'package:orion_vision/app/native_compositor.dart';

void main() {
  test('shared six-cell wire fixtures round trip exactly', () {
    final lines = File('test/fixtures/geometry_strip_v2.tsv').readAsLinesSync()
        .where((s) => s.isNotEmpty && !s.startsWith('#'));
    expect(lines.length, 4);
    for (final line in lines) {
      final values = line.split(' ').map((s) => int.parse(s, radix: 16)).toList();
      final encoded = GeometryStrip.encodeV2(values[0], values[1], values[2]);
      expect(encoded, values.sublist(3));
      expect(GeometryStrip.decode(encoded),
          (poseUs: values[0], sequence: values[1], generation: values[2]));
    }
  });

  testWidgets('actual Flutter strip painter writes exact cells', (tester) async {
    final key = GlobalKey();
    for (final generation in <int?>[null, 0x112233445566]) {
      const pose = 0x123456789abc;
      const seq = 0x80004d;
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: RepaintBoundary(
          key: key,
          child: PoseStrip(sensorUs: pose, seq: seq, geometryGeneration: generation),
        )),
      ));
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final expected = generation == null
          ? PoseStrip.codes(pose, seq)
          : GeometryStrip.encodeV2(pose, seq, generation);
      expect(boundary.size, Size(expected.length * 4.0, 4));
      final image = (await tester.runAsync(() => boundary.toImage(pixelRatio: 1)))!;
      final bytes = (await tester.runAsync(() => image.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
      for (var i = 0; i < expected.length; i++) {
        final off = (2 * image.width + i * 4 + 2) * 4;
        final rgb = (bytes.getUint8(off) << 16) |
            (bytes.getUint8(off + 1) << 8) | bytes.getUint8(off + 2);
        expect(rgb, expected[i]);
        expect(bytes.getUint8(off + 3), 255);
      }
      image.dispose();
    }
  });

  test('legacy strip remains four words and extra sampled pixels are ignored', () {
    final v1 = PoseStrip.codes(0, 0x80004d);
    expect(v1.length, 4);
    expect(GeometryStrip.decode(v1), isNull);
    expect(GeometryStrip.decode([...v1, -1, 0x1000000], allowLegacy: true),
        (poseUs: 0, sequence: 0x80004d, generation: null));
  });

  test('invalid V2 wire data cannot fall back to legacy', () {
    final valid = GeometryStrip.encodeV2(1, 0x80004d, 1);
    for (final broken in [
      valid.sublist(0, 4), valid.sublist(0, 5), [...valid, 0],
      [0, ...valid.skip(1)], [valid[0], 0, 0, ...valid.skip(3)],
      [...valid.take(4), 0, 0], [...valid.take(5), -1],
      [...valid.take(5), 0x1000000],
    ]) {
      expect(GeometryStrip.decode(broken, allowLegacy: true), isNull);
    }
    expect(() => GeometryStrip.encodeV2(0, 0, 1), throwsArgumentError);
    expect(() => GeometryStrip.encodeV2(1, 0, 0), throwsArgumentError);
    expect(() => GeometryStrip.encodeV2(1, 0, GeometryStrip.max48 + 1), throwsArgumentError);
    expect(() => GeometryStrip.encodeV2(1, 0x1000000, 1), throwsArgumentError);
  });
}
