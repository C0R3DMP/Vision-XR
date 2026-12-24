/// Orion's on-device fast path: a grammar over the transcript that
/// recognises the simple commands (open, close, move, resize, recenter,
/// scroll, back, volume ...) in English and Arabic (Jordanian and
/// MSA) and returns the intent with its slots in well under a millisecond.
///
/// The whole utterance must be explained by one rule (after the politeness
/// words and the wake word are taken off), and an app must resolve to the
/// registry. Anything else, a second clause ("and search for ..."), a
/// question, a negation, an unknown target, goes to the language model: the router never
/// guesses. It was measured against a character n-gram classifier and a
/// static-embedding classifier and kept for being exact.
library;

/// The router's answer. [intent] is `none` when the command goes to the language model.
class RoutedIntent {
  const RoutedIntent(this.intent, {this.slots = const <String, String>{}, this.confidence = 0, this.rule = '', this.micros = 0});

  final String intent;
  final Map<String, String> slots;
  final double confidence;

  /// The rule that matched, for the log.
  final String rule;
  final int micros;

  bool get matched => intent != 'none';

  RoutedIntent withMicros(int us) => RoutedIntent(intent, slots: slots, confidence: confidence, rule: rule, micros: us);

  Map<String, Object?> toJson() => <String, Object?>{
        'intent': intent,
        if (slots.isNotEmpty) 'slots': slots,
        'confidence': confidence,
        if (rule.isNotEmpty) 'rule': rule,
        'us': micros,
      };

  @override
  String toString() => 'RoutedIntent($intent, $slots, ${confidence.toStringAsFixed(2)}, $rule)';
}

/// An app the router can name: its id and every name the wearer may say.
class RouterApp {
  const RouterApp(this.id, this.names);
  final String id;
  final List<String> names;
}

/// The app list the shell gives the router (ShellWindowPort.apps: the
/// catalogue's aliases, YouTube as two apps), so the scores are the shipped router's.
const List<RouterApp> kShellRouterApps = <RouterApp>[
  RouterApp('shorts', <String>['YouTube Shorts', 'shorts', 'youtube shorts', 'you tube shorts']),
  RouterApp('instagram', <String>['Instagram', 'insta', 'reels', 'ig']),
  RouterApp('youtube', <String>['YouTube', 'you tube', 'yt']),
  RouterApp('x', <String>['X', 'twitter']),
  RouterApp('docs', <String>['Google Docs', 'google docs', 'document']),
  RouterApp('notes', <String>['Notes', 'note']),
  RouterApp('browser', <String>['Browser', 'web', 'google', 'search']),
  RouterApp('video', <String>['Video', 'movie', 'film']),
  RouterApp('music', <String>['Music', 'youtube music', 'songs']),
];

/// Arabic and extra English names for the app ids of lib/core/apps.dart,
/// plus `shorts` (YouTube Shorts, its own vertical window).
const Map<String, List<String>> kExtraAppNames = <String, List<String>>{
  'instagram': <String>['instagram', 'insta', 'ig', 'reels', 'insta gram', 'انستغرام', 'انستا', 'انستجرام', 'انستقرام', 'انستغرم', 'انستاغرام'],
  'youtube': <String>['youtube', 'you tube', 'يوتيوب', 'يوتوب', 'يوتيوب الكبير'],
  'shorts': <String>['youtube shorts', 'you tube shorts', 'shorts', 'short', 'youtube short', 'شورتس', 'يوتيوب شورتس', 'شورت'],
  'x': <String>['x', 'twitter', 'the x app', 'تويتر', 'اكس'],
  'docs': <String>['docs', 'google docs', 'documents', 'مستندات جوجل', 'الدوكس', 'دوكس', 'مستندات'],
  'notes': <String>['notes', 'note', 'my notes', 'ملاحظات', 'نوتس'],
  'browser': <String>['browser', 'web browser', 'chrome', 'google chrome', 'google', 'web', 'brower', 'متصفح', 'براوزر', 'كروم', 'جوجل', 'جوجل كروم'],
  'music': <String>['music', 'youtube music', 'music app', 'موسيقى', 'يوتيوب ميوزك', 'ميوزك'],
  'video': <String>['video', 'video player', 'فيديو', 'مشغل الفيديو'],
};

/// The fast path's grammar. Build once; [route] is pure and synchronous.
class IntentRouter {
  IntentRouter({List<RouterApp> apps = const <RouterApp>[]}) {
    final byId = <String, Set<String>>{};
    for (final e in kExtraAppNames.entries) {
      byId.putIfAbsent(e.key, () => <String>{}).addAll(e.value);
    }
    for (final a in apps) {
      byId.putIfAbsent(a.id, () => <String>{}).addAll(<String>[a.id, ...a.names]);
    }
    for (final e in byId.entries) {
      for (final n in e.value) {
        final k = _appKey(normalize(n));
        if (k.isNotEmpty) _appNames.putIfAbsent(k, () => e.key);
      }
    }
  }

  final Map<String, String> _appNames = <String, String>{};

  /// Lowercase, Arabic letters folded (hamza forms, taa marbuta, alef
  /// maqsura, diacritics, tatweel), punctuation and hyphens to spaces.
  static String normalize(String s) {
    var t = fold(s.toLowerCase()).replaceAll("'", '').replaceAll('’', '');
    t = t.replaceAll(_punct, ' ').replaceAll(_spaces, ' ').trim();
    // What the recognisers do to these commands: a doubled word ("the the"),
    // "clothes" for close, "this windows" for this window.
    final w = <String>[];
    for (final x in t.split(' ')) {
      if (w.isNotEmpty && w.last == x) continue;
      w.add(x == 'clothes' ? 'close' : x);
    }
    for (var i = 1; i < w.length; i++) {
      if (w[i] == 'windows' && const <String>{'this', 'the', 'current', 'that', 'focused'}.contains(w[i - 1])) w[i] = 'window';
    }
    return w.join(' ');
  }

  /// The Arabic letter folding alone (the rules' patterns go through it too,
  /// so they can be written with the usual spelling).
  static String fold(String s) => s
      .replaceAll(_diacritics, '')
      .replaceAll(_alef, 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .replaceAll('ؤ', 'و')
      .replaceAll('ئ', 'ي');

  static final RegExp _alef = RegExp('[أإآٱ]');
  static final RegExp _diacritics = RegExp('[ً-ْٰـ]');
  static final RegExp _punct = RegExp(r'[.,!?;:"()\[\]{}…؟،؛\-_/]');
  static final RegExp _spaces = RegExp(r'\s+');

  static const List<String> _leadEn = <String>[
    'hey orion', 'hey o ryan', 'hi orion', 'orion', 'o ryan', 'okay', 'ok', 'please', 'can you please', 'could you please', 'can you', 'could you',
    'would you', 'will you', 'i need you to', 'i want you to', 'just', 'now', 'so', 'thats it', 'alright',
  ];
  static const List<String> _trailEn = <String>['please', 'for me', 'thanks', 'thank you', 'now', 'right now', 'orion', 'a bit', 'a little'];
  static const List<String> _leadAr = <String>[
    'يا اوريون', 'هاي اوريون', 'هاي اوراين', 'اوريون', 'اوراين', 'ممكن', 'لو سمحت', 'من فضلك', 'تقدر', 'بتقدر', 'اذا بتقدر',
    'اذا ممكن', 'طيب', 'يلا', 'بليز', 'رجاء', 'ارجوك',
  ];
  static const List<String> _trailAr = <String>['لو سمحت', 'من فضلك', 'بليز', 'يا اوريون', 'اوريون', 'شوي', 'هلا', 'هسا'];

  // Longest first, so "right now" goes before "now".
  static final List<String> _leads = <String>[..._leadEn, ..._leadAr]..sort((a, b) => b.length - a.length);
  static final List<String> _trails = <String>[..._trailEn, ..._trailAr]..sort((a, b) => b.length - a.length);

  /// Takes the wake word and the politeness off both ends.
  static String strip(String t) {
    var s = ' $t ';
    var changed = true;
    while (changed) {
      changed = false;
      for (final w in _leads) {
        if (s.startsWith(' $w ')) {
          s = s.substring(w.length + 1);
          changed = true;
        }
      }
      for (final w in _trails) {
        if (s.endsWith(' $w ') && s.length > w.length + 2) {
          s = s.substring(0, s.length - w.length - 1);
          changed = true;
        }
      }
    }
    return s.trim();
  }

  /// The same sentence said twice ("open the browser open the browser") is said once.
  static String _dedupe(String s) {
    final w = s.split(' ');
    if (w.length >= 2 && w.length.isEven) {
      final h = w.length ~/ 2;
      if (w.sublist(0, h).join(' ') == w.sublist(h).join(' ')) return w.sublist(0, h).join(' ');
    }
    return s;
  }

  static String _appKey(String s) {
    var t = s.trim();
    for (final p in const <String>['the ', 'my ', 'تطبيق ', 'نافذه ', 'برنامج ']) {
      if (t.startsWith(p)) t = t.substring(p.length);
    }
    for (final p in const <String>[' app', ' application', ' window', ' tab', ' website', ' site']) {
      if (t.endsWith(p)) t = t.substring(0, t.length - p.length);
    }
    t = t.split(' ').map((w) => w.length > 3 && w.startsWith('ال') ? w.substring(2) : w).join(' ');
    return t.replaceAll(' ', '');
  }

  /// The app id for a spoken name, with the match's confidence.
  (String, double)? resolveApp(String spoken) {
    final k = _appKey(spoken);
    if (k.isEmpty) return null;
    final exact = _appNames[k];
    if (exact != null) return (exact, 1.0);
    if (k.length < 5) return null;
    (String, double)? best;
    var bestD = 99;
    for (final e in _appNames.entries) {
      if ((e.key.length - k.length).abs() > 2 || e.key.length < 5) continue;
      final d = _lev(k, e.key, 2);
      if (d < bestD) {
        bestD = d;
        best = (e.value, d == 1 ? 0.9 : 0.82);
      }
    }
    if (best == null || bestD > (k.length >= 9 ? 2 : 1)) return null;
    return best;
  }

  static int _lev(String a, String b, int cap) {
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0);
      cur[0] = i;
      var rowMin = cur[0];
      for (var j = 1; j <= b.length; j++) {
        final c = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
        cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + c].reduce((x, y) => x < y ? x : y);
        if (cur[j] < rowMin) rowMin = cur[j];
      }
      if (rowMin > cap) return cap + 1;
      prev = cur;
    }
    return prev[b.length];
  }

  /// Routes one transcript. Never throws.
  RoutedIntent route(String text) {
    final sw = Stopwatch()..start();
    RoutedIntent r;
    try {
      r = _route(text);
    } catch (_) {
      r = const RoutedIntent('none', rule: 'error');
    }
    return r.withMicros(sw.elapsedMicroseconds);
  }

  RoutedIntent _route(String text) {
    final s = _dedupe(strip(normalize(text)));
    if (s.isEmpty || s.length > 80) return const RoutedIntent('none', rule: 'empty or long');
    for (final rule in _rules) {
      final m = rule.re.firstMatch(s);
      if (m == null) continue;
      final r = rule.build(this, m);
      if (r != null) return r;
    }
    return const RoutedIntent('none', rule: 'no rule');
  }

  static RoutedIntent _fixed(String intent, String rule, [Map<String, String> slots = const <String, String>{}]) =>
      RoutedIntent(intent, slots: slots, confidence: 1, rule: rule);

  /// App names that are also everyday nouns ("the video", "music", "a
  /// document"): they count as an app only after a plain open or close verb,
  /// never after start, play, show, turn off or a focus verb ("start the
  /// video" is not "open the Video app").
  static final Set<String> _genericNames = <String>{
    for (final n in const <String>[
      'video', 'videos', 'video player', 'movie', 'film', 'music', 'songs', 'music app', 'search', 'web', 'document', 'documents',
      'note', 'فيديو', 'الفيديو', 'مشغل الفيديو', 'موسيقى', 'ميوزك', 'مستندات', 'جوجل', 'google',
    ])
      _appKey(normalize(n)),
  };

  static const Set<String> _plainOpen = <String>{'open', 'open up', 'launch', 'افتح', 'افتحلي', 'افتح لي', 'تفتح', 'تفتحلي', 'تفتح لي', 'قم بفتح'};
  static const Set<String> _plainClose = <String>{
    'close', 'close down', 'close out', 'shut', 'shut down', 'exit', 'quit', 'سكر', 'سكرلي', 'تسكر', 'تسكرلي', 'اغلق', 'تغلق', 'اقفل',
    'تقفل', 'قم باغلاق', 'خلص سكر',
  };

  RoutedIntent? _app(String intent, String rule, String spoken, {String? verb}) {
    final a = resolveApp(spoken);
    if (a == null) return null;
    if (_genericNames.contains(_appKey(spoken))) {
      final v = fold(verb ?? '');
      final plain = switch (intent) {
        'open_app' => _plainOpen.map(fold).contains(v),
        'close_app' => _plainClose.map(fold).contains(v),
        _ => false,
      };
      if (!plain) return null;
    }
    return RoutedIntent(intent, slots: <String, String>{'app': a.$1}, confidence: a.$2, rule: rule);
  }

  // The rules, in order: the specific ones (keyboard, volume)
  // before the general verbs (open, close) that share their words.
  static final List<_Rule> _rules = <_Rule>[
    // Keyboard.
    _Rule(r'^(hide|close|clothes|dismiss|get rid of)( the)? keyboard$|^keyboard away$',
        (r, m) => _fixed('hide_keyboard', 'keyboard en')),
    _Rule(r'^(سكر|اخفي|اخف|شيل|خبي|اغلق) (ال)?(كيبورد|لوحه المفاتيح)$', (r, m) => _fixed('hide_keyboard', 'keyboard ar')),
    // Volume.
    _Rule(r'^(volumes?|turn( the volumes?| it)?) (?<d>up|down)$|^(make it )?(?<l>louder|quieter)$|^(?<mute>mute)( it| the sound| the volume)?$|^(?<un>unmute)( it)?$',
        (r, m) => _fixed('volume', 'volume en', <String, String>{'step': _volStep(m)})),
    _Rule(r'^(?<up>علي|ارفع)( (?:ال)?صوت)?$|^(?<down>وطي|اخفض|نزل|وطيلي)( (?:ال)?صوت)$|^(?<mute>اكتم|سكر)( (?:ال)?صوت)$|^اكتم$|^(?<un>رجع) (?:ال)?صوت$',
        (r, m) => _fixed('volume', 'volume ar', <String, String>{'step': _volStepAr(m)})),
    // Stop (the whole utterance only).
    _Rule(r'^(stop|stop talking|be quiet|cancel|cancel that|never mind|nevermind|shut up|thats enough|forget it|okay stop|stop stop|quiet)$',
        (r, m) => _fixed('stop', 'stop en')),
    _Rule(r'^(خلص|خلص خلص|اسكت|بس|بس خلص|وقف|الغي|الغيها|ولا اشي|خلاص|انسى|انسي)$', (r, m) => _fixed('stop', 'stop ar')),
    // Close everything, close this window.
    _Rule(r'^(close|shut|clothes|clear)( down)? (all|everything|every window|all( the)? (windows?|apps|tabs|screens)|all open windows|everything on the screen|every( open)? window that(s| is) (open|running)|every window thats running|all windows that are open)$|^shut everything down$',
        (r, m) => _fixed('close_all', 'close all en')),
    _Rule(r'^(سكر|سكرلي|تسكر|تسكرلي|اغلق|تغلق|اقفل|تقفل|نظف) (كل|جميع) (ال)?(شاشات|نوافذ|تطبيقات|اشي|برامج)( (ال|اللي |الي )?مفتوحه| كلها)?$|^(سكر|تسكر|اقفل) (كلشي|كل اشي)$|^نظف (?:ال)?شاشات كلها$',
        (r, m) => _fixed('close_all', 'close all ar')),
    _Rule(r'^(close|shut|clothes)( the| this)?( current| focused)? (window|one|app|screen)$|^(close|shut)( it| this)$',
        (r, m) => _fixed('close_window', 'close this en')),
    _Rule(r'^(سكر|سكرلي|تسكر|اغلق|اقفل) (هاي|هاد|هذه|هذا)( (?:ال)?(نافذه|شاشه|شباك))?$|^(سكر|اغلق|اقفل) (?:ال)?(نافذه|شاشه|شباك)( هاي| هاد| الحاليه)?$|^(سكرها|اغلقها|اقفلها|سكره)$',
        (r, m) => _fixed('close_window', 'close this ar')),
    // Close an app by name.
    _Rule(r'^(?<v>close down|close out|close|shut down|shut|exit|quit|kill|turn off|get rid of) (?<a>.+)$',
        (r, m) => r._app('close_app', 'close app en', m.namedGroup('a')!, verb: m.namedGroup('v'))),
    _Rule(r'^(?<v>خلص سكر|قم باغلاق|سكرلي|تسكرلي|سكر|تسكر|اغلق|تغلق|اقفل|تقفل|طفيلي|طفي|شيل) (?<a>.+)$',
        (r, m) => r._app('close_app', 'close app ar', m.namedGroup('a')!, verb: m.namedGroup('v'))),
    // Recenter the view.
    _Rule(r'^(re ?center|reset)( the| my)?( view| screen| everything| all( the)? windows?| windows| all)?$',
        (r, m) => _fixed('recenter', 'recenter en')),
    _Rule(r'^رجع (كل )?(?:ال)?شاشات (ل)?قدامي$|^سنتر( (?:ال)?شاشه| كل اشي| كلشي)?$|^اعاده توسيط$|^اعمل ريسنتر$|^ريسنتر$|^رجع العرض للنص$|^رجعلي العرض$|^اعد ضبط العرض$',
        (r, m) => _fixed('recenter', 'recenter ar')),
    // Center the focused window.
    _Rule(r'^(center|centre)( this| the)? (windows?|it|screen)$|^center it$|^center of the window$|^(put|move|bring)( this window| the window| it)( to| in)( the)? (middle|center)$|^(bring|move|put)( the window| this window| it) in front of me$',
        (r, m) => _fixed('center_window', 'center en')),
    _Rule(r'^(حط|خلي|انقل|ضع|جيب)(ها| (?:ال)?نافذه| (?:ال)?شاشه) ?(بالنص|بالوسط|للوسط|في المنتصف|في الوسط|قدامي)$|^سنتر (?:ال)?نافذه$',
        (r, m) => _fixed('center_window', 'center ar')),
    // Move.
    _Rule(r'^(move|nudge|slide|push|shift)( it| this window| the window| this| the screen)?( to the| to)? (?<d>left|right|up|down|closer|farther|further( away)?|back|forward)$',
        (r, m) => _fixed('move_window', 'move en', <String, String>{'dir': _dirEn(m.namedGroup('d')!)})),
    _Rule(r'^(حرك|زيح|انقل|دز|ودي)(ها| (?:ال)?نافذه| (?:ال)?شاشه)? (?<d>لليسار|يسار|عاليسار|لليمين|يمين|عاليمين|لفوق|فوق|لتحت|تحت|لقدام|قريب|لورا|بعيد)$',
        (r, m) => _fixed('move_window', 'move ar', <String, String>{'dir': _dirAr(m.namedGroup('d')!)})),
    // Resize.
    _Rule(r'^(make|resize|scale)?( it| this window| the window| the screen| this)? ?(a bit |a little |much )?(?<s>bigger|larger|smaller)$|^scale it (?<s2>up|down)$',
        (r, m) => _fixed('resize_window', 'resize en', <String, String>{'scale': _bigger(m) ? '1.25' : '0.8'})),
    _Rule(r'^(?<v>كبر|صغر)(ها|لي)?( (?:ال)?شاشه| (?:ال)?نافذه)?$|^(خلي|اجعل)(ها| (?:ال)?نافذه| (?:ال)?شاشه) (?<w>اكبر|اصغر)$',
        (r, m) => _fixed('resize_window', 'resize ar', <String, String>{'scale': (m.namedGroup('v') ?? m.namedGroup('w')) == 'كبر' || m.namedGroup('w') == 'اكبر' ? '1.25' : '0.8'})),
    // Pin, follow, leave.
    _Rule(r'^pin( it| this windows?| the windows?)?( to my view)?$|^keep (this window|it) in (view|front of me)( wherever i look)?$',
        (r, m) => _fixed('pin_window', 'pin en')),
    _Rule(r'^ثبت(ها| (?:ال)?نافذه| هاي (?:ال)?شاشه)?( قدامي)?$|^خلي(ها| (?:ال)?نافذه) (ثابته|مثبته)( قدامي)?$', (r, m) => _fixed('pin_window', 'pin ar')),
    _Rule(r'^(make )?(this window|it) follow me$|^(let|have) it follow me$|^follow me with this window$|^take this window with me$',
        (r, m) => _fixed('follow_window', 'follow en')),
    _Rule(r'^(خلي|اجعل)(ها| (?:ال)?نافذه| (?:ال)?شاشه) (تلحقني|تمشي معي|تتبعني)$', (r, m) => _fixed('follow_window', 'follow ar')),
    _Rule(r'^leave (it|this window|the window) here$|^unpin( it| this window)?$|^keep it in this place$|^stop following me$',
        (r, m) => _fixed('leave_window', 'leave en')),
    _Rule(r'^خليها (هون|بمكانها)$|^اتركها (هون|مكانها)$|^فك التثبيت$|^اترك (?:ال)?نافذه (هنا|هون)$', (r, m) => _fixed('leave_window', 'leave ar')),
    // Scroll: reels and pages.
    _Rule(r'^(scroll|go) (?<d>down|up)( a bit)?$|^(skip( to)?|go to|next)( the)? (?<n>next) (reel|video|short|real)$|^next (reel|video|short|one|real)$|^skip (this|the) (reel|video|short|real)$|^(go to )?(the )?(?<p>previous|last) (reel|video|short|real)$',
        (r, m) => _fixed('scroll', 'scroll en', <String, String>{'direction': _scrollEn(m), if (_isReel(m)) 'reel': 'true'})),
    _Rule(r'^(?<down>انزل|نزل|مرر) ?(لتحت|للاسفل|تحت)?$|^(?<up>اطلع|طلع) ?(لفوق|فوق)$|^سكرول (?<d2>لتحت|لفوق)$|^((?:ال)?ريل|(?:ال)?فيديو)? ?(الي|اللي) (?<n>بعده|قبله)$|^(?:ال)?ريل الجاي$|^قلب للي بعده$',
        (r, m) => _fixed('scroll', 'scroll ar', <String, String>{'direction': _scrollAr(m), if (_isReel(m)) 'reel': 'true'})),
    // Back and home.
    _Rule(r'^(go )?back$|^press back$|^previous page$|^go back (a|one) page$|^take me back$', (r, m) => _fixed('back', 'back en')),
    _Rule(r'^ارجع$|^رجوع$|^ارجع لورا$|^(?:ال)?صفحه (?:ال)?سابقه$|^رجعني$|^ارجع للصفحه (الي|اللي) قبل$|^رجع للصفحه السابقه$', (r, m) => _fixed('back', 'back ar')),
    _Rule(r'^(go )?home$|^go to the home ?page$|^press home$|^take me home$|^back to the home ?page$', (r, m) => _fixed('home', 'home en')),
    _Rule(r'^(?:ال)?صفحه الرئيسيه$|^روح (عال|على ال)رئيسيه$|^(ارجع|رجعني) (للرئيسيه|عالرئيسيه|على الرئيسيه)$|^(?:ال)?هوم$', (r, m) => _fixed('home', 'home ar')),
    // Dim the room.
    _Rule(r'^dim( the room| the lights| it)?$|^make it darker$|^darker$|^darken the (background|room)$', (r, m) => _fixed('dim', 'dim en')),
    _Rule(r'^عتم( الغرفه)?$|^عتملي الغرفه$|^خلي الخلفيه اغمق$|^طفي الضو$', (r, m) => _fixed('dim', 'dim ar')),
    _Rule(r'^undim$|^brighten (the room|it)$|^bring the room back$|^turn the room back on$|^lights (up|on)$', (r, m) => _fixed('undim', 'undim en')),
    _Rule(r'^رجع (الاضاءه|الغرفه)$|^شيل التعتيم$|^(نور|ضوي|فتح) الغرفه$', (r, m) => _fixed('undim', 'undim ar')),
    // Focus an app.
    _Rule(r'^(switch to|focus on|focus|jump to|go back to|select) (?<a>.+?)( window)?$|^bring (?<b>.+) to the front$',
        (r, m) => r._app('focus_app', 'focus en', m.namedGroup('a') ?? m.namedGroup('b')!)),
    _Rule(r'^(بدل على|ركز على|انتقل الى|حولني على|خليني على|روح ل) ?(?<a>.+)$', (r, m) => r._app('focus_app', 'focus ar', m.namedGroup('a')!)),
    _Rule(r'^جيب (?<a>.+) (لقدام|قدامي)$', (r, m) => r._app('focus_app', 'focus ar', m.namedGroup('a')!)),
    // Open an app.
    _Rule(r'^(?<v>open up|open|launch|start|bring up|show me|show|pull up|fire up|load|go to|take me to|run|i want|get) (?<a>.+?)( open| on| up)?$|^put (?<b>.+) on$',
        (r, m) => r._app('open_app', 'open en', m.namedGroup('a') ?? m.namedGroup('b')!, verb: m.namedGroup('v'))),
    _Rule(r'^(?<v>افتح لي|افتحلي|تفتح لي|تفتحلي|افتح|تفتح|شغللي|شغلي|شغل|تشغلي|تشغل|اعرض|طلعلي|روح على|روح ع|قم بفتح|حطلي|بدي) (تطبيق |على |ال)?(?<a>.+)$',
        (r, m) => r._app('open_app', 'open ar', m.namedGroup('a')!, verb: m.namedGroup('v'))),
  ];

  /// A reel or video step ("next reel", "الي بعده") rather than a page scroll.
  static bool _isReel(RegExpMatch m) =>
      RegExp('reel|video|short|real|next one|ريل|فيديو|بعده|قبله|الجاي').hasMatch(m.group(0) ?? '');

  static String _volStep(RegExpMatch m) {
    if (m.namedGroup('mute') != null) return 'mute';
    if (m.namedGroup('un') != null) return 'unmute';
    final d = m.namedGroup('d') ?? (m.namedGroup('l') == 'louder' ? 'up' : 'down');
    return d;
  }

  static String _volStepAr(RegExpMatch m) {
    if (m.namedGroup('up') != null) return 'up';
    if (m.namedGroup('down') != null) return 'down';
    if (m.namedGroup('un') != null) return 'unmute';
    return 'mute';
  }

  static String _dirEn(String d) => switch (d) {
        'back' || 'further' || 'further away' => 'farther',
        'forward' => 'closer',
        _ => d,
      };

  static String _dirAr(String d) {
    if (d.contains('يسار')) return 'left';
    if (d.contains('يمين')) return 'right';
    if (d.contains('فوق')) return 'up';
    if (d.contains('تحت')) return 'down';
    if (d == 'لقدام' || d == 'قريب') return 'closer';
    return 'farther';
  }

  static bool _bigger(RegExpMatch m) {
    final s = m.namedGroup('s') ?? '';
    return s == 'bigger' || s == 'larger' || m.namedGroup('s2') == 'up';
  }

  static String _scrollEn(RegExpMatch m) {
    if (m.namedGroup('d') == 'up' || m.namedGroup('p') != null) return 'up';
    return 'down';
  }

  static String _scrollAr(RegExpMatch m) {
    if (m.namedGroup('up') != null || m.namedGroup('d2') == 'لفوق' || m.namedGroup('n') == 'قبله') return 'up';
    return 'down';
  }
}

class _Rule {
  _Rule(String pattern, this.build) : re = RegExp(IntentRouter.fold(pattern));
  final RegExp re;
  final RoutedIntent? Function(IntentRouter r, RegExpMatch m) build;
}
