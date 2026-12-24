import 'package:flutter/widgets.dart';
import 'package:orion_glass/orion_glass.dart';

import '../core/input.dart' show InputKey;
import '../core/platform/channels.dart';
import '../core/window_manager.dart';
import '../shell/shell_windows.dart' show EnvironmentsPanel;
import 'browser_page.dart';

/// The Browser's toolbar ornament under its window, as Safari's on visionOS:
/// back, forward, reload, home, the address field (the page's address; a
/// pinch focuses it and the floating keyboard types into it; Enter goes to
/// the address or searches the words) and the room dimmed for reading.
GlassOrnament browserOrnament(WindowManager wm, String id) => GlassOrnament(child: _BrowserBar(wm: wm, id: id));

class _BrowserBar extends StatefulWidget {
  const _BrowserBar({required this.wm, required this.id});
  final WindowManager wm;
  final String id;

  @override
  State<_BrowserBar> createState() => _BrowserBarState();
}

class _BrowserBarState extends State<_BrowserBar> {
  final TextEditingController _address = TextEditingController();
  final FocusNode _focus = FocusNode();
  String? _shown;

  @override
  void dispose() {
    _address.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _go(String text) {
    final url = browserTarget(text);
    _focus.unfocus();
    widget.wm.navigate(widget.id, url);
  }

  Widget _button(String key, GlassIcons icon, VoidCallback onPressed, {bool active = false}) => GlassIconButton(
        key: ValueKey('browser-$key'),
        icon: icon,
        style: GlassButtonStyle.plain,
        hoverKey: '${widget.id}/$key',
        active: active,
        onPressed: onPressed,
      );

  @override
  Widget build(BuildContext context) {
    final w = widget.wm.byId(widget.id);
    final url = w?.pageUrl ?? w?.spec.url ?? '';
    // The page's address, unless the wearer is typing one.
    if (!_focus.hasFocus && url != _shown) {
      _shown = url;
      _address.text = url;
    }
    return ValueListenableBuilder<double>(
      valueListenable: EnvironmentsPanel.roomDim,
      builder: (context, dim, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _button('back', GlassIcons.chevronLeft, () => widget.wm.inject(widget.id, const InputAction.key(InputKey.back))),
          const SizedBox(width: 8),
          _button('forward', GlassIcons.chevronRight, () => WebChannel.eval(widget.id, 'history.forward()')),
          const SizedBox(width: 8),
          _button('reload', GlassIcons.redo, () => WebChannel.reload(widget.id)),
          const SizedBox(width: 8),
          _button('home', GlassIcons.home, () => widget.wm.navigate(widget.id, kBrowserHome)),
          const SizedBox(width: 12),
          GlassTextField(
            key: const ValueKey('browser-address'),
            id: '${widget.id}/address',
            controller: _address,
            focusNode: _focus,
            width: 330,
            leadingIcon: GlassIcons.search,
            placeholder: 'Search or enter an address',
            onSubmitted: _go,
          ),
          const SizedBox(width: 12),
          _button('dim', GlassIcons.moon, () => EnvironmentsPanel.roomDim.value = dim > 0 ? 0 : 0.6, active: dim > 0),
        ],
      ),
    );
  }
}
