/// Keyboard layouts for the glass keyboard.
///
/// A layout is rows of [KeyDef]. Letter keys have a `base` and a `shifted`
/// string; special keys have a [KeyRole]. Widths are in pitch units (one
/// unit is the 52 pt pitch of the letter keys, a key being 44 pt of it), so
/// a row's total width decides where it starts: every row is centred.
library;

enum KeyRole { char, shift, backspace, enter, space, symbols, letters, language, dismiss, left, right }

class KeyDef {
  const KeyDef(this.base, {this.shifted, this.width = 1, this.role = KeyRole.char, this.hint});

  const KeyDef.special(this.role, {this.width = 1.27, this.hint})
      : base = '',
        shifted = null;

  /// An empty gap of [width] units.
  const KeyDef.gap(this.width)
      : base = '',
        shifted = null,
        role = KeyRole.char,
        hint = null;

  final String base;
  final String? shifted;
  final double width;
  final KeyRole role;

  /// Small label painted in the corner (the Arabic-Indic digit on a Western
  /// digit key).
  final String? hint;

  bool get isChar => role == KeyRole.char;
  bool get isGap => isChar && base.isEmpty;
}

class KeyboardPage {
  const KeyboardPage(this.rows);
  final List<List<KeyDef>> rows;

  double get maxUnits => rows.fold<double>(0, (m, r) {
        final w = r.fold<double>(0, (s, k) => s + k.width);
        return w > m ? w : m;
      });
}

class KeyboardLayout {
  const KeyboardLayout({
    required this.code,
    required this.name,
    required this.letters,
    required this.symbols,
    required this.rtl,
    required this.spaceLabel,
    required this.enterLabel,
    required this.symbolsLabel,
    required this.lettersLabel,
    this.fontFamily,
  });

  final String code;
  final String name;
  final KeyboardPage letters;
  final KeyboardPage symbols;
  final bool rtl;
  final String spaceLabel;
  final String enterLabel;
  final String symbolsLabel;
  final String lettersLabel;
  final String? fontFamily;
}

List<KeyDef> _chars(String keys, {String? shifted, List<String>? hints}) {
  final b = keys.split(' ');
  final s = shifted?.split(' ');
  return <KeyDef>[
    for (var i = 0; i < b.length; i++)
      KeyDef(b[i], shifted: s != null ? s[i] : null, hint: hints != null && i < hints.length ? hints[i] : null),
  ];
}

const List<String> _arabicIndic = <String>['١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩', '٠'];

/// The measured visionOS rows: shift and backspace are 1.27 units with a
/// 0.27 gap to the letters; the bottom row is 123 (1.21), globe (1.21),
/// space (5.69) and return (2.55), 10.66 units centred under the 10-unit
/// letter block.
List<KeyDef> _shiftRow(String keys, {required String shifted, bool compact = false}) => <KeyDef>[
      KeyDef.special(KeyRole.shift, width: compact ? 1 : 1.27),
      if (!compact) const KeyDef.gap(0.27),
      ..._chars(keys, shifted: shifted),
      if (!compact) const KeyDef.gap(0.27),
      KeyDef.special(KeyRole.backspace, width: compact ? 1 : 1.27),
    ];

List<KeyDef> _bottomRow({required KeyRole first}) => <KeyDef>[
      KeyDef.special(first, width: 1.21),
      const KeyDef.special(KeyRole.language, width: 1.21),
      const KeyDef.special(KeyRole.space, width: 5.69),
      const KeyDef.special(KeyRole.enter, width: 2.55),
    ];

/// English: a digit row (my requirement, not on the visionOS
/// keyboard), the three letter rows and the bottom row.
final KeyboardLayout englishLayout = KeyboardLayout(
  code: 'en',
  name: 'English',
  rtl: false,
  // The visionOS space bar is blank (guide_notes_keyboard.png).
  spaceLabel: '',
  enterLabel: 'return',
  symbolsLabel: '123',
  lettersLabel: 'ABC',
  letters: KeyboardPage(<List<KeyDef>>[
    _chars('1 2 3 4 5 6 7 8 9 0', shifted: '! @ # \$ % ^ & * ( )'),
    _chars('q w e r t y u i o p', shifted: 'Q W E R T Y U I O P'),
    _chars('a s d f g h j k l', shifted: 'A S D F G H J K L'),
    _shiftRow('z x c v b n m', shifted: 'Z X C V B N M'),
    _bottomRow(first: KeyRole.symbols),
  ]),
  symbols: KeyboardPage(<List<KeyDef>>[
    _chars('1 2 3 4 5 6 7 8 9 0', shifted: '1 2 3 4 5 6 7 8 9 0'),
    _chars('- / : ; ( ) \$ & @ "', shifted: '[ ] { } # % ^ * + ='),
    _chars('. , ? ! \' _ ~ | • €', shifted: '. , ? ! \' < > ¥ £ §'),
    _shiftRow('« » ‹ › ° ÷ ×', shifted: '« » ‹ › ° ÷ ×'),
    _bottomRow(first: KeyRole.letters),
  ]),
);

/// Arabic, the standard (101) key positions used by Android and SwiftKey.
/// Right to left entry; the digit row shows Western digits with the
/// Arabic-Indic digit as the hint, shift gives the Arabic-Indic digits.
final KeyboardLayout arabicLayout = KeyboardLayout(
  code: 'ar',
  name: 'العربية',
  rtl: true,
  fontFamily: 'Noto Sans Arabic',
  spaceLabel: 'مسافة',
  enterLabel: 'إدخال',
  symbolsLabel: '١٢٣',
  lettersLabel: 'أبج',
  letters: KeyboardPage(<List<KeyDef>>[
    _chars('1 2 3 4 5 6 7 8 9 0', shifted: '١ ٢ ٣ ٤ ٥ ٦ ٧ ٨ ٩ ٠', hints: _arabicIndic),
    _chars('ض ص ث ق ف غ ع ه خ ح ج د', shifted: 'َ ً ُ ٌ لإ إ ‘ ÷ × ؛ < >'),
    _chars('ش س ي ب ل ا ت ن م ك ط', shifted: 'ِ ٍ ] [ لأ أ ـ ، / : "'),
    // Twelve units like the row above: the Arabic shift row has ten
    // letters, so shift and backspace are plain circles here.
    _shiftRow('ئ ء ؤ ر لا ى ة و ز ظ', shifted: '~ ْ } { لآ آ ’ , . ؟', compact: true),
    _bottomRow(first: KeyRole.symbols),
  ]),
  symbols: KeyboardPage(<List<KeyDef>>[
    _chars('١ ٢ ٣ ٤ ٥ ٦ ٧ ٨ ٩ ٠', shifted: '1 2 3 4 5 6 7 8 9 0'),
    _chars('- / : ؛ ( ) \$ & @ "', shifted: '[ ] { } # ٪ ^ * + ='),
    _chars('. ، ؟ ! \' _ ~ | • €', shifted: '. ، ؟ ! \' < > ¥ £ §'),
    _shiftRow('« » ‹ › ° ÷ ×', shifted: '« » ‹ › ° ÷ ×'),
    _bottomRow(first: KeyRole.letters),
  ]),
);

final Map<String, KeyboardLayout> keyboardLayouts = <String, KeyboardLayout>{
  'en': englishLayout,
  'ar': arabicLayout,
};
