import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/camera_geometry.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/shell/hand_mask.dart';

ArCameraConfig _c(int i, int iw, int ih, int tw, int th, {int fmin = 30, int fmax = 30, bool depth = false}) =>
    ArCameraConfig(index: i, imageW: iw, imageH: ih, textureW: tw, textureH: th, fpsMin: fmin, fpsMax: fmax, depth: depth);

void main() {
  group('the ARCore config', () {
    // A list like a flagship's: 640 x 480 CPU images with 640 x 480,
    // 1280 x 720 and 1920 x 1080 textures, 30 and 60 fps, one with depth.
    final typical = [
      _c(0, 640, 480, 640, 480),
      _c(1, 640, 480, 1280, 720),
      _c(2, 640, 480, 1920, 1080),
      _c(3, 640, 480, 1920, 1080, fmin: 60, fmax: 60),
      _c(4, 640, 480, 1920, 1080, depth: true),
    ];

    test("the S22 Ultra's list (session 54afcfc2): the 640 x 480 CPU image, not 1280 x 720 (ARCore tracks from it)", () {
      final s22 = [_c(0, 640, 480, 1920, 1080), _c(1, 1280, 720, 1920, 1080), _c(2, 1920, 1080, 1920, 1080)];
      expect(chooseArConfig(s22)!.index, 0);
      // The earlier rule (the CPU image's shape first) picked 1280 x 720.
      expect(chooseArConfig(s22, smallCpuImage: false)!.index, 1);
    });

    test('the sharpest 30 fps texture without the depth sensor', () {
      expect(chooseArConfig(typical)!.index, 2);
    });

    test('a 4:3 texture of good size wins over a sharper 16:9: same picture as the hands, more vertical view', () {
      final list = [...typical, _c(5, 640, 480, 1440, 1080)];
      expect(chooseArConfig(list)!.index, 5);
      // But not a small one: 640 x 480 is too soft for the eye.
      expect(chooseArConfig(typical, aspect: 'auto')!.textureW, 1920);
    });

    test('the switches: the shape and the widest stream', () {
      final list = [...typical, _c(5, 640, 480, 1440, 1080)];
      expect(chooseArConfig(list, aspect: '16:9')!.index, 2);
      expect(chooseArConfig(list, aspect: '4:3')!.index, 5);
      expect(chooseArConfig(typical, maxWidth: 1280)!.index, 1);
    });

    test('a range that holds 30 fps counts; nothing at 30 fps gives null', () {
      expect(chooseArConfig([_c(0, 640, 480, 1920, 1080, fmin: 15, fmax: 30)])!.index, 0);
      expect(chooseArConfig([_c(0, 640, 480, 1920, 1080, fmin: 60, fmax: 60)]), isNull);
    });

    test('a fixed 30 fps before a range up to 60, and the CPU image nearest the width asked', () {
      final list = [_c(0, 640, 480, 1920, 1080, fmin: 30, fmax: 60), _c(1, 1280, 960, 1920, 1080), _c(2, 640, 480, 1920, 1080)];
      expect(chooseArConfig(list)!.index, 2);
      expect(chooseArConfig(list, cpuWidth: 1280)!.index, 1);
    });

    test('avoid extra depth or a faster sensor range after coverage and stream size qualify', () {
      final list = [
        _c(0, 640, 480, 1920, 1080, fmax: 60),
        _c(1, 640, 480, 1920, 1080, depth: true),
        _c(2, 640, 480, 1280, 720),
      ];
      expect(chooseArConfig(list)!.index, 2);
      // The hotter mode remains available if it is the only usable choice.
      expect(chooseArConfig([list.first])!.index, 0);
    });

    test('configs parse from the module', () {
      final c = ArCameraConfig.fromMap({'index': 3, 'imageW': 640, 'imageH': 480, 'textureW': 1920, 'textureH': 1080, 'fpsMin': 30, 'fpsMax': 30, 'cameraId': '0'})!;
      expect(c.toString(), '#3 texture 1920x1080 image 640x480 30-30 fps');
      expect(ArCameraConfig.fromMap({'index': 0}), isNull);
    });
  });

  group('hand points onto the passthrough', () {
    // One sensor, two pictures: the hands' 640 x 480 (4:3) and the
    // passthrough's 1920 x 1080 (16:9, the middle of the sensor's height).
    const image = CameraIntrinsics(fx: 500, fy: 500, cx: 320, cy: 240, width: 640, height: 480);
    const view = CameraIntrinsics(fx: 1500, fy: 1500, cx: 960, cy: 540, width: 1920, height: 1080);

    test('the centre stays the centre; the 4:3 image sees more above and below', () {
      final g = HandInputGeometry.identity(640, 480);
      final (x, y, _) = modelToView(0.5, 0.5, 0, g, image, view);
      expect(x, closeTo(0.5, 1e-12));
      expect(y, closeTo(0.5, 1e-12));
      // The hands' image's top edge is above the passthrough's.
      final (_, top, _) = modelToView(0.5, 0, 0, g, image, view);
      expect(top, lessThan(0));
      expect(top, closeTo((540 - 240 * 3) / 1080, 1e-12));
      // Left and right edges agree (same horizontal field).
      final (left, _, _) = modelToView(0, 0.5, 0, g, image, view);
      expect(left, closeTo(0, 1e-12));
    });

    test('the padded input maps back to the camera picture', () {
      final g = HandInputGeometry.padded(640, 480, 0.25);
      expect(g.modelW, 960);
      expect(g.modelH, 720);
      // The camera picture's corner in the padded input.
      final corner = Offset(g.padL / g.modelW, g.padT / g.modelH);
      final (x, y, _) = modelToView(corner.dx, corner.dy, 0, g, image, image);
      expect(x, closeTo(0, 1e-12));
      expect(y, closeTo(0, 1e-12));
      // A point in the black border is outside the picture.
      final (bx, _, _) = modelToView(0.05, 0.5, 0, g, image, image);
      expect(bx, lessThan(0));
      // Capped in size: the same map.
      final small = HandInputGeometry.padded(640, 480, 0.25, maxSide: 480);
      expect(small.modelW, 480);
      final c2 = Offset((small.padL + 320 * small.scale) / small.modelW, (small.padT + 240 * small.scale) / small.modelH);
      final (cx, cy, _) = modelToView(c2.dx, c2.dy, 0, small, image, image);
      expect(cx, closeTo(0.5, 1e-9));
      expect(cy, closeTo(0.5, 1e-9));
    });

    test('a hand of 21 points comes onto the view with its depth scale', () {
      final g = HandInputGeometry.padded(640, 480, 0.25);
      Offset toModel(Offset img) => Offset((img.dx * 640 + g.padL) / g.modelW, (img.dy * 480 + g.padT) / g.modelH);
      final pts = [for (var i = 0; i < 21; i++) toModel(Offset(0.3 + i * 0.01, 0.4 + i * 0.005))];
      final raw = RawHand(label: 'Right', score: 0.9, image: pts, imageZ: List.filled(21, 0.01));
      final f = HandFrame(hands: [raw], tMs: 1, width: g.modelW, height: g.modelH);
      final out = frameToView(f, g, image, view);
      expect(out.width, 1920);
      expect(out.height, 1080);
      expect(out.intrinsics, view);
      final p = out.hands.single.image.first;
      // 0.3 of the 640 image = 192 px, 128 px left of centre = 0.256 tan, 384 px in the view.
      expect(p.dx, closeTo((960 - 384) / 1920, 1e-9));
      // z: 0.01 of the 960 px input = 9.6 px of input = 9.6 image px, x3 in the view, over 1920.
      expect(out.hands.single.imageZ.first, closeTo(9.6 * 3 / 1920, 1e-9));
      // The picture the model saw reaches above and below the passthrough:
      // a hand there still counts as seen (the tracker's quality gate).
      expect(out.seen.left, closeTo(0, 1e-9));
      expect(out.seen.right, closeTo(1, 1e-9));
      expect(out.seen.top, closeTo((540 - 720) / 1080, 1e-9));
      expect(out.seen.bottom, closeTo((540 + 720) / 1080, 1e-9));
    });

    test('CameraX frames without a view or padding pass through untouched', () {
      final f = HandFrame(hands: const [], tMs: 1, width: 640, height: 360);
      expect(identical(frameToView(f, null, null, null), f), isTrue);
    });

    test('the segmentation box follows the same map', () {
      final g = HandInputGeometry.padded(640, 480, 0.25);
      final e = <String, dynamic>{
        'input': g.toJson(),
        'intrinsics': {...image.toJson(), 'view': view.toJson()},
      };
      final box = Rect.fromLTRB(g.padL / g.modelW, g.padT / g.modelH, (g.padL + 640) / g.modelW, (g.padT + 480) / g.modelH);
      final out = maskBoxToView(box, e);
      expect(out.left, closeTo(0, 1e-9));
      expect(out.right, closeTo(1, 1e-9));
      expect(out.top, closeTo((540 - 720) / 1080, 1e-9));
      expect(maskBoxToView(box, const {}), box);
    });
  });
}
