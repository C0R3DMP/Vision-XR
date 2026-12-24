import 'dart:async';

import 'package:flutter/widgets.dart';

/// Control keys the keyboard sends besides text.
enum GlassControlKey { backspace, enter, space, tab, dismiss, left, right }

/// One key event from the glass keyboard to its target.
class GlassKeyEvent {
  const GlassKeyEvent.text(this.targetId, this.text) : control = null;
  const GlassKeyEvent.control(this.targetId, this.control) : text = null;

  final String targetId;

  /// The inserted text (one character, or a pasted string).
  final String? text;
  final GlassControlKey? control;

  bool get isText => text != null;

  @override
  String toString() => isText ? 'text($targetId, "$text")' : 'control($targetId, ${control!.name})';
}

/// Something the glass keyboard can type into: the kit's own [GlassTextField]
/// or a host adapter that forwards the keys into a web window.
abstract class GlassKeyTarget {
  /// Stable id, the window id for web windows.
  String get id;

  /// Password fields: dots in the field, no key preview, nothing logged.
  bool get secure;

  /// Preferred layout language, "en" or "ar", null for the keyboard's current one.
  String? get language => null;

  /// Receives every key.
  void onKey(GlassKeyEvent event);
}

/// A simple target built from callbacks, for host adapters.
class CallbackKeyTarget extends GlassKeyTarget {
  CallbackKeyTarget({required this.id, required this.onKeyEvent, this.secure = false, this.language});

  @override
  final String id;
  @override
  final bool secure;
  @override
  final String? language;
  final ValueChanged<GlassKeyEvent> onKeyEvent;

  @override
  void onKey(GlassKeyEvent event) => onKeyEvent(event);
}

/// Shift state of the keyboard.
enum KeyboardShift { off, once, locked }

/// What the keyboard looks like right now. Lives in the controller, not in
/// the widget, so the two eye copies of the keyboard paint the same thing:
/// the copy that receives the pointer mutates it,
/// both repaint from it.
class KeyboardVisual {
  String? language;
  bool symbols = false;
  KeyboardShift shift = KeyboardShift.off;
  int? hovered;
  int? pressed;
  int? previewKey;
  String? previewText;

  /// What the keyboard typed since it was shown, for the preview strip at
  /// the top and the suggestion capsule (never filled for a secure target).
  String typed = '';

  /// The word being typed (after the last space).
  String get currentWord {
    final i = typed.lastIndexOf(' ');
    return i < 0 ? typed : typed.substring(i + 1);
  }

  void reset() {
    symbols = false;
    shift = KeyboardShift.off;
    hovered = null;
    pressed = null;
    previewKey = null;
    previewText = null;
    typed = '';
  }
}

/// Owns which text field the floating keyboard is attached to.
///
/// The host app creates one, puts it in a [GlassKeyboardScope] above the
/// windows and places one [GlassKeyboard] widget that listens to it. Text
/// fields attach themselves on focus. For a web window the host calls
/// [show] with a target whose `onKey` dispatches into the WebView through the
/// contract (`show_keyboard(target, secure)`).
class GlassKeyboardController extends ChangeNotifier {
  GlassKeyTarget? _target;
  final StreamController<GlassKeyEvent> _events = StreamController<GlassKeyEvent>.broadcast();
  String _language = 'en';

  GlassKeyTarget? get target => _target;
  bool get visible => _target != null;

  /// The shared visual state of the keyboard widgets.
  final KeyboardVisual visual = KeyboardVisual();

  /// Repaint every keyboard copy after a change to [visual].
  void touch() => notifyListeners();

  /// Current layout language, "en" or "ar". Switching persists across targets.
  String get language => _language;
  set language(String v) {
    if (v == _language) return;
    _language = v;
    notifyListeners();
  }

  /// Every key event, after it was delivered to the target (never for secure
  /// targets, so nothing sensitive can be logged from here).
  Stream<GlassKeyEvent> get events => _events.stream;

  /// Attach the keyboard to [target] (the contract's show_keyboard).
  void show(GlassKeyTarget target) {
    if (identical(_target, target)) return;
    _target = target;
    visual.typed = '';
    final lang = target.language;
    if (lang != null) _language = lang;
    notifyListeners();
  }

  /// Hide the keyboard if it is attached to [id] (or to anything when null).
  void hide([String? id]) {
    if (_target == null) return;
    if (id != null && _target!.id != id) return;
    _target = null;
    visual.typed = '';
    notifyListeners();
  }

  /// Called by the keyboard widget for every key press.
  void dispatch(GlassKeyEvent event) {
    final t = _target;
    if (t == null) return;
    if (event.control == GlassControlKey.dismiss) {
      t.onKey(event);
      hide();
      return;
    }
    t.onKey(event);
    if (!t.secure) _events.add(event);
  }

  @override
  void dispose() {
    _events.close();
    super.dispose();
  }
}

/// Supplies the [GlassKeyboardController] to the tree.
class GlassKeyboardScope extends InheritedNotifier<GlassKeyboardController> {
  const GlassKeyboardScope({super.key, required GlassKeyboardController controller, required super.child})
      : super(notifier: controller);

  static GlassKeyboardController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassKeyboardScope>()?.notifier;

  static GlassKeyboardController of(BuildContext context) {
    final c = maybeOf(context);
    assert(c != null, 'No GlassKeyboardScope above this widget');
    return c!;
  }
}
