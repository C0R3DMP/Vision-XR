
import 'package:flutter/material.dart';
import 'package:orion_glass/orion_glass.dart';

import '../app/di.dart';
import '../core/settings.dart';

/// One Settings section: its sidebar row and the cards of its page. Other
/// parts of the app add theirs with [SettingsPanel.register] (the headset
/// fit page, for example); the page builder gets [SettingsRows] so every
/// page uses the same rows.
class SettingsSection {
  const SettingsSection({required this.label, required this.icon, required this.color, required this.build});

  final String label;
  final GlassIcons icon;
  final Color color;
  final List<Widget> Function(BuildContext context, SettingsRows rows) build;
}

/// The row kinds of the Settings pages, all built on the kit's
/// [GlassListRow]: the label wraps to two lines and then ends in an
/// ellipsis, a detail goes under it, the control keeps its size at the
/// trailing edge and never overlaps the text.
class SettingsRows {
  SettingsRows(this.settings, this._changed);

  final ShellSettings settings;
  final VoidCallback _changed;

  Widget card(List<Widget> rows) => GlassListCard(rows: rows, spacing: 32);

  Widget info(String label, {String? detail}) => GlassListRow(label: label, detail: detail, chevron: false);

  /// A file path, shown from the app folder on ("…/files/settings.json").
  Widget path(String label, String path) => GlassListRow(label: label, detail: glassShortPath(path), chevron: false);

  Widget toggle(String label, bool value, void Function(bool) set, {String? detail, bool save = true}) => GlassListRow(
        label: label,
        detail: detail,
        chevron: false,
        trailing: GlassSwitch(
          value: value,
          hoverKey: 'settings/switch/$label',
          onChanged: (v) {
            set(v);
            _changed();
            if (save) settings.save();
          },
        ),
      );

  Widget button(String label, String action, VoidCallback onPressed, {String? detail}) => GlassListRow(
        label: label,
        detail: detail,
        chevron: false,
        trailing: GlassButton(label: action, onPressed: onPressed),
      );

  Widget slider(String label, double value, double min, double max, int divisions, void Function(double) set) => _SliderRow(
        label: label,
        value: value,
        min: min,
        max: max,
        divisions: divisions,
        onChanged: (v) {
          set(v);
          _changed();
        },
        onChangeEnd: () => settings.save(),
      );
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final String label;
  final double value, min, max;
  final int divisions;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: theme.typography.body, maxLines: 2, overflow: TextOverflow.ellipsis),
          SliderTheme(
            data: SliderThemeData(
              activeTrackColor: p.text,
              inactiveTrackColor: p.thin,
              thumbColor: p.text,
              overlayColor: p.thin,
              trackHeight: 4,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Slider(value: value.clamp(min, max), min: min, max: max, divisions: divisions, onChanged: onChanged, onChangeEnd: (_) => onChangeEnd()),
            ),
          ),
        ],
      ),
    );
  }
}

/// The shell settings window.
///
/// Laid out as the visionOS Settings window (hig_focus_settings_poster.png):
/// a sidebar of sections with coloured icon discs (folded to the discs when
/// the window is narrow), the section title and its grouped cards; visionOS
/// switches at the rows' trailing edge.
class SettingsPanel extends StatefulWidget {
  const SettingsPanel({
    super.key,
    required this.settings,
    this.display = const <String, dynamic>{},
    this.shizukuStatus = _noStatus,
    this.nativeApps = _no,
    this.applyShizuku = _nothing,
  });

  /// The panel for the running app.
  factory SettingsPanel.of(OrionRuntime rt) => SettingsPanel(
        settings: rt.settings,
        display: rt.display,
        shizukuStatus: () => rt.shizukuStatus,
        nativeApps: () => rt.hub.nativeApps,
        applyShizuku: rt.applyShizuku,
      );

  final ShellSettings settings;

  final Map<String, dynamic> display;
  final Map<String, dynamic> Function() shizukuStatus;
  final bool Function() nativeApps;
  final Future<void> Function() applyShizuku;

  static Map<String, dynamic> _noStatus() => const <String, dynamic>{};
  static bool _no() => false;
  static Future<void> _nothing() async {}

  /// The selected sidebar section, shared by the two eye copies.
  static final ValueNotifier<int> section = ValueNotifier<int>(0);

  static const List<(String, GlassIcons, Color)> _base = [
    ('Display', GlassIcons.eye, Color(0xFF1E88FF)),
    ('Hands', GlassIcons.people, Color(0xFF34C759)),
    ('Apps', GlassIcons.apps, Color(0xFF6E5CE6)),
    ('About', GlassIcons.person, Color(0xFF5E5CE6)),
  ];

  /// Sections added by other parts of the app, shown after the built-in ones.
  static final List<SettingsSection> extra = <SettingsSection>[];


  /// Adds a section (once per label).
  static void register(SettingsSection s) {
    if (extra.every((e) => e.label != s.label)) extra.add(s);
  }

  /// Every section's label, icon and colour, in sidebar order.
  static List<(String, GlassIcons, Color)> get sections => [..._base, for (final e in extra) (e.label, e.icon, e.color)];

  @override
  State<SettingsPanel> createState() => _SettingsPanelState();
}

class _SettingsPanelState extends State<SettingsPanel> {
  String _shizukuLine(Map<String, dynamic> st, bool native) {
    if (st.isEmpty) return 'Not checked yet';
    if (st['installed'] != true) return 'Not installed (install it from GitHub RikkaApps/Shizuku)';
    if (st['running'] != true) return 'Installed but not running (start it with wireless debugging)';
    if (st['granted'] != true) return 'Running, Orion Vision not granted yet';
    return native ? 'Granted and bound; apps with a package open natively' : 'Granted, service not bound';
  }

  List<List<Widget>> _pages(SettingsRows r) {
    final s = widget.settings;
    final d = widget.display;
    return [
      [
        r.card([
          r.toggle('Stereo (two eyes)', s.stereo, (v) => s.stereo = v),
          ListenableBuilder(
            listenable: s,
            builder: (context, _) => GlassListRow(
              label: 'Environment',
              detail: ShellSettings.environmentLabels[s.environmentMode],
              chevron: false,
              hoverKey: 'settings/environment',
              onTap: () {
                final modes = ShellSettings.environmentModes;
                final next = (modes.indexOf(s.environmentMode) + 1) % modes.length;
                s.selectEnvironment(modes[next]);
              },
            ),
          ),
          r.toggle('Fill the eye with the camera', s.fillPassthrough, (v) => s.fillPassthrough = v),
        ]),
        r.card([
          r.slider('Camera latency ${s.cameraLatencyMs} ms', s.cameraLatencyMs.toDouble(), 0, 250, 25, (v) => s.cameraLatencyMs = v.round()),
          r.slider('Camera field of view ${s.cameraHfovDeg.toStringAsFixed(0)}°', s.cameraHfovDeg, 50, 120, 14, (v) => s.cameraHfovDeg = v),
        ]),
      ],
      [
        r.card([
          r.toggle('Hand skeleton', s.showHandSkeleton, (v) => s.showHandSkeleton = v),
          r.toggle('Debug HUD', s.showHud, (v) => s.showHud = v),
          r.toggle('Every HUD line', s.hudFull, (v) => s.hudFull = v, detail: 'Off shows the short form at the left edge'),
        ]),
      ],
      [
        r.card([
          r.toggle('Native apps through Shizuku', s.shizukuEnabled, (v) {
            s.shizukuEnabled = v;
            widget.applyShizuku().then((_) {
              if (mounted) setState(() {});
            });
          }, detail: _shizukuLine(widget.shizukuStatus(), widget.nativeApps())),
        ]),
      ],
      [
        r.card([
          r.info('Device', detail: '${d['model'] ?? '?'}, Android API ${d['sdkInt'] ?? '?'}'),
          r.info('Screen', detail: '${d['widthPx'] ?? '?'} x ${d['heightPx'] ?? '?'} px, ${d['xdpi'] ?? '?'} dpi, ${d['refreshHz'] ?? '?'} Hz'),
          r.path('Settings file', s.file.path),
        ]),
        r.card([r.button('Settings', 'Save now', () => s.save(), detail: 'Changes are saved as you make them')]),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final rows = SettingsRows(widget.settings, () => setState(() {}));
    final pages = [..._pages(rows), for (final e in SettingsPanel.extra) e.build(context, rows)];
    final sections = SettingsPanel.sections;
    return ValueListenableBuilder<int>(
      valueListenable: SettingsPanel.section,
      builder: (context, sel, _) {
        final i = sel.clamp(0, sections.length - 1);
        return GlassSplitView(
          sidebar: GlassSidebar(
            showSearch: false,
            children: [
              for (final (j, (label, icon, color)) in sections.indexed)
                GlassSidebarRow(
                  label: label,
                  icon: icon,
                  iconColor: color,
                  selected: i == j,
                  onTap: () => SettingsPanel.section.value = j,
                  hoverKey: 'settings/section/$j',
                ),
            ],
          ),
          content: GlassListPane(title: sections[i].$1, children: pages[i]),
        );
      },
    );
  }
}
