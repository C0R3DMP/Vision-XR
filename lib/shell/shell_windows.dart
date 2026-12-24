import 'dart:io';

import 'package:flutter/material.dart';
import 'package:orion_glass/orion_glass.dart';

import '../app/di.dart';
import '../core/platform/channels.dart';
import '../core/settings.dart';
import '../core/window_manager.dart';
import 'comfort_section.dart';
import 'developer_section.dart';
import 'hand_models_section.dart';
import 'headset_fit.dart';
import 'presentation.dart';
import 'settings_panel.dart';

/// The shell's own windows that the Home View opens besides the web apps,
/// Notes and Orion: Settings, Photos (the screenshots gallery), Files, the
/// keyboard test and Environments. Each is a real window with real content.
abstract final class ShellWindows {
  // Textures at 320 dpi: each window is laid out at half these sizes in
  // logical px (WindowSpec.nominalSize), which the layout tests use.
  static const Size settingsTexture = Size(1440, 1120);
  static const Size photosTexture = Size(1100, 760);
  static const Size filesTexture = Size(900, 900);
  static const Size keyboardTexture = Size(900, 420);
  static const Size environmentsTexture = Size(900, 560);

  static Size get settingsNominal => settingsTexture / 2;
  static Size get photosNominal => photosTexture / 2;
  static Size get filesNominal => filesTexture / 2;
  static Size get keyboardNominal => keyboardTexture / 2;
  static Size get environmentsNominal => environmentsTexture / 2;

  static WindowSpec settings(OrionRuntime rt) {
    HeadsetFit.register(rt.viewer, () => rt.scene,
      nativeCamera: () => rt.compositor.active && rt.compositor.nativeCamera &&
          !rt.compositor.debugCameraOn && rt.settings.cameraVisible,
      report: () async {
      // Reuse the startup list. Calling arConfigs here can create a session.
      final ids = rt.rearArIds;
      final cameras = await CameraChannel.cameras();
      final stats = await CameraChannel.stats();
      final h = rt.hands;
      final perf = rt.perf.handsStats;
      return [
        ...cameraFacts(stats, cameras, ids),
        'Hands · ${h.frames} results, ${h.emptyResults} empty, ${h.rejectedResults} late/duplicate, ${h.presses} presses',
        '${rt.perf.thermal} · ${h.rateHz.toStringAsFixed(1)} Hz · queue ${perf['queueMs'] ?? '-'} ms · infer ${perf['inferMs'] ?? '-'} ms',
        'Capture to pointer median ${rt.pointer.captureToPointer.medianMs.toStringAsFixed(0)} ms · counts since launch',
      ];
    });
    ComfortSection.register(rt.comfort);
    DeveloperSection.register(rt);
    HandModelsSection.install(rt);
    return WindowSpec(
        id: 'settings',
        title: 'Settings',
        kind: WindowKind.widget,
        // Laid out at 720 x 560 pt (half the texture, WindowSpec.nominalSize):
        // the sidebar takes 227 pt and the cards the rest.
        texturePx: settingsTexture,
        widthM: ShellScale.systemWindowM(0.75),
        content: (_) => SettingsPanel.of(rt),
      );
  }

  static WindowSpec photos(OrionRuntime rt) => WindowSpec(
        id: 'photos',
        title: 'Photos',
        kind: WindowKind.widget,
        texturePx: photosTexture,
        widthM: ShellScale.systemWindowM(0.6),
        content: (_) => GalleryPanel(dir: Directory('${rt.settings.dir.path}/screenshots')),
      );

  static WindowSpec files(OrionRuntime rt) => WindowSpec(
        id: 'files',
        title: 'Files',
        kind: WindowKind.widget,
        texturePx: filesTexture,
        widthM: ShellScale.systemWindowM(0.5),
        content: (_) => FilesPanel(dir: rt.settings.dir),
      );

  static WindowSpec keyboard() => WindowSpec(
        id: 'keyboard',
        title: 'Keyboard',
        kind: WindowKind.widget,
        texturePx: keyboardTexture,
        widthM: ShellScale.systemWindowM(0.5),
        content: (_) => const KeyboardTestPanel(),
      );

  static WindowSpec environments(ShellSettings settings) => WindowSpec(
        id: 'environments',
        title: 'Environments',
        kind: WindowKind.widget,
        texturePx: environmentsTexture,
        widthM: ShellScale.systemWindowM(0.5),
        content: (_) => EnvironmentsPanel(settings: settings),
      );
}

/// Photos: the screenshots the shell has taken, newest first, and a button
/// that captures every open window now (the window port's own screenshot,
/// the same picture the assistant sees).
class GalleryPanel extends StatefulWidget {
  const GalleryPanel({super.key, required this.dir});
  final Directory dir;

  @override
  State<GalleryPanel> createState() => _GalleryPanelState();
}

class _GalleryPanelState extends State<GalleryPanel> {
  // Shared by the two eye copies: a capture made through the left eye
  // refreshes the right eye's list too.
  static final ValueNotifier<List<File>> _shots = ValueNotifier<List<File>>(const []);
  static final ValueNotifier<String> _status = ValueNotifier<String>('');

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final shots = <File>[];
    if (await widget.dir.exists()) {
      await for (final e in widget.dir.list()) {
        if (e is File && e.path.toLowerCase().endsWith('.png')) shots.add(e);
      }
    }
    shots.sort((a, b) => b.path.compareTo(a.path));
    _shots.value = shots;
  }

  Future<void> _capture() async {
    final wm = WindowScope.of(context);
    await widget.dir.create(recursive: true);
    var n = 0;
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    for (final w in wm.windows) {
      if (w.id == 'home' || w.id == 'photos') continue;
      final png = await wm.screenshot(w.id, png: true, maxSide: 1440);
      if (png == null) continue;
      await File('${widget.dir.path}/${stamp}_${w.id}.png').writeAsBytes(png);
      n++;
    }
    _status.value = n == 0 ? 'No window to capture: open an app first.' : 'Captured $n window${n == 1 ? '' : 's'}.';
    await _load();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([_shots, _status]),
        builder: (context, _) => _build(context, _shots.value, _status.value),
      );

  Widget _build(BuildContext context, List<File> shots, String status) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  status.isNotEmpty ? status : '${shots.length} screenshot${shots.length == 1 ? '' : 's'}',
                  style: theme.typography.body.copyWith(color: p.textSecondary),
                ),
              ),
              GlassButton(label: 'Capture windows', icon: GlassIcons.photo, onPressed: _capture),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: shots.isEmpty
                ? Center(
                    child: Text(
                      'No screenshots yet.\nOpen an app, then capture it here.',
                      textAlign: TextAlign.center,
                      style: theme.typography.title3.copyWith(color: p.textSecondary),
                    ),
                  )
                : GridView.builder(
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 260, mainAxisSpacing: 12, crossAxisSpacing: 12),
                    itemCount: shots.length,
                    itemBuilder: (context, i) => ClipRRect(
                      borderRadius: BorderRadius.circular(theme.radii.card),
                      child: Image.file(shots[i], fit: BoxFit.cover, cacheWidth: 400),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Files: what the app keeps in its own folder (settings, keys by name only,
/// logs, screenshots), with sizes. Read only.
class FilesPanel extends StatefulWidget {
  const FilesPanel({super.key, required this.dir});
  final Directory dir;

  @override
  State<FilesPanel> createState() => _FilesPanelState();
}

class _FilesPanelState extends State<FilesPanel> {
  List<FileSystemEntity> _items = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final items = <FileSystemEntity>[];
    if (await widget.dir.exists()) {
      await for (final e in widget.dir.list()) {
        items.add(e);
      }
    }
    items.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    if (mounted) setState(() => _items = items);
  }

  static String _size(int b) => b < 1024
      ? '$b B'
      : b < 1024 * 1024
          ? '${(b / 1024).toStringAsFixed(1)} KB'
          : '${(b / 1024 / 1024).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final rows = <Widget>[
      for (final e in _items)
        GlassListRow(
          label: e.uri.pathSegments.where((s) => s.isNotEmpty).last,
          detail: e is File ? _size(e.lengthSync()) : 'folder',
          detailTrailing: true,
          chevron: false,
        ),
    ];
    return StereoScroll(
      slot: 'files',
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 40),
              child: Text('The app folder is empty.', textAlign: TextAlign.center, style: theme.typography.title3.copyWith(color: theme.palette.textSecondary)),
            )
          else
            GlassListCard(rows: rows, spacing: 24),
        ],
      ),
    );
  }
}

/// Keyboard: one field to try the glass keyboard (pinch the field, type).
class KeyboardTestPanel extends StatelessWidget {
  const KeyboardTestPanel({super.key});

  /// Shared by the two eye copies.
  static final TextEditingController controller = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Pinch the field to bring up the keyboard.', style: theme.typography.body.copyWith(color: theme.palette.textSecondary)),
          const SizedBox(height: 16),
          GlassTextField(controller: controller, placeholder: 'Type here', leadingIcon: GlassIcons.keyboard, id: 'keyboard-test'),
          const SizedBox(height: 16),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, v, _) => Text('${v.text.characters.length} characters', style: theme.typography.footnote.copyWith(color: theme.palette.textSecondary)),
          ),
        ],
      ),
    );
  }
}

/// Select a fully virtual panorama or the live room, with the existing
/// room-dim controls in passthrough mode.
class EnvironmentsPanel extends StatelessWidget {
  const EnvironmentsPanel({super.key, required this.settings});

  final ShellSettings settings;

  /// 0 the room as the camera sees it, up to 0.75 dimmed. Read by EyeView.
  static final ValueNotifier<double> roomDim = ValueNotifier<double>(0);

  static const List<(String, double)> choices = [('Passthrough', 0), ('Dim room', 0.4), ('Dark room', 0.75)];

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    return AnimatedBuilder(
      animation: Listenable.merge([settings, roomDim]),
      builder: (context, _) => StereoScroll(
        slot: 'environments',
        builder: (context, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            GlassListCard(
              spacing: 16,
              rows: [
                for (final (label, v) in choices)
                  GlassListRow(
                    label: label,
                    chevron: false,
                    onTap: () {
                      roomDim.value = v;
                      settings.selectEnvironment('camera');
                    },
                    hoverKey: 'environments/$label',
                    trailing: settings.cameraVisible && roomDim.value == v
                        ? GlassIcon(GlassIcons.check, size: 20, color: theme.palette.blue)
                        : const SizedBox(width: 20),
                  ),
                for (final mode in ShellSettings.environmentModes.skip(1))
                  GlassListRow(
                    label: ShellSettings.environmentLabels[mode]!,
                    chevron: false,
                    onTap: () {
                      roomDim.value = 0;
                      settings.selectEnvironment(mode);
                    },
                    hoverKey: 'environments/$mode',
                    trailing: settings.environmentMode == mode
                        ? GlassIcon(GlassIcons.check, size: 20, color: theme.palette.blue)
                        : const SizedBox(width: 20),
                  ),
              ],
            ),
            Text('Virtual environments replace the room view while hand and head tracking remain active. Use native stereo.',
                style: theme.typography.footnote.copyWith(color: theme.palette.textSecondary)),
          ],
        ),
      ),
    );
  }
}
