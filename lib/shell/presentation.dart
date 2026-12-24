import '../core/viewer.dart';
import '../core/viewer_settings.dart';

/// How large the shell draws its windows and head-locked controls.
///
/// My note after the true-scale build (2026-11-16): "the HUD is now
/// a little too small; make it 10 to 15 percent bigger. Not only the HUD, the
/// windows as well". Everything here is 12.5 percent larger than the
/// true-scale defaults, still in true-scale units: windows are larger in
/// metres at the same distance, the head-locked controls are larger in
/// degrees per point.
///
/// My note of 2026-11-17: the head-locked HUD and all its controls,
/// the window bars' dots and grab handles, and the system's own windows
/// (Settings, the Home View, the keyboard, the recording panel) 35 percent
/// bigger than build e9b9e51; web pages keep their size.
abstract final class ShellScale {
  /// The step over the true-scale defaults (the web windows' size).
  static const double factor = 1.125;

  /// The system's own windows and the window bars, over [factor]
  /// (2026-11-17).
  static const double systemFactor = 1.35;

  /// The factor in use for windows opened from now on and for the bars
  /// (`viewer:set systemScale=1` returns to the e9b9e51 sizes; the controls
  /// have Headset fit's own slider).
  static double systemScale = systemFactor;

  /// The head-locked controls (top bar, toolbar, voice capsule, recording
  /// dot and save panel): 0.06075 degrees per point (0.045 x 1.35), so a
  /// 44 pt button is 2.67 degrees and the 340 pt toolbar 20.7 degrees.
  static const double uiDegPerPt = kUiDegPerPt * factor * systemFactor;

  /// The debug HUD: 0.1063 degrees per point (0.07875 x 1.35; its 150 pt
  /// column is 15.9 degrees).
  static const double hudDegPerPt = kHudDegPerPt * factor * systemFactor;

  /// The controls' sizes of build e9b9e51 (0.045, 0.07875): a viewer.json
  /// holding them was written by that build's slider default, not by the
  /// wearer, and reads as "not set" like the older 0.04.
  static const double _previousUi = kUiDegPerPt * factor;
  static const double _previousHud = kHudDegPerPt * factor;

  /// A web (or native) window's default width in metres, from the
  /// true-scale width.
  static double windowM(double trueScaleM) => trueScaleM * factor;

  /// A system window's (Settings, Home, Notes, the assistant panel ...)
  /// default width in metres: 1.35 times [windowM].
  static double systemWindowM(double trueScaleM) => trueScaleM * factor * systemScale;

  /// The window bar's scale (the pill, the close dot, the pin, the resize
  /// corner) inside a window of [kind]: a system window is already 1.35
  /// times larger in metres, so its bar is too; a web or native window keeps
  /// its size and its bar is drawn 1.35 times larger.
  static double barScaleFor(bool systemWindow) => systemWindow ? 1.0 : systemScale;

  /// The controls' size in use. The Headset fit slider stays the wearer's
  /// override: a value saved in viewer.json wins, except the old default
  /// itself (0.04), which every viewer.json written before this change holds
  /// because the file always stores the field; that one reads as "not set"
  /// and gets the new default. Reset in Headset fit returns to it too.
  static double uiOf(ViewerSettings v) => resolveUi(v.uiDegPerPt);
  static double hudOf(ViewerSettings v) => resolveHud(v.hudDegPerPt);

  static double resolveUi(double saved) => _isDefault(saved, kUiDegPerPt, _previousUi) ? uiDegPerPt : saved;
  static double resolveHud(double saved) => _isDefault(saved, kHudDegPerPt, _previousHud) ? hudDegPerPt : saved;

  static bool _isDefault(double saved, double a, double b) => (saved - a).abs() < 1e-9 || (saved - b).abs() < 1e-9;
}
