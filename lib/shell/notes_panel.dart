import 'package:flutter/material.dart';
import 'package:orion_glass/orion_glass.dart';

import '../core/input.dart';
import '../core/window_manager.dart';

/// A notes window: a field typed into with the glass keyboard (or the
/// phone). Text stays for the session. Drawn as a visionOS list card: the
/// thick material with 20 pt corners inside the window's glass.
class NotesPanel extends StatefulWidget {
  const NotesPanel({super.key});

  static final TextEditingController controller = TextEditingController();

  @override
  State<NotesPanel> createState() => _NotesPanelState();
}

class _NotesPanelState extends State<NotesPanel> {
  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: WindowRegion(
              kind: WindowRegionKind.field,
              tag: 'Write a note',
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: NotesPanel.controller,
                builder: (context, value, _) {
                  final focused = OrionScope.of(context).input.focusedText.value?.windowId == 'shell';
                  return GlassSurface(
                    shape: GlassShape(theme.radii.card),
                    material: GlassMaterial.thick,
                    backdrop: GlassBackdropMode.tintOnly,
                    raise: focused ? 0.5 : 0,
                    padding: const EdgeInsets.all(16),
                    child: SizedBox(
                      width: double.infinity,
                      child: Text(
                        value.text.isEmpty ? 'Pinch here, then type with the keyboard.' : value.text,
                        style: theme.typography.body.copyWith(
                          height: 1.45,
                          color: value.text.isEmpty ? p.textTertiary : p.text,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Routes keyboard text to the notes field when a shell field is focused.
class ShellFieldRouter {
  static Future<void> type(String text) async {
    final c = NotesPanel.controller;
    c.text = c.text + text;
  }

  static Future<void> key(InputKey key) async {
    final c = NotesPanel.controller;
    switch (key) {
      case InputKey.backspace:
        if (c.text.isNotEmpty) c.text = c.text.substring(0, c.text.length - 1);
      case InputKey.enter:
        c.text = '${c.text}\n';
      case InputKey.space:
        c.text = '${c.text} ';
      default:
        break;
    }
  }
}
