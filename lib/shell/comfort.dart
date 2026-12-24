import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:orion_glass/orion_glass.dart';

/// Comfort in the headset: how bright the windows are against the room and
/// how text is set. My note after the true-scale build: "it is
/// slightly blinding my eyes; it takes me a little time to realise things".
///
/// * [brightness] (0.6 to 1, default 0.85) caps every white the shell draws:
///   glass text, the selected white, the bar's hover white, the keys, and
///   the web pages (drawn under a black veil of 1 - brightness). No fill is
///   pure white below 1.
/// * [darkPages] (default on) asks web pages for their dark scheme and lets
///   the WebView darken the ones without one (Kotlin, `dark`).
/// * [legibleText] (default on) sets the kit's text in Inter's Text optical
///   size (opsz 20, wider and more open letters than the Display design)
///   with a little more weight (+40), for text drawn at a few px.
///
/// Saved as comfort.json beside the other settings; over adb:
/// `comfort:set brightness=0.8`, `comfort:set darkPages=off`,
/// `comfort:set legibleText=on`, `comfort:reset`.
class ComfortSettings extends ChangeNotifier {
  ComfortSettings(this.dir);

  final Directory? dir;

  static const double defaultBrightness = 0.85;
  static const double minBrightness = 0.6;

  double brightness = defaultBrightness;
  bool darkPages = true;
  bool legibleText = true;

  /// Web textures matched to their size on screen (RenderQuality). Off
  /// renders every web window at its spec's own texture, as before, for a
  /// side-by-side check on the phone: `comfort:set matchTextures=off`
  /// (applies to windows opened after the change).
  bool matchTextures = true;

  /// Inter's optical size and the weight added when [legibleText] is on.
  static const double legibleOptical = 20;
  static const double legibleWeightBoost = 40;

  File? get file => dir == null ? null : File('${dir!.path}/comfort.json');

  Map<String, Object> toJson() =>
      {'brightness': brightness, 'darkPages': darkPages, 'legibleText': legibleText, 'matchTextures': matchTextures};

  void apply(Map<String, dynamic> j) {
    brightness = ((j['brightness'] as num?)?.toDouble() ?? brightness).clamp(minBrightness, 1.0).toDouble();
    darkPages = j['darkPages'] as bool? ?? darkPages;
    legibleText = j['legibleText'] as bool? ?? legibleText;
    matchTextures = j['matchTextures'] as bool? ?? matchTextures;
  }

  Future<void> load() async {
    final f = file;
    try {
      if (f != null && await f.exists()) apply(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> save() async {
    final f = file;
    if (f == null) return;
    try {
      await f.parent.create(recursive: true);
      await f.writeAsString(const JsonEncoder.withIndent('  ').convert(toJson()));
    } catch (_) {}
  }

  /// One setting from text (adb). False when not understood.
  bool set(String key, String value) {
    bool on() => value == 'on' || value == 'true' || value == '1';
    switch (key) {
      case 'brightness':
        final v = double.tryParse(value);
        if (v == null) return false;
        brightness = (v > 1 ? v / 100 : v).clamp(minBrightness, 1.0).toDouble();
      case 'darkPages':
        darkPages = on();
      case 'legibleText':
        legibleText = on();
      case 'matchTextures':
        matchTextures = on();
      default:
        return false;
    }
    _theme = null;
    notifyListeners();
    return true;
  }

  void reset() {
    brightness = defaultBrightness;
    darkPages = true;
    legibleText = true;
    matchTextures = true;
    _theme = null;
    notifyListeners();
  }

  /// Tells the listeners a value changed (the Settings rows).
  void changed() {
    _theme = null;
    notifyListeners();
  }

  /// The cap on the whites: brightness 1 draws the kit as it is; the
  /// default 0.85 draws text at about 91 percent white and the selected
  /// white at 80 percent.
  double get whiteCap => whiteCapFor(brightness);

  static double whiteCapFor(double brightness) => 0.4 + 0.6 * brightness;

  /// The black veil over web pages: 1 - brightness.
  double get pageVeil => 1 - brightness;

  /// The glass theme with the comfort applied. Cached; equal settings give
  /// the same instance, so nothing repaints when nothing changed.
  GlassThemeData get theme => _theme ??= themeFor(brightness: brightness, legibleText: legibleText);
  GlassThemeData? _theme;

  static GlassThemeData themeFor({required double brightness, required bool legibleText}) {
    final base = GlassThemeData.dark();
    final cap = whiteCapFor(brightness);
    final palette = cap >= 0.999 ? base.palette : base.palette.map((c) => capWhite(c, cap));
    return base.copyWith(
      palette: palette,
      textOpticalSize: legibleText ? legibleOptical : GlassTypography.opticalSize,
      textWeightBoost: legibleText ? legibleWeightBoost : 0,
    );
  }

  /// A white token (any alpha) with its alpha times [cap]; other colours as
  /// they are. Opaque white text at the default becomes 91 percent.
  static Color capWhite(Color c, double cap) {
    final white = c.r >= 0.99 && c.g >= 0.99 && c.b >= 0.99;
    if (!white) return c;
    return c.withValues(alpha: (c.a * cap).clamp(0.0, 1.0));
  }

  @override
  String toString() =>
      'brightness ${(brightness * 100).round()}%, white cap ${(whiteCap * 100).round()}%, dark pages ${darkPages ? 'on' : 'off'}, legible text ${legibleText ? 'on' : 'off'}, matched textures ${matchTextures ? 'on' : 'off'}';
}

/// Brings a web window's content in softly: the page fades up from the
/// room over [duration] when it first has pixels, instead of a bright panel
/// appearing at once; then it is held under the comfort veil.
class SoftPage extends StatelessWidget {
  const SoftPage({super.key, required this.child, required this.shown, this.veil = 0, this.duration = const Duration(milliseconds: 450), this.fadeKey});

  /// The page's identity (its texture id). A page fades up once: when its
  /// widget is built again (a window opening or closing before it in the
  /// list, a snapshot switch, the window behind the eye and back) it does
  /// not go black and fade again, which read as the window flickering open
  /// twice (2026-11-18).
  final Object? fadeKey;

  static final Set<Object> _faded = <Object>{};

  /// Whether [key]'s page has faded in already (tests).
  static bool hasFaded(Object key) => _faded.contains(key);

  final Widget child;

  /// The page has its first pixels (the window is ready and not loading).
  final bool shown;

  /// Black over the page, 0..0.4 (1 - the comfort brightness).
  final double veil;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final key = fadeKey;
    final seen = key != null && shown && _faded.contains(key);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: seen ? 1 : 0, end: shown ? 1 : 0),
      duration: duration,
      curve: Curves.easeOutCubic,
      child: child,
      onEnd: () {
        if (key != null && shown) {
          _faded.add(key);
          if (_faded.length > 256) _faded.remove(_faded.first);
        }
      },
      builder: (context, t, child) {
        // Fading the page in is a veil that thins: one rect over the
        // texture, no layer, so it costs nothing per frame once settled.
        final cover = 1 - t * (1 - veil);
        return Stack(
          fit: StackFit.passthrough,
          children: [
            child!,
            if (cover > 0.004) Positioned.fill(child: IgnorePointer(child: ColoredBox(color: Color.fromRGBO(0, 0, 0, cover)))),
          ],
        );
      },
    );
  }
}
