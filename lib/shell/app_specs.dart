import 'dart:ui';

import '../browser/browser_page.dart';
import '../core/apps.dart';
import '../core/window_manager.dart';
import '../windows/web_window_options.dart';
import 'notes_panel.dart';
import 'presentation.dart';

/// How a window is shaped for what it shows.
enum WindowLayout {
  /// The app's usual window (reels portrait, pages landscape).
  standard,

  /// The big 16:9 screen, as YouTube looks on Apple Vision Pro: a wide
  /// window farther away, the desktop site, the video filling the window
  /// when it plays.
  wideVideo,

  /// The vertical feed: YouTube Shorts, reels.
  verticalShorts;

  /// The assistant's names (wide_video, vertical_shorts, standard); null
  /// for anything else.
  static WindowLayout? parse(String? s) => switch (s?.trim().toLowerCase()) {
        'wide_video' || 'wide' || 'widevideo' || 'video' => WindowLayout.wideVideo,
        'vertical_shorts' || 'vertical' || 'shorts' || 'verticalshorts' => WindowLayout.verticalShorts,
        'standard' => WindowLayout.standard,
        _ => null,
      };
}

/// The big screen's place and size (my 1.6 to 2 m at 2.5 to 3 m):
/// 1.9 m wide at 2.6 m, 40 degrees across, a TV seen from the sofa.
/// Adjustable like any window (move, closer, farther, resize).
const double kWideVideoWidthM = 1.9;
const double kWideVideoDistanceM = 2.6;

/// The big screen opens 4 degrees above the gaze: its playback ornament
/// then sits clear of the head-locked toolbar (18 degrees down).
const double kWideVideoRaiseRad = 4 * 3.141592653589793 / 180;

/// The big screen's page: 960 x 540 CSS px (the desktop layout at its
/// narrowest comfortable width, so titles stay large in the window). The
/// texture is the ceiling; the shell renders it at its size on screen.
const Size kWideVideoTexture = Size(1920, 1080);
const int kWideVideoDpi = 320;

/// The window ids of YouTube's two shapes: both can be open at once.
const String kYouTubeWideId = 'youtube';
const String kYouTubeShortsId = 'shorts';

/// YouTube's home on the big screen, or its results for [query].
String youtubeUrl({String? query}) => query == null || query.trim().isEmpty
    ? 'https://www.youtube.com/'
    : 'https://www.youtube.com/results?search_query=${Uri.encodeQueryComponent(query.trim())}';

/// Runs at the start of every page of a big-screen window. On a YouTube
/// watch page it lets the player fill the window (the page's header, the
/// suggestions, the comments and the live chat are hidden while a video is
/// open; the player keeps its own controls); everywhere else the page is
/// left as it is. YouTube navigates without reloading, so the page's
/// navigation event and a one-second check keep it in step. Tried on the
/// laptop in Chrome at 1024 x 576 CSS px (a live stream and a video): the
/// video covers the whole viewport.
const String youtubeFillScript = r'''
(function(){
  if (window.__orionFill) return; window.__orionFill = true;
  if (!/(^|\.)youtube\.com$/.test(location.hostname)) return;
  var css = 'html.orion-fill, html.orion-fill body { overflow: hidden !important; }' +
    'html.orion-fill #masthead-container, html.orion-fill ytd-watch-flexy #secondary, html.orion-fill ytd-watch-flexy #below,' +
    'html.orion-fill ytd-live-chat-frame, html.orion-fill tp-yt-app-drawer, html.orion-fill ytd-mini-guide-renderer { display: none !important; }' +
    'html.orion-fill #movie_player { position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100vh !important;' +
    ' z-index: 2147483000 !important; background: #000 !important; }';
  var was = null;
  function apply(){
    var root = document.documentElement; if (!root) return;
    if (!document.getElementById('orion-fill-style')) {
      var s = document.createElement('style'); s.id = 'orion-fill-style'; s.textContent = css;
      (document.head || root).appendChild(s);
    }
    var on = location.pathname === '/watch';
    if (on !== was) {
      root.classList.toggle('orion-fill', on); was = on;
      window.dispatchEvent(new Event('resize'));
    }
  }
  document.addEventListener('yt-navigate-finish', apply);
  window.addEventListener('popstate', apply);
  document.addEventListener('DOMContentLoaded', apply);
  setInterval(apply, 1000);
  apply();
})();
''';

/// A big-screen window for [url]: 16:9, [kWideVideoWidthM] at
/// [kWideVideoDistanceM], the desktop site, the player filling the window
/// on YouTube.
WindowSpec wideVideoSpec({required String id, required String title, required String url, String? appId}) => WebWindowOptions.attach(
      WindowSpec(
        id: id,
        title: title,
        kind: WindowKind.web,
        url: url,
        appId: appId,
        texturePx: kWideVideoTexture,
        widthM: kWideVideoWidthM,
        dpi: kWideVideoDpi,
      ),
      const WebWindowOptions(
        userAgent: WebWindowOptions.desktop,
        pageScript: youtubeFillScript,
        distanceM: kWideVideoDistanceM,
        raiseRad: kWideVideoRaiseRad,
        bigScreen: true,
      ),
    );

/// YouTube on the big screen: home, or the results of [query].
WindowSpec youtubeWideSpec({String? query}) =>
    wideVideoSpec(id: kYouTubeWideId, title: 'YouTube', url: youtubeUrl(query: query), appId: AppCatalog.youtube.id);

/// YouTube Shorts: the vertical feed of the mobile site.
WindowSpec youtubeShortsSpec() => WindowSpec(
      id: kYouTubeShortsId,
      title: 'YouTube Shorts',
      kind: WindowKind.web,
      url: 'https://m.youtube.com/shorts',
      appId: AppCatalog.youtube.id,
      texturePx: const Size(810, 1440),
      widthM: ShellScale.windowM(0.5),
      dpi: 320,
    );

/// The layout an app opens in when nobody asked for one: YouTube and the
/// video app on the big screen, the rest as they are.
WindowLayout defaultLayoutFor(AppEntry app) =>
    app.id == AppCatalog.youtube.id || app.id == AppCatalog.video.id || app.id == AppCatalog.netflix.id ? WindowLayout.wideVideo : WindowLayout.standard;

/// One place that turns a catalogue entry into a window spec, used by the
/// home view and by the assistant alike. With [native] (the Shizuku switch)
/// an app that has a package opens as the real Android app on a virtual
/// display owned by the shell user (not on the big screen, which is the
/// web player). [layout] picks the shape (YouTube: the big screen unless
/// Shorts are asked for); [query] is a search to open with (YouTube).
WindowSpec specForApp(AppEntry app, {bool native = false, WindowLayout? layout, String? query}) {
  // The Browser: always its big screen with the address bar (a query opens
  // its results).
  if (app.id == AppCatalog.browser.id) return browserSpec(url: query == null || query.trim().isEmpty ? null : browserSearchUrl(query));
  // Wikipedia is the Browser on wikipedia.org; [query] may name the
  // language edition's address (Arabic Wikipedia when the wearer speaks Arabic).
  if (app.id == AppCatalog.wikipedia.id) {
    return browserSpec(url: query != null && query.startsWith('https://') ? query : app.url);
  }
  final shape = layout == null || layout == WindowLayout.standard ? defaultLayoutFor(app) : layout;
  if (app.id == AppCatalog.youtube.id) {
    if (shape == WindowLayout.verticalShorts) {
      if (native && app.packageName != null) return _native(app);
      return youtubeShortsSpec();
    }
    return youtubeWideSpec(query: query);
  }
  if (shape == WindowLayout.wideVideo) {
    return wideVideoSpec(id: app.id, title: app.title, url: app.url, appId: app.id);
  }
  if (native && app.packageName != null) return _native(app);
  if (app.id == 'notes') {
    return WindowSpec(
      id: 'notes',
      title: 'Notes',
      kind: WindowKind.widget,
      texturePx: const Size(900, 1100),
      widthM: ShellScale.systemWindowM(0.5),
      appId: 'notes',
      content: (_) => const NotesPanel(),
    );
  }
  return WindowSpec(
    id: app.id,
    title: app.title,
    kind: WindowKind.web,
    url: app.url,
    appId: app.id,
    texturePx: app.portrait ? const Size(810, 1440) : const Size(1440, 900),
    widthM: ShellScale.windowM(app.portrait ? 0.5 : 0.9),
    dpi: app.portrait ? 320 : 240,
  );
}

WindowSpec _native(AppEntry app) => WindowSpec(
      id: app.id,
      title: app.title,
      kind: WindowKind.native,
      packageName: app.packageName,
      appId: app.id,
      texturePx: app.portrait ? const Size(810, 1440) : const Size(1440, 900),
      widthM: ShellScale.windowM(app.portrait ? 0.5 : 0.9),
      dpi: app.portrait ? 320 : 240,
    );

/// A plain URL as a landscape web window, or on the big screen
/// ([WindowLayout.wideVideo]: a video site, a film).
WindowSpec specForUrl(String url, {String? title, WindowLayout? layout}) {
  final host = Uri.tryParse(url)?.host ?? url;
  final id = host.isEmpty ? 'web' : host;
  if (layout == WindowLayout.wideVideo) return wideVideoSpec(id: id, title: title ?? host, url: url);
  return WindowSpec(
    id: id,
    title: title ?? host,
    kind: WindowKind.web,
    url: url,
    texturePx: const Size(1440, 900),
    widthM: ShellScale.windowM(0.9),
    dpi: 240,
  );
}
