import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';

/// Renders the design system screenshots in test/goldens/.
///
/// Run `flutter test --update-goldens test/golden_test.dart` to regenerate.
Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader('packages/orion_glass/$family');
    for (final f in files) {
      final bytes = File('fonts/$f').readAsBytesSync();
      loader.addFont(Future<ByteData>.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }

  await load('Inter', <String>['Inter-Variable.ttf']);
  await load('Playfair Display', <String>['PlayfairDisplay-Variable.ttf', 'PlayfairDisplay-Italic-Variable.ttf']);
  await load('Noto Sans Arabic', <String>['NotoSansArabic-Variable.ttf']);
}

Future<void> _shot(WidgetTester tester, Widget page, String name, {Size size = const Size(1280, 800), double dpr = 1}) async {
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(page);
  // Let springs settle; the control bar pulse repeats only when active.
  for (var i = 0; i < 90; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  await expectLater(find.byType(GlassDemoPage), matchesGoldenFile('goldens/$name.png'));
}

void main() {
  setUpAll(_loadFonts);
  final clock = DateTime(2026, 11, 16, 9, 41);

  testWidgets('home view', (tester) async {
    await _shot(tester, GlassDemoPage(scene: DemoScene.home, clock: clock), 'home_dark');
  });

  testWidgets('window with ornaments, evening room', (tester) async {
    await _shot(tester, GlassDemoPage(clock: clock), 'window_dark');
  });

  testWidgets('window with ornaments, daylight room', (tester) async {
    await _shot(tester, GlassDemoPage(brightness: 1, clock: clock), 'window_light');
  });

  testWidgets('settings window, evening room', (tester) async {
    await _shot(tester, GlassDemoPage(scene: DemoScene.settings, clock: clock), 'settings_dark', size: const Size(1280, 900));
  });

  testWidgets('settings window, daylight room', (tester) async {
    await _shot(tester, GlassDemoPage(scene: DemoScene.settings, brightness: 1, clock: clock), 'settings_light', size: const Size(1280, 900));
  });

  testWidgets('two windows', (tester) async {
    await _shot(tester, GlassDemoPage(secondWindow: true, clock: clock), 'two_windows_dark');
  });

  testWidgets('sheet over the window', (tester) async {
    await _shot(tester, GlassDemoPage(showSheet: true, clock: clock), 'sheet_dark');
  });

  testWidgets('keyboard english', (tester) async {
    await _shot(tester, GlassDemoPage(showKeyboard: true, clock: clock, typed: 'Hello'), 'keyboard_en', size: const Size(1280, 1200));
  });

  testWidgets('keyboard arabic', (tester) async {
    await _shot(
      tester,
      GlassDemoPage(showKeyboard: true, keyboardLanguage: 'ar', clock: clock),
      'keyboard_ar',
      size: const Size(1280, 1200),
    );
  });

  testWidgets('elements on a flat backdrop', (tester) async {
    await _shot(tester, GlassDemoPage(scene: DemoScene.elements, clock: clock), 'elements');
  });

  testWidgets('control center', (tester) async {
    await _shot(tester, GlassDemoPage(scene: DemoScene.controlCenter, clock: clock), 'control_center');
  });

  testWidgets('elements at 2x', (tester) async {
    await _shot(tester, GlassDemoPage(scene: DemoScene.elements, clock: clock), 'elements_2x', dpr: 2);
  });

  testWidgets('hover and press states', (tester) async {
    final gaze = GazeController();
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GlassDemoPage(clock: clock, gaze: gaze));
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    // Rest the gaze on the Open sheet button (a bordered button, so the
    // hover brightening shows).
    final save = tester.getCenter(find.text('Open sheet'));
    gaze.update(position: save);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await expectLater(find.byType(GlassDemoPage), matchesGoldenFile('goldens/hover_dark.png'));
  });
}
