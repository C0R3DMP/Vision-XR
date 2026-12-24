import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/shell/scene.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/settings.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/core/viewer_settings.dart';
import 'package:orion_vision/shell/comfort.dart';
import 'package:orion_vision/shell/comfort_section.dart';
import 'package:orion_vision/shell/developer_section.dart';
import 'package:orion_vision/shell/headset_fit.dart';
import 'package:orion_vision/shell/notes_panel.dart';
import 'package:orion_vision/shell/settings_panel.dart';
import 'package:orion_vision/shell/shell_windows.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

/// Every Settings section, and every other shell window with text, laid out
/// at the size the shell gives it (WindowSpec.nominalSize) and at a narrow
/// resize: no overflow error, no text clipped without an ellipsis, no text
/// under a switch or a button. Goldens of each Settings section at its
/// nominal size go to test/shell/goldens/settings_*.png.
///
/// Run `flutter test --update-goldens test/shell/settings_layout_test.dart`.
Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader('packages/orion_glass/$family');
    for (final f in files) {
      loader.addFont(Future<ByteData>.value(ByteData.view(File('packages/orion_glass/fonts/$f').readAsBytesSync().buffer)));
    }
    await loader.load();
  }

  await load('Inter', <String>['Inter-Variable.ttf']);
  await load('Noto Sans Arabic', <String>['NotoSansArabic-Variable.ttf']);
}

/// Fails on text that does not fit and is not ended by an ellipsis, and on
/// text that lies under a switch or a button it is not part of.
void expectTextFits(WidgetTester tester, String where) {
  final paragraphs = <RenderParagraph>[];
  void visit(RenderObject o) {
    if (o is RenderParagraph && o.attached && o.hasSize) paragraphs.add(o);
    o.visitChildren(visit);
  }

  visit(tester.binding.rootElement!.renderObject!);
  for (final p in paragraphs) {
    final text = p.text.toPlainText();
    if (text.trim().isEmpty) continue;
    final ellipsis = p.overflow == TextOverflow.ellipsis || p.overflow == TextOverflow.fade;
    expect(p.didExceedMaxLines && !ellipsis, isFalse, reason: '$where: "$text" has more lines than it may show and no ellipsis');
    final oneLine = !p.softWrap || p.maxLines == 1;
    if (oneLine && !ellipsis) {
      final natural = p.getMaxIntrinsicWidth(double.infinity);
      expect(natural, lessThanOrEqualTo(p.size.width + 0.5), reason: '$where: "$text" is ${natural.toStringAsFixed(1)} wide in a ${p.size.width.toStringAsFixed(1)} box');
    }
  }
  final controls = <Rect>[
    for (final e in find.byType(GlassSwitch).evaluate()) _rectOf(e),
    for (final e in find.byType(GlassButton).evaluate()) _rectOf(e),
  ];
  for (final p in paragraphs) {
    final text = p.text.toPlainText();
    if (text.trim().isEmpty) continue;
    final r = MatrixUtils.transformRect(p.getTransformTo(null), Offset.zero & p.size);
    // The ink of the text: its laid out lines, not the whole box it was given.
    final ink = Rect.fromLTWH(r.left, r.top, p.getMaxIntrinsicWidth(double.infinity).clamp(0.0, r.width), r.height);
    for (final c in controls) {
      if (c.contains(ink.center)) continue; // the control's own label
      expect(ink.intersect(c).width > 1 && ink.intersect(c).height > 1, isFalse, reason: '$where: "$text" lies under a control at $c');
    }
  }
}

Rect _rectOf(Element e) {
  final box = e.renderObject! as RenderBox;
  return MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);

  Future<void> pumpWindow(WidgetTester tester, Size size, Widget content, {String? title, GlassThemeData? theme}) async {
    final hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0));
    tester.view.physicalSize = size + const Offset(80, 120);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: OrionScope(
          windows: wm,
          input: hub,
          child: GlassApp(
            theme: theme,
            child: GlassKeyboardScope(
              controller: GlassKeyboardController(),
              child: Material(
                type: MaterialType.transparency,
                child: Stack(
                  children: [
                    const Positioned.fill(child: DemoRoom()),
                    Positioned(
                      left: 40,
                      top: 30,
                      child: GlassWindow(size: size, title: title, showBar: false, resizable: false, child: content),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  late Directory tmp;
  late ShellSettings settings;
  setUp(() async {
    // A fixed name: the paths shown in the goldens must not change per run.
    tmp = Directory('${Directory.systemTemp.path}/orion_settings_layout');
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    tmp.createSync();
    settings = ShellSettings(tmp);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
    SettingsPanel.section.value = 0;
  });

  const display = {'model': 'SM-S908E', 'sdkInt': 35, 'widthPx': 3088, 'heightPx': 1440, 'xdpi': 500.0, 'refreshHz': 120};

  Widget panel() => SettingsPanel(
        settings: settings,
        display: display,
        shizukuStatus: () => const {'installed': true, 'running': false},
        // Both keys saved, as after the first-start setup.
      );

  // Structural assertions are independent of pixel references. A stale or
  // absent PNG must not prevent later Settings pages from being exercised.
  final settingsNominal = ShellWindows.settingsNominal;
  Future<void> pumpSection(WidgetTester tester, Size size, int index, {GlassThemeData? theme}) async {
    SettingsPanel.section.value = index;
    await tester.runAsync(() async {
      await pumpWindow(tester, size, panel(), theme: theme);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    for (var f = 0; f < 70; f++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.takeException(), isNull);
  }

  Future<void> pumpToSection(WidgetTester tester, Size size, String label, {GlassThemeData? theme}) async {
    final target = SettingsPanel.sections.indexWhere((section) => section.$1 == label);
    expect(target, greaterThanOrEqualTo(0), reason: 'Missing Settings section $label');
    // Preserve the original order and animation history for golden screenshots.
    for (var i = 0; i <= target; i++) {
      await pumpSection(tester, size, i, theme: theme);
    }
  }

  for (final size in <Size>[settingsNominal, const Size(560, 520), const Size(420, 480)]) {
    testWidgets('Settings at ${size.width.toInt()} x ${size.height.toInt()}: every section fits', (tester) async {
      addTearDown(tester.view.reset);
      for (var i = 0; i < SettingsPanel.sections.length; i++) {
        await pumpSection(tester, size, i);
        expectTextFits(tester, 'Settings ${SettingsPanel.sections[i].$1} at $size');
      }
    });
  }

  // Assert every remaining named reference independently. The old narrow
  // positional index 0 referred to Assistant; Display has no narrow PNG.
  // Display still receives the structural fit test at 420 x 480 above.
  const remainingPages = <String>['Display', 'Hands', 'Apps', 'About'];
  for (final label in remainingPages) {
    testWidgets('Settings $label nominal golden', (tester) async {
      addTearDown(tester.view.reset);
      await pumpToSection(tester, settingsNominal, label);
      await expectLater(find.byType(Stack).first, matchesGoldenFile('goldens/settings_${label.toLowerCase()}.png'));
    });
  }
  testWidgets('Settings Apps narrow golden', (tester) async {
    addTearDown(tester.view.reset);
    await pumpToSection(tester, const Size(420, 480), 'Apps');
    await expectLater(find.byType(Stack).first, matchesGoldenFile('goldens/settings_narrow_apps.png'));
  });

  testWidgets('the checker catches clipped text and text under a switch', (tester) async {
    addTearDown(tester.view.reset);
    await pumpWindow(
      tester,
      const Size(300, 200),
      const Row(children: [SizedBox(width: 120, child: Text('A label far too long for its box', maxLines: 1, softWrap: false))]),
    );
    expect(() => expectTextFits(tester, 'clipped'), throwsA(isA<TestFailure>()));
    await pumpWindow(
      tester,
      const Size(300, 200),
      Stack(children: [
        const Positioned(left: 20, top: 20, child: Text('Under the switch')),
        Positioned(left: 40, top: 8, child: GlassSwitch(value: true, onChanged: (_) {})),
      ]),
    );
    expect(() => expectTextFits(tester, 'overlap'), throwsA(isA<TestFailure>()));
  });

  testWidgets('a section added by another part of the app lays out the same way', (tester) async {
    addTearDown(tester.view.reset);
    SettingsPanel.register(SettingsSection(
      label: 'Headset fit',
      icon: GlassIcons.eye,
      color: const Color(0xFF64D2FF),
      build: (context, r) => [
        r.card([
          r.slider('Lens distance 62.0 mm (the distance between the lens centres)', 62, 55, 75, 40, (_) {}),
          r.info('Screen per eye', detail: '60.1 mm wide, 1181 px; the viewer measured on the S22 Ultra'),
          r.toggle('Show the alignment grid while fitting the headset', false, (_) {}, save: false),
        ]),
      ],
    ));
    addTearDown(() => SettingsPanel.extra.removeWhere((e) => e.label == 'Headset fit'));
    SettingsPanel.section.value = SettingsPanel.sections.length - 1;
    for (final size in <Size>[settingsNominal, const Size(420, 480)]) {
      await tester.runAsync(() async {
        await pumpWindow(tester, size, panel());
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      for (var f = 0; f < 70; f++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      expectTextFits(tester, 'Headset fit at $size');
    }
  });

  testWidgets('Natural scale Inspect keeps the original projection and optics', (tester) async {
    addTearDown(tester.view.reset);
    final v=ViewerSettings(tmp);
    final before=v.toJson();
    SceneGeometry scene()=>SceneGeometry(eyeSize:const Size(400,360), viewer:v.profile,
      screen:const ScreenGeometry(sizeLogical:Size(800,360),pixelRatio:3,xdpi:410),
      stereo:true,cameraAspect:16/9,cameraHfovDeg:75,fillPassthrough:true);
    final old=scene();
    HeadsetFit.register(v,scene,report:() async=>cameraFacts(
      {'mode':'arcore','tracking':'tracking','cameraId':'0','uvBounds':[0,0,1,1]},
      {'cameras':[{'facing':'back','id':'2','logicalOf':'0'}]}, {'0'}));
    addTearDown(()=>SettingsPanel.extra.removeWhere((e)=>e.label==HeadsetFit.label));
    SettingsPanel.section.value=SettingsPanel.sections.length-1;
    await tester.runAsync(() async {
      await pumpWindow(tester,settingsNominal,panel());
      await Future<void>.delayed(const Duration(milliseconds:30));
    });
    for(var f=0;f<45;f++){await tester.pump(const Duration(milliseconds:16));}
    await tester.tap(find.widgetWithText(GlassButton,'Inspect'));
    await tester.pumpAndSettle();
    expect(find.textContaining('physical of 0'),findsOneWidget);
    expect(find.textContaining('ARCore · tracking'),findsOneWidget);
    expect(v.toJson(),before);
    for(final side in [true,false]){
      expect(scene().cameraRect(side),old.cameraRect(side));
      expect(scene().warp(side)!.uniforms(old.eyeSize),old.warp(side)!.uniforms(old.eyeSize));
    }
    expect(scene().focalPx,old.focalPx);
    expect(scene().uiPxPerPt,old.uiPxPerPt);
    expect(cameraFacts({'mode':'camerax'},{},{}).first,contains('rotation only'));
  });

  testWidgets('the real Headset fit page lays out the same way', (tester) async {
    addTearDown(tester.view.reset);
    HeadsetFit.register(ViewerSettings(tmp), () => null);
    addTearDown(() => SettingsPanel.extra.removeWhere((e) => e.label == HeadsetFit.label));
    SettingsPanel.section.value = SettingsPanel.sections.length - 1;
    for (final size in <Size>[settingsNominal, const Size(420, 480)]) {
      await tester.runAsync(() async {
        await pumpWindow(tester, size, panel());
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      for (var f = 0; f < 70; f++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Lens spacing'), findsOneWidget);
      expectTextFits(tester, 'Headset fit at $size');
    }
  });

  testWidgets('the Developer page lays out and its switches act', (tester) async {
    addTearDown(tester.view.reset);
    var native = false, snaps = true, model = 'full', force = -1;
    var sync = 'warp', clock = 'auto', filter = 'new', push = true, gain = 4.0, gate = 'normal', resets = 0;
    var pinch = 'normal';
    DeveloperSection.registerWith(DeveloperControls(
      native: () => native,
      nativeState: () => native ? 'running' : 'off',
      setNative: (v) => native = v,
      snapshots: () => snaps,
      setSnapshots: (v) => snaps = v,
      handsModel: () => model,
      setHandsModel: (m) => model = m,
      forceStep: () => force,
      step: () => 1,
      setForceStep: (s) => force = s,
      sync: () => sync,
      setSync: (v) => sync = v,
      camClock: () => clock,
      setCamClock: (v) => clock = v,
      rayFilter: () => filter,
      setRayFilter: (v) => filter = v,
      push: () => push,
      setPush: (v) => push = v,
      pushGain: () => gain,
      setPushGain: (g) => gain = g,
      gate: () => gate,
      setGate: (g) => gate = g,
      reset: () => resets++,
      pinchSensitivity: () => pinch,
      setPinchSensitivity: (v) => pinch = v,
    ));
    addTearDown(() => SettingsPanel.extra.removeWhere((e) => e.label == DeveloperSection.label));
    SettingsPanel.section.value = SettingsPanel.sections.indexWhere((e) => e.$1 == DeveloperSection.label);
    for (final size in <Size>[settingsNominal, const Size(420, 480)]) {
      await tester.runAsync(() async {
        await pumpWindow(tester, size, panel());
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      for (var f = 0; f < 70; f++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      expect(find.textContaining('60 Hz compositor'), findsOneWidget);
      expect(find.textContaining('Window snapshots'), findsOneWidget);
      for (final label in ['Head sync', 'Camera clock', 'World windows wait', 'Previous hand smoothing', 'Pinch sensitivity', 'Hand model on', 'Grab depth gain 4.0']) {
        expect(find.textContaining(label), findsOneWidget, reason: label);
      }
      expectTextFits(tester, 'Developer at $size');
    }
    // A choice shows its value and moves to the next one on a tap.
    expect(find.text('warp'), findsOneWidget);
    expect(DeveloperSection.next(const ['warp', 'smooth', 'frame'], 'frame'), 'warp');
    // Holding the quality step shows the step slider.
    final quality = find.byType(GlassSwitch).last;
    await tester.ensureVisible(quality);
    await tester.pump();
    await tester.tap(quality);
    for (var f = 0; f < 30; f++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(force, 1);
    expect(find.textContaining('Quality step 1'), findsOneWidget);
  });

  testWidgets('the other shell windows fit at their size', (tester) async {
    addTearDown(tester.view.reset);
    final shots = Directory('${tmp.path}/screenshots')..createSync();
    File('${tmp.path}/a_file_with_a_very_long_name_that_should_end_in_an_ellipsis_not_overlap.json').writeAsStringSync('{}');
    final windows = <(String, Size, Widget, String?)>[
      ('Photos', ShellWindows.photosNominal, GalleryPanel(dir: shots), 'Photos'),
      ('Files', ShellWindows.filesNominal, FilesPanel(dir: tmp), 'Files'),
      ('Keyboard', ShellWindows.keyboardNominal, const KeyboardTestPanel(), 'Keyboard'),
      ('Environments', ShellWindows.environmentsNominal, EnvironmentsPanel(settings: settings), 'Environments'),
      ('Notes', const Size(450, 550), const NotesPanel(), 'Notes'),
    ];
    for (final (name, size, content, title) in windows) {
      await tester.runAsync(() async {
        await pumpWindow(tester, size, content, title: title);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      for (var f = 0; f < 70; f++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      expectTextFits(tester, name);
    }
  });

  // The app draws with the comfort theme (capped whites, Inter's Text optical
  // size, +40 weight): every page must still fit with its wider letters.
  final comfortTheme = ComfortSettings.themeFor(brightness: ComfortSettings.defaultBrightness, legibleText: true);
  void registerComfortSections() {
    ComfortSection.register(ComfortSettings(null));
    HeadsetFit.register(ViewerSettings(tmp), () => null);
    addTearDown(() => SettingsPanel.extra.removeWhere((e) => e.label == ComfortSection.label || e.label == HeadsetFit.label));
  }

  for (final size in <Size>[settingsNominal, const Size(420, 480)]) {
    testWidgets('Settings at ${size.width.toInt()} x ${size.height.toInt()} with legible text: every section fits', (tester) async {
      addTearDown(tester.view.reset);
      registerComfortSections();
      for (var i = 0; i < SettingsPanel.sections.length; i++) {
        await pumpSection(tester, size, i, theme: comfortTheme);
        expectTextFits(tester, 'Settings ${SettingsPanel.sections[i].$1} at $size, legible text');
      }
    });
  }
  testWidgets('Settings Comfort nominal golden with legible text', (tester) async {
    addTearDown(tester.view.reset);
    registerComfortSections();
    await pumpToSection(tester, settingsNominal, ComfortSection.label, theme: comfortTheme);
    await expectLater(find.byType(Stack).first, matchesGoldenFile('goldens/settings_comfort.png'));
  });
}
