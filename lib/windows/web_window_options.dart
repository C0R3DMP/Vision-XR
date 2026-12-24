import 'package:flutter/services.dart';

import '../core/window_manager.dart';

/// What a web window needs besides its spec: the user agent, the page's
/// colour scheme, a script for its pages, the distance it opens at, and the
/// texture it renders into. Attached to the spec object by the shell
/// ([attach]), read by the window manager when it creates the window.
class WebWindowOptions {
  const WebWindowOptions({this.userAgent, this.darkPages, this.pageScript, this.distanceM, this.raiseRad = 0, this.bigScreen = false});

  /// How far above the gaze the window opens, radians (the big screen sits
  /// a little high, so its ornament stays clear of the head-locked toolbar).
  final double raiseRad;

  /// The big 16:9 video screen: the shell gives it its playback ornament.
  final bool bigScreen;

  /// Null keeps the mobile Chrome agent; [desktop] asks for the desktop site.
  final String? userAgent;

  /// Ask pages for their dark scheme (prefers-color-scheme) and darken the
  /// ones without one. Null: the shell's comfort setting decides.
  final bool? darkPages;

  /// JavaScript run at the start of every page of this window.
  final String? pageScript;

  /// The distance the window opens at (1.2 m when null).
  final double? distanceM;

  /// A desktop Chrome on Windows: sites serve their desktop layout.
  static const String desktop =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static final Expando<WebWindowOptions> _of = Expando<WebWindowOptions>('web window options');

  static WebWindowOptions? of(WindowSpec spec) => _of[spec];

  /// Attaches [options] to [spec] and returns the spec.
  static WindowSpec attach(WindowSpec spec, WebWindowOptions options) {
    _of[spec] = options;
    return spec;
  }

  WebWindowOptions copyWith({bool? darkPages}) =>
      WebWindowOptions(userAgent: userAgent, darkPages: darkPages ?? this.darkPages, pageScript: pageScript, distanceM: distanceM, raiseRad: raiseRad, bigScreen: bigScreen);
}

/// The texture a web window renders into and its density (dpi 160 is one
/// device px per CSS px).
typedef WebResolution = ({Size texture, int dpi});

/// The 'create' call of the web channel with the options the contract's
/// WebChannel does not carry. Same channel, same reply.
abstract final class WebWindowChannel {
  static const _m = MethodChannel('orion/web');

  static Future<int> create(
    String id, {
    required int generation,
    required int width,
    required int height,
    required int dpi,
    String? url,
    WebWindowOptions? options,
  }) async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('create', {
      'id': id,
      'generation': generation,
      'width': width,
      'height': height,
      'dpi': dpi,
      'url': url,
      if (options?.userAgent != null) 'userAgent': options!.userAgent,
      if (options?.darkPages != null) 'dark': options!.darkPages,
      if (options?.pageScript != null) 'pageScript': options!.pageScript,
    });
    return (r!['textureId'] as num).toInt();
  }
}
