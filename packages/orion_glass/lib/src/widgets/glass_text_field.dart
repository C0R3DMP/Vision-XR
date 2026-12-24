import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../input/hover_target.dart';
import '../keyboard/keyboard_controller.dart';
import '../material/glass_surface.dart';
import '../theme/glass_theme.dart';

/// A text field on the thick material, a 44 pt capsule, built on EditableText.
///
/// In the headset it never opens the system keyboard: on focus it attaches
/// the floating [GlassKeyboard] through the [GlassKeyboardScope], if one
/// exists, and it also accepts a hardware keyboard. With [systemKeyboard]
/// (a flat phone screen, where the wearer types with their thumbs) it opens
/// the phone's own keyboard instead, with no suggestions and no learning.
/// With [secure] the text is shown as dots and the keyboard runs in secure
/// mode.
class GlassTextField extends StatefulWidget {
  const GlassTextField({
    super.key,
    this.controller,
    this.focusNode,
    this.placeholder,
    this.secure = false,
    this.leadingIcon,
    this.trailing,
    this.onSubmitted,
    this.onChanged,
    this.width,
    this.height = 44,
    this.language,
    this.autofocus = false,
    this.textDirection,
    this.id,
    this.systemKeyboard = false,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? placeholder;
  final bool secure;
  final GlassIcons? leadingIcon;
  final Widget? trailing;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final double? width;
  final double height;

  /// Keyboard language to switch to on focus, "en" or "ar".
  final String? language;
  final bool autofocus;
  final TextDirection? textDirection;

  /// Target id reported to the keyboard controller; defaults to a unique one.
  final String? id;

  /// The phone's own keyboard (a flat screen), not the glass keyboard.
  final bool systemKeyboard;

  @override
  State<GlassTextField> createState() => _GlassTextFieldState();
}

class _GlassTextFieldState extends State<GlassTextField> implements GlassKeyTarget {
  static int _counter = 0;
  late final String _id = widget.id ?? 'field_${_counter++}';
  TextEditingController? _ownController;
  FocusNode? _ownFocus;
  GlassKeyboardController? _keyboard;

  TextEditingController get _controller => widget.controller ?? (_ownController ??= TextEditingController());
  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());

  @override
  String get id => _id;
  @override
  bool get secure => widget.secure;
  @override
  String? get language => widget.language;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboard = GlassKeyboardScope.maybeOf(context);
  }

  @override
  void didUpdateWidget(GlassTextField old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode?.removeListener(_onFocus);
      _ownFocus?.removeListener(_onFocus);
      _focus.addListener(_onFocus);
    }
  }

  void _onFocus() {
    if (!widget.systemKeyboard) {
      if (_focus.hasFocus) {
        _keyboard?.show(this);
      } else {
        _keyboard?.hide(_id);
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _keyboard?.hide(_id);
    _ownController?.dispose();
    _ownFocus?.dispose();
    super.dispose();
  }

  @override
  void onKey(GlassKeyEvent event) {
    final v = _controller.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    if (event.isText) {
      final t = event.text!;
      final newText = v.text.replaceRange(sel.start, sel.end, t);
      _controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: sel.start + t.length),
      );
      widget.onChanged?.call(newText);
      return;
    }
    switch (event.control!) {
      case GlassControlKey.backspace:
        if (sel.start != sel.end) {
          final newText = v.text.replaceRange(sel.start, sel.end, '');
          _controller.value = TextEditingValue(text: newText, selection: TextSelection.collapsed(offset: sel.start));
          widget.onChanged?.call(newText);
        } else if (sel.start > 0) {
          // Delete one grapheme, so Arabic marks go with their base letter.
          final beforeCursor = v.text.substring(0, sel.start).characters;
          final removed = beforeCursor.last.length;
          final newText = v.text.replaceRange(sel.start - removed, sel.start, '');
          _controller.value = TextEditingValue(
            text: newText,
            selection: TextSelection.collapsed(offset: sel.start - removed),
          );
          widget.onChanged?.call(newText);
        }
      case GlassControlKey.enter:
        widget.onSubmitted?.call(v.text);
      case GlassControlKey.space:
        onKey(GlassKeyEvent.text(id, ' '));
      case GlassControlKey.tab:
        _focus.nextFocus();
      case GlassControlKey.dismiss:
        _focus.unfocus();
      case GlassControlKey.left:
        final o = (sel.start - 1).clamp(0, v.text.length);
        _controller.selection = TextSelection.collapsed(offset: o);
      case GlassControlKey.right:
        final o = (sel.end + 1).clamp(0, v.text.length);
        _controller.selection = TextSelection.collapsed(offset: o);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    final focused = _focus.hasFocus;
    final dir = widget.textDirection ?? (widget.language == 'ar' ? TextDirection.rtl : Directionality.of(context));

    final field = EditableText(
      controller: _controller,
      focusNode: _focus,
      style: theme.typography.body,
      cursorColor: p.text,
      backgroundCursorColor: p.textTertiary,
      selectionColor: p.blue.withValues(alpha: 0.35),
      obscureText: widget.secure,
      keyboardType: widget.systemKeyboard ? (widget.secure ? TextInputType.visiblePassword : TextInputType.url) : TextInputType.none,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autofocus: widget.autofocus,
      textDirection: dir,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      cursorWidth: 2,
      cursorRadius: const Radius.circular(1),
      inputFormatters: const <TextInputFormatter>[],
    );

    return HoverTarget(
      cursor: SystemMouseCursors.text,
      onTap: () => _focus.requestFocus(),
      builder: (context, state, _) => HoverAnimator(
        state: HoverState(hovered: state.hovered, pressed: false, focused: focused),
        hoverScale: 1,
        builder: (context, raise, press, scale) => SizedBox(
          width: widget.width,
          height: widget.height,
          child: GlassSurface(
            shape: const GlassShape.capsule(),
            material: GlassMaterial.thick,
            raise: raise + (focused ? 0.5 : 0),
            backdrop: GlassBackdropMode.tintOnly,
            repaintBoundary: false,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: <Widget>[
                if (widget.leadingIcon != null) ...<Widget>[
                  GlassIcon(widget.leadingIcon!, size: 16, color: p.textSecondary),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Stack(
                    alignment: dir == TextDirection.rtl ? Alignment.centerRight : Alignment.centerLeft,
                    children: <Widget>[
                      if (widget.placeholder != null)
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _controller,
                          builder: (context, value, _) => value.text.isEmpty
                              ? IgnorePointer(
                                  child: Text(
                                    widget.placeholder!,
                                    style: theme.typography.body.copyWith(color: p.textTertiary),
                                    textDirection: dir,
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                      field,
                    ],
                  ),
                ),
                if (widget.trailing != null) ...<Widget>[const SizedBox(width: 8), widget.trailing!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
