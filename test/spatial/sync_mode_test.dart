import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/spatial_settings.dart';

/// sync=warp is the default: a spatial.json
/// written before it holds the old default 'sync': 'frame', which must not
/// switch the warp off; an explicit choice over adb still holds.
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('spatial'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<SpatialSettings> load(Map<String, Object> j) async {
    File('${dir.path}/spatial.json').writeAsStringSync(jsonEncode(j));
    final s = SpatialSettings(dir);
    await s.load();
    return s;
  }

  test('an old file with the old default keeps the warp', () async {
    final s = await load({'arcore': true, 'sync': 'frame'});
    expect(s.warp, isTrue);
  });

  test('an old file with smooth keeps smooth; the new key wins', () async {
    expect((await load({'sync': 'smooth'})).warp, isFalse);
    final f = await load({'sync': 'smooth', 'syncMode': 'frame'});
    expect(f.warp, isFalse);
    expect(f.syncToFrame, isTrue);
  });

  test('a choice saved now comes back', () async {
    final s = SpatialSettings(dir)..set('sync', 'frame');
    await s.save();
    final back = SpatialSettings(dir);
    await back.load();
    expect(back.warp, isFalse);
    expect(back.syncToFrame, isTrue);
  });
}
