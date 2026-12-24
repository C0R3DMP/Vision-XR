/// What Orion says after a command the fast path ran: short fixed lines, so
/// each one is rendered by Fish once and then played from the device's voice
/// cache (no TTS round trip). Intents that change the view in small steps
/// (move, resize, scroll, back, volume ...) get a chime instead of words.
library;

/// The app names as they are spoken in Arabic.
const Map<String, String> kArabicAppNames = <String, String>{
  'instagram': 'الانستغرام',
  'youtube': 'اليوتيوب',
  'shorts': 'يوتيوب شورتس',
  'x': 'اكس',
  'docs': 'مستندات جوجل',
  'notes': 'الملاحظات',
  'browser': 'المتصفح',
  'music': 'يوتيوب ميوزك',
  'video': 'الفيديو',
};

/// The English names, when the window port gives none.
const Map<String, String> kEnglishAppNames = <String, String>{
  'instagram': 'Instagram',
  'youtube': 'YouTube',
  'shorts': 'YouTube Shorts',
  'x': 'X',
  'docs': 'Google Docs',
  'notes': 'Notes',
  'browser': 'the browser',
  'music': 'YouTube Music',
  'video': 'the video',
};

/// The line for [intent] in [arabic] or English, or null for a chime.
String? fastLine(String intent, {required bool arabic, String? app}) {
  final en = kEnglishAppNames[app] ?? app ?? '';
  final ar = kArabicAppNames[app] ?? app ?? '';
  return switch (intent) {
    'open_app' => arabic ? '[warm] فتحت $ar.' : '[warm] Opening $en.',
    'focus_app' => arabic ? '[calm] هاي $ar.' : '[calm] Here is $en.',
    'close_app' => arabic ? '[calm] سكرت $ar.' : '[calm] Closed $en.',
    'close_window' => arabic ? '[calm] سكرتها.' : '[calm] Closed.',
    'close_all' => arabic ? '[calm] سكرت كل الشاشات.' : '[calm] Closed everything.',
    'recenter' => arabic ? '[calm] رجعت الشاشات قدامك.' : '[calm] Recentered.',
    'center_window' => arabic ? '[calm] صارت قدامك.' : '[calm] Centered.',
    'pin_window' => arabic ? '[calm] ثبتها قدامك.' : '[calm] Pinned to your view.',
    'follow_window' => arabic ? '[calm] رح تمشي معك.' : '[calm] It will follow you.',
    'leave_window' => arabic ? '[calm] خليتها مكانها.' : '[calm] Left it here.',
    _ => null,
  };
}

/// When a fast action failed: one short line, then nothing else runs.
String fastFailLine({required bool arabic}) =>
    arabic ? '[slightly concerned] ما زبطت، جرب مرة ثانية.' : "[slightly concerned] That didn't work, try again.";

/// Every fixed line, for warming the voice cache while the headset is idle.
List<(String, String)> fastLinesToWarm(Iterable<String> appIds) {
  final out = <(String, String)>[];
  const intents = <String>[
    'close_window', 'close_all', 'recenter', 'center_window', 'pin_window', 'follow_window', 'leave_window',
  ];
  for (final arabic in <bool>[false, true]) {
    final lang = arabic ? 'ar' : 'en-US';
    for (final i in intents) {
      out.add((fastLine(i, arabic: arabic)!, lang));
    }
    for (final a in appIds) {
      for (final i in const <String>['open_app', 'close_app']) {
        out.add((fastLine(i, arabic: arabic, app: a)!, lang));
      }
    }
    out.add((fastFailLine(arabic: arabic), lang));
  }
  return out;
}
