import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orion_assistant/orion_assistant.dart';
import 'package:orion_glass/orion_glass.dart';

/// Screenshot of the assistant panel after one scripted command, and in the
/// no-key state. Regenerate with `flutter test --update-goldens`.
Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader('packages/orion_glass/$family');
    for (final f in files) {
      final bytes = File('../orion_glass/fonts/$f').readAsBytesSync();
      loader.addFont(Future<ByteData>.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }

  await load('Inter', <String>['Inter-Variable.ttf']);
  await load('Playfair Display', <String>['PlayfairDisplay-Variable.ttf']);
}

Widget _page(OrionAssistant a) => GlassApp(
      child: Stack(
        children: <Widget>[
          const Positioned.fill(child: DemoRoom()),
          Center(child: AssistantPanel(assistant: a, onClose: () {}, onOpenSetup: () {})),
        ],
      ),
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 60; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('panel after a command', (tester) async {
    tester.view.physicalSize = const Size(900, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // The transcript a scripted "open Instagram and scroll the reels" leaves
    // behind (see demo_scenario_test.dart); filled directly so the widget
    // test needs no real async work.
    final a = OrionAssistant(windows: FakeWindowManager(), keyProvider: () async => 'k', httpClient: MockClient((_) async => http.Response('', 500)));
    await a.initialize();
    a.transcript.addAll(<TranscriptEntry>[
      TranscriptEntry(TranscriptKind.user, 'Orion, open Instagram and scroll the reels'),
      TranscriptEntry(TranscriptKind.orion, 'Opening Instagram reels.'),
      TranscriptEntry(TranscriptKind.action, 'Opened Instagram'),
      TranscriptEntry(TranscriptKind.action, 'Scrolled instagram down'),
      TranscriptEntry(TranscriptKind.orion, 'Here is the next reel.'),
    ]);
    await tester.pumpWidget(_page(a));
    await _settle(tester);
    await expectLater(find.byType(AssistantPanel), matchesGoldenFile('goldens/panel_after_command.png'));
  });

  testWidgets('panel without a key', (tester) async {
    tester.view.physicalSize = const Size(900, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final a = OrionAssistant(windows: FakeWindowManager(), keyProvider: () async => null, httpClient: MockClient((_) async => http.Response('', 500)));
    await a.initialize();
    await tester.pumpWidget(_page(a));
    await _settle(tester);
    await expectLater(find.byType(AssistantPanel), matchesGoldenFile('goldens/panel_no_key.png'));
  });
}
