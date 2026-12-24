import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/settings.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/viewer_settings.dart';
import 'package:orion_vision/shell/headset_fit.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/shell/settings_panel.dart';

void main() {
  Map<String, String?> rows(double fov, {bool stereo = true, bool fill = false, bool native = false}) {
    final scene = SceneGeometry(
      eyeSize: Size(stereo ? 400 : 800, 360),
      viewer: ViewerProfile.g05,
      screen: const ScreenGeometry(sizeLogical: Size(800, 360), pixelRatio: 3, xdpi: 410),
      stereo: stereo,
      cameraAspect: 16 / 9,
      cameraHfovDeg: fov,
      fillPassthrough: fill,
    );
    final cards = HeadsetFit.cards(
      SettingsRows(ShellSettings(Directory.current), () {}),
      ViewerSettings(Directory.current),
      () => scene,
      nativeCamera: native,
    );
    return {for (final row in (cards.last as GlassListCard).rows.whereType<GlassListRow>()) row.label: row.detail};
  }

  test('Headset fit separates camera gaps from fixed lens crop in both eyes', () {
    final narrow = rows(60);
    final wide = rows(120);
    expect(narrow['Now'], contains('camera 60.0° H, viewer 80.0° H'));
    expect(rows(60, fill: true), narrow);
    for (final side in ['Left', 'Right']) {
      final key = '$side eye estimate';
      final a = RegExp(r'\d+%').allMatches(narrow[key]!).map((m) => m[0]).toList();
      final b = RegExp(r'\d+%').allMatches(wide[key]!).map((m) => m[0]).toList();
      expect(a[1], isNot('0%'));
      expect(b[1], a[1]);
      expect(a[2], isNot('0%'));
      expect(b[2], '0%');
    }
  });

  test('native estimate credits real rays beyond the finite UI crop', () {
    final legacy = rows(120);
    final native = rows(120,native:true);
    for (final side in ['Left','Right']) {
      final key = '$side eye estimate';
      final a=RegExp(r'\d+%').allMatches(legacy[key]!).map((m)=>int.parse(m[0]!.replaceAll('%',''))).toList();
      final b=RegExp(r'\d+%').allMatches(native[key]!).map((m)=>int.parse(m[0]!.replaceAll('%',''))).toList();
      expect(native[key],contains('Old UI crop recovered'));
      expect(b[0],greaterThan(a[0]));
      expect(b[1],lessThan(a[1]));
      expect(b[3],greaterThan(0));
      // Some formerly UI-clipped rays are also outside the actual camera.
      // They remain honest source gaps, not recovered pixels.
      expect(b[2],greaterThan(a[2]));
      expect((b[0]-a[0]-b[3]).abs(),lessThanOrEqualTo(1));
    }
  });

  test('Phone view omits both eye estimates', () {
    expect(rows(75, stereo: false).keys.where((k) => k.endsWith('eye estimate')), isEmpty);
  });
}
