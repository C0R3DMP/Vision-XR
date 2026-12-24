/// The services the home view opens. Web versions run inside our own
/// WebView. Icon names are for the glass home view.
class AppEntry {
  const AppEntry({
    required this.id,
    required this.title,
    required this.url,
    required this.icon,
    this.portrait = true,
    this.packageName,
    this.aliases = const [],
  });

  final String id;
  final String title;
  final String url;
  final String icon;

  /// Portrait content (reels, shorts) or a landscape page.
  final bool portrait;

  /// The native package for the Shizuku route, when one exists.
  final String? packageName;

  /// Other names the assistant may hear.
  final List<String> aliases;
}

class AppCatalog {
  const AppCatalog._();

  static const instagram = AppEntry(
    id: 'instagram',
    title: 'Instagram',
    url: 'https://www.instagram.com/reels/',
    icon: 'instagram',
    packageName: 'com.instagram.android',
    aliases: ['insta', 'reels', 'ig'],
  );
  static const youtube = AppEntry(
    id: 'youtube',
    title: 'YouTube',
    url: 'https://m.youtube.com/shorts',
    icon: 'youtube',
    packageName: 'com.google.android.youtube',
    aliases: ['shorts', 'you tube'],
  );
  static const x = AppEntry(
    id: 'x',
    title: 'X',
    url: 'https://x.com/home',
    icon: 'x',
    packageName: 'com.twitter.android',
    aliases: ['twitter'],
  );
  static const docs = AppEntry(
    id: 'docs',
    title: 'Google Docs',
    url: 'https://docs.google.com/document/u/0/',
    icon: 'docs',
    portrait: false,
    packageName: 'com.google.android.apps.docs.editors.docs',
    aliases: ['google docs', 'document'],
  );
  static const notes = AppEntry(id: 'notes', title: 'Notes', url: 'orion://notes', icon: 'notes', aliases: ['note']);
  static const browser = AppEntry(
    id: 'browser',
    title: 'Browser',
    url: 'https://www.google.com/',
    icon: 'safari',
    portrait: false,
    aliases: ['web', 'google', 'search'],
  );
  static const video = AppEntry(
    id: 'video',
    title: 'Video',
    url: 'https://www.youtube.com/embed/aqz-KE-bpKQ?autoplay=1&playsinline=1',
    icon: 'tv',
    portrait: false,
    aliases: ['movie', 'film'],
  );

  static const music = AppEntry(
    id: 'music',
    title: 'Music',
    url: 'https://music.youtube.com/',
    icon: 'music',
    packageName: 'com.google.android.apps.youtube.music',
    aliases: ['youtube music', 'songs'],
  );

  /// Netflix on the big 16:9 screen (the desktop site, like YouTube). Its
  /// films need DRM, which the WebView may refuse; the site itself opens.
  static const netflix = AppEntry(
    id: 'netflix',
    title: 'Netflix',
    url: 'https://www.netflix.com/',
    icon: 'tv',
    portrait: false,
    packageName: 'com.netflix.mediaclient',
    aliases: ['نتفليكس', 'نتفلكس'],
  );

  /// Wikipedia in the Browser's shape.
  static const wikipedia = AppEntry(
    id: 'wikipedia',
    title: 'Wikipedia',
    url: 'https://en.m.wikipedia.org/',
    icon: 'safari',
    portrait: false,
    aliases: ['wiki', 'ويكيبيديا', 'ويكيبيديا'],
  );

  static const all = [instagram, youtube, x, docs, notes, browser, video, music];

  /// Apps opened by voice only (not on the home grid).
  static const voiceOnly = [netflix, wikipedia];

  static AppEntry? byId(String id) {
    for (final a in [...all, ...voiceOnly]) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// Matches what the assistant heard: the id, the title or an alias.
  static AppEntry? find(String spoken) {
    final s = spoken.trim().toLowerCase();
    for (final a in [...all, ...voiceOnly]) {
      if (a.id == s || a.title.toLowerCase() == s || a.aliases.contains(s)) return a;
    }
    for (final a in [...all, ...voiceOnly]) {
      if (s.contains(a.id) || s.contains(a.title.toLowerCase()) || a.aliases.any(s.contains)) return a;
    }
    return null;
  }
}
