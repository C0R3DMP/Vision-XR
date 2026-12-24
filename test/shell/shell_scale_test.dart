import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/viewer_settings.dart';
import 'package:orion_vision/shell/app_specs.dart';
import 'package:orion_vision/core/apps.dart';
import 'package:orion_vision/shell/presentation.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('viewer'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<ViewerSettings> load(Map<String, Object> json) async {
    File('${dir.path}/viewer.json').writeAsStringSync(jsonEncode({...ViewerProfile.g05.toJson(), ...json}));
    final v = ViewerSettings(dir);
    await v.load();
    return v;
  }

  test('controls and HUD are 1.35 times the e9b9e51 size in degrees (2026-11-17)', () {
    expect(ShellScale.uiDegPerPt, closeTo(0.06075, 1e-12));
    expect(ShellScale.hudDegPerPt, closeTo(0.1063125, 1e-12));
    expect(44 * ShellScale.uiDegPerPt, closeTo(2.673, 1e-9));
  });

  test('a viewer.json holding the previous default (0.045, 0.07875) gets the new size', () async {
    final v = await load({'uiDegPerPt': 0.045, 'hudDegPerPt': 0.07875});
    expect(ShellScale.uiOf(v), ShellScale.uiDegPerPt);
    expect(ShellScale.hudOf(v), ShellScale.hudDegPerPt);
  });

  test('a viewer.json written before the change (the old default saved) gets the new size', () async {
    final v = await load({'uiDegPerPt': 0.04, 'hudDegPerPt': 0.07});
    expect(ShellScale.uiOf(v), ShellScale.uiDegPerPt);
    expect(ShellScale.hudOf(v), ShellScale.hudDegPerPt);
  });

  test('a size the wearer chose in Headset fit stays their override', () async {
    final v = await load({'uiDegPerPt': 0.052, 'hudDegPerPt': 0.09});
    expect(ShellScale.uiOf(v), 0.052);
    expect(ShellScale.hudOf(v), 0.09);
    v.reset();
    expect(ShellScale.uiOf(v), ShellScale.uiDegPerPt, reason: 'reset returns to the new default');
  });

  test('web windows keep their size; system windows are 1.35 times larger in metres', () {
    expect(specForApp(AppCatalog.instagram).widthM, closeTo(0.5625, 1e-9));
    expect(specForUrl('https://example.com').widthM, closeTo(1.0125, 1e-9));
    expect(specForApp(AppCatalog.notes).widthM, closeTo(0.5625 * 1.35, 1e-9));
    expect(ShellScale.systemWindowM(0.75), closeTo(0.84375 * 1.35, 1e-9), reason: 'Settings');
    expect(ShellScale.barScaleFor(false), 1.35, reason: 'the bar of a web window');
    expect(ShellScale.barScaleFor(true), 1.0, reason: 'a system window is larger already');
  });
}
