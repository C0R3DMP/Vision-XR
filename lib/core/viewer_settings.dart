import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'viewer.dart';

/// The headset fit: the viewer profile in use and how the eyes are drawn,
/// stored as viewer.json in the app's external files dir and changed live
/// from the Headset fit page or over adb:
///
///     adb shell am broadcast -a dev.orion.vision.COMMAND --es text "viewer:set fovHalfDeg=42"
///
/// Verbs: `set <key>=<value>` (the profile's JSON names in metres and
/// degrees, plus `ipdMm`, `visibleMm`, `lensMm`, `fovDeg` for the full
/// angle, `preset`, `lens` on/off, `uiDegPerPt`, `hudDegPerPt`), `save`,
/// `reset` (the preset's figures), `stats`.
class ViewerSettings extends ChangeNotifier {
  ViewerSettings(this.dir);

  final Directory dir;

  ViewerProfile profile = ViewerProfile.g05;

  /// The barrel pre-distortion pass. Off draws linear at the axis's scale
  /// (the fallback if the shader misbehaves on a phone).
  bool lensCorrection = true;
  double uiDegPerPt = kUiDegPerPt;
  double hudDegPerPt = kHudDegPerPt;

  File get file => File('${dir.path}/viewer.json');

  Map<String, Object> toJson() => {
        ...profile.toJson(),
        'lensCorrection': lensCorrection,
        'uiDegPerPt': uiDegPerPt,
        'hudDegPerPt': hudDegPerPt,
      };

  void apply(Map<String, dynamic> j) {
    profile = ViewerProfile.fromJson(j);
    lensCorrection = j['lensCorrection'] as bool? ?? lensCorrection;
    uiDegPerPt = ((j['uiDegPerPt'] as num?)?.toDouble() ?? uiDegPerPt).clamp(0.01, 0.2).toDouble();
    hudDegPerPt = ((j['hudDegPerPt'] as num?)?.toDouble() ?? hudDegPerPt).clamp(0.01, 0.3).toDouble();
  }

  Future<void> load() async {
    try {
      if (await file.exists()) apply(jsonDecode(await file.readAsString()) as Map<String, dynamic>);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> save() async {
    try {
      await dir.create(recursive: true);
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(toJson()));
    } catch (_) {}
  }

  /// Tells the scene a value changed without writing the file.
  void changed() => notifyListeners();

  /// Replaces the profile (the fit page's sliders) and tells the scene.
  void update(ViewerProfile p) {
    if (p == profile) return;
    profile = p;
    notifyListeners();
  }

  /// One setting from text (adb). Returns false when the key or value is not
  /// understood.
  bool set(String key, String value) {
    final v = double.tryParse(value);
    switch (key) {
      case 'preset':
        final p = ViewerProfile.presets.where((e) => e.name.toLowerCase().contains(value.toLowerCase())).firstOrNull;
        if (p == null) return false;
        profile = p;
      case 'lens':
      case 'lensCorrection':
        lensCorrection = value == 'on' || value == 'true' || value == '1';
      case 'uiDegPerPt':
        if (v == null) return false;
        uiDegPerPt = v.clamp(0.01, 0.2).toDouble();
      case 'hudDegPerPt':
        if (v == null) return false;
        hudDegPerPt = v.clamp(0.01, 0.3).toDouble();
      default:
        if (v == null) return false;
        final (k, x) = switch (key) {
          'ipdMm' => ('interLensM', v / 1000),
          'visibleMm' => ('visibleWidthM', v / 1000),
          'lensMm' => ('screenToLensM', v / 1000),
          'fovDeg' => ('fovHalfDeg', v / 2),
          _ => (key, v),
        };
        final p = profile.withValue(k, x);
        if (p == null) return false;
        profile = p;
    }
    notifyListeners();
    return true;
  }

  /// Back to the preset's own figures.
  void reset() {
    profile = ViewerProfile.preset(profile.name);
    lensCorrection = true;
    uiDegPerPt = kUiDegPerPt;
    hudDegPerPt = kHudDegPerPt;
    notifyListeners();
  }

  @override
  String toString() => '$profile, lens correction ${lensCorrection ? 'on' : 'off'}, ui ${uiDegPerPt.toStringAsFixed(3)} deg/pt, hud ${hudDegPerPt.toStringAsFixed(3)} deg/pt';
}
