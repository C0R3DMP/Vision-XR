import 'package:flutter/widgets.dart';
import 'package:orion_glass/orion_glass.dart';

import 'comfort.dart';
import 'settings_panel.dart';

/// Settings > Comfort: brightness of the windows against the room, dark web
/// pages, legible text. Live, saved to comfort.json, logged under `comfort`.
abstract final class ComfortSection {
  static const String label = 'Comfort';

  static void register(ComfortSettings comfort) => SettingsPanel.register(
        SettingsSection(
          label: label,
          icon: GlassIcons.moon,
          color: const Color(0xFF5E5CE6),
          build: (context, r) => cards(r, comfort),
        ),
      );

  static void _commit(ComfortSettings c, String what) {
    c.changed();
    c.save();
  }

  static List<Widget> cards(SettingsRows r, ComfortSettings c) => [
        r.card([
          r.slider('Brightness ${(c.brightness * 100).round()}%', c.brightness, ComfortSettings.minBrightness, 1, 8, (x) {
            c.brightness = x;
            _commit(c, 'brightness');
          }),
          r.info('Whites at ${(c.whiteCap * 100).round()}%', detail: 'Glass text, selected controls and web pages stay below full white'),
          r.toggle('Dark web pages', c.darkPages, (x) {
            c.darkPages = x;
            _commit(c, 'dark pages');
          }, detail: 'Pages open in their dark look; the next window you open', save: false),
          r.toggle('Legible text', c.legibleText, (x) {
            c.legibleText = x;
            _commit(c, 'legible text');
          }, detail: 'Wider letters and a little more weight for small text', save: false),
        ]),
        r.card([
          r.button('Comfort defaults', 'Reset', () {
            c.reset();
            _commit(c, 'reset');
          }),
        ]),
      ];
}
