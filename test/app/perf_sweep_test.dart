import 'dart:ui' show FrameTiming;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/perf_governor.dart';
import 'package:orion_vision/app/perf_sweep.dart';

/// The frame attribution switches and figures.
FrameTiming _f(int vsyncUs, {double buildMs = 4, double waitMs = 0.2, double rasterMs = 8}) {
  final b0 = vsyncUs + 500;
  final b1 = b0 + (buildMs * 1000).round();
  final r0 = b1 + (waitMs * 1000).round();
  final r1 = r0 + (rasterMs * 1000).round();
  return FrameTiming(vsyncStart: vsyncUs, buildStart: b0, buildFinish: b1, rasterStart: r0, rasterFinish: r1, rasterFinishWallTime: r1);
}

void main() {
  tearDown(PerfOverrides.reset);

  test('frame intervals, missed vsyncs and the raster wait', () {
    // 60 frames: every fourth one skips a vsync (33.3 ms), the rest 16.7 ms.
    final frames = <FrameTiming>[];
    var t = 0;
    for (var i = 0; i < 60; i++) {
      t += i % 4 == 3 ? 33333 : 16667;
      frames.add(_f(t, waitMs: i.isEven ? 6 : 1));
    }
    final w = FrameWindow.of(frames, 16.7);
    expect(w.i50, closeTo(16.7, 0.1));
    expect(w.i90, closeTo(33.3, 0.1));
    expect(w.missShare, closeTo(15 / 59, 0.02));
    expect(w.wait50, anyOf(closeTo(1, 0.05), closeTo(6, 0.05)));
    expect(w.wait90, closeTo(6, 0.05));
    final j = w.toJson();
    expect(j.keys, containsAll(['i50', 'i90', 'miss', 'wait50', 'wait90']));
    // About 45 fps: three of four vsyncs.
    expect(w.fps, closeTo(48, 1.5));
  });

  test('the switches: set, shown windows, reset', () {
    expect(PerfOverrides.set('eyeScale', '0.5'), isTrue);
    expect(PerfOverrides.eyeScale, 0.5);
    expect(PerfOverrides.set('passthrough', 'off'), isTrue);
    expect(PerfOverrides.passthrough, isFalse);
    expect(PerfOverrides.set('lensPass', 'false'), isTrue);
    expect(PerfOverrides.lensPass, isFalse);
    expect(PerfOverrides.set('oneEye', 'on'), isTrue);
    expect(PerfOverrides.oneEye, isTrue);
    expect(PerfOverrides.set('onlyWindows', 'home, sweep-web'), isTrue);
    expect(PerfOverrides.shows('home'), isTrue);
    expect(PerfOverrides.shows('settings'), isFalse);
    expect(PerfOverrides.set('nothing', '1'), isFalse);
    final before = PerfOverrides.changed.value;
    PerfOverrides.reset();
    expect(PerfOverrides.changed.value, greaterThan(before));
    expect(PerfOverrides.shows('settings'), isTrue);
    expect(PerfOverrides.eyeScale, 1.0);
    expect(PerfOverrides.passthrough && PerfOverrides.lensPass && !PerfOverrides.oneEye, isTrue);
  });

  test('the animated sweep page is a data URL that survives encoding', () {
    final url = PerfSweep.animatedPage();
    expect(url, startsWith('data:text/html'));
    expect(Uri.decodeComponent(url.substring(url.indexOf(',') + 1)), contains('requestAnimationFrame'));
    expect(PerfSweep.staticPage, isNot(contains(' ')));
  });
}
