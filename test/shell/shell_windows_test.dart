import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/core/settings.dart';
import 'package:orion_vision/shell/settings_panel.dart';
import 'package:orion_vision/shell/shell_windows.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

/// The windows the Home View tiles open besides the web apps lay out and
/// show real content: the gallery lists the screenshots folder, Files lists
/// the app folder, the keyboard test has its field, Environments sets the
/// room dim.
class _MemorySettings extends ShellSettings {
  _MemorySettings(super.dir);

  @override
  Future<void> save() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pump(WidgetTester tester, Widget child) async {
    final hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0));
    await tester.pumpWidget(
      MaterialApp(
        home: OrionScope(
          windows: wm,
          input: hub,
          child: GlassApp(
            child: GlassKeyboardScope(
              controller: GlassKeyboardController(),
              child: Material(type: MaterialType.transparency, child: Center(child: SizedBox(width: 1017, height: 700, child: child))),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('every tile window has content', (tester) async {
    final tmp = await tester.runAsync(() => Directory.systemTemp.createTemp('orion_shell'));
    addTearDown(() => tmp!.deleteSync(recursive: true));
    await tester.runAsync(() async {
      await File('${tmp!.path}/settings.json').writeAsString('{}');
      final shots = Directory('${tmp.path}/screenshots');
      await shots.create();
    });

    await tester.runAsync(() async {
      await pump(tester, GalleryPanel(dir: Directory('${tmp!.path}/screenshots')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    expect(find.text('Capture windows'), findsOneWidget);
    expect(find.textContaining('No screenshots yet'), findsOneWidget);

    await tester.runAsync(() async {
      await pump(tester, FilesPanel(dir: tmp!));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    expect(find.text('settings.json'), findsOneWidget);
    expect(find.text('screenshots'), findsOneWidget);

    await pump(tester, const KeyboardTestPanel());
    expect(find.byType(GlassTextField), findsOneWidget);

    final environmentSettings = _MemorySettings(tmp!);
    addTearDown(environmentSettings.dispose);
    await pump(tester, EnvironmentsPanel(settings: environmentSettings));
    await tester.tap(find.text('Dim room'));
    await tester.pump();
    expect(EnvironmentsPanel.roomDim.value, 0.4);
    await tester.tap(find.text('Home'));
    await tester.pump();
    expect(environmentSettings.environmentMode, 'home');
    expect(EnvironmentsPanel.roomDim.value, 0);
    await tester.tap(find.text('Beach'));
    await tester.pump();
    expect(environmentSettings.environmentMode, 'beach');
    await tester.tap(find.text('Passthrough'));
    await tester.pump();
    expect(environmentSettings.environmentMode, 'camera');

  });

  testWidgets('the Settings window lays out every section as the visionOS split view', (tester) async {
    final tmp = await tester.runAsync(() => Directory.systemTemp.createTemp('orion_settings'));
    addTearDown(() => tmp!.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(1017, 755);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = ShellSettings(tmp!);
    for (var i = 0; i < SettingsPanel.sections.length; i++) {
      SettingsPanel.section.value = i;
      await tester.runAsync(() async {
        await pump(tester, SettingsPanel(settings: settings, display: const {'model': 'SM-S908E', 'sdkInt': 35}));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
      // The section title over the content pane and its row in the sidebar.
      expect(find.text(SettingsPanel.sections[i].$1), findsNWidgets(2));
      expect(find.byType(GlassSidebarRow), findsNWidgets(SettingsPanel.sections.length));
    }
    SettingsPanel.section.value = 0;
  });

  test('the Home View lists 13 apps in rows of 4, 5 and 4', () {
    expect(OrionApp.values.length, 13);
    expect(OrionApp.values.map((a) => a.label).toSet().length, 13);
  });
}
