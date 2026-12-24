import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orion_assistant/orion_assistant.dart';

import 'demo_scenario_test.dart' show sse, tool, tinyJpeg;

/// YouTube's two shapes: "open YouTube" is the big 16:9 screen, "open
/// YouTube Shorts" the vertical feed, "play lofi on YouTube" the big screen
/// opened on the search results with the first video tapped. Scripted
/// streams stand in for the model (no key): these tests prove the tool, the
/// prompt and the loop carry the layout to the window port, and that the
/// loop corrects a wrong layout against the name. Whether the live model
/// picks the right layout is the live harness's job (it needs the key).
void main() {
  group('the prompt and the tool teach the difference', () {
    test('open_app takes a layout (required) and an optional query', () {
      final open = clientTools.firstWhere((t) => t['name'] == 'open_app');
      final schema = open['input_schema']! as Map<String, Object?>;
      final props = schema['properties']! as Map<String, Object?>;
      expect((props['layout']! as Map)['enum'], <String>['wide_video', 'vertical_shorts', 'standard']);
      expect(props.containsKey('query'), isTrue);
      expect(schema['required'], <String>['name', 'layout', 'query']);
      expect(validateToolInput('open_app', <String, Object?>{'name': 'youtube', 'layout': 'wide_video', 'query': 'lofi'}), isNull);
      expect(validateToolInput('open_app', <String, Object?>{'name': 'youtube', 'layout': 'tv', 'query': ''}), contains('layout must be one of'));
      expect(validateToolInput('open_app', <String, Object?>{'name': 'youtube'}), 'missing layout');
    });

    test('the system prompt names both shapes and the play path', () {
      expect(orionSystemPrompt, contains('youtube (YouTube on the big screen), shorts (YouTube Shorts)'));
      expect(orionSystemPrompt, contains('open_app youtube with layout wide_video'));
      expect(orionSystemPrompt, contains('open_app youtube with layout vertical_shorts'));
      expect(orionSystemPrompt, contains('Never open Shorts unless the wearer says shorts'));
      expect(orionSystemPrompt, contains('layout wide_video, query the words to search'));
    });
  });

  group('the loop keeps the shapes apart even when the layout is wrong', () {
    final cases = <(String, String?, String?, String)>[
      ('youtube', 'wide_video', 'youtube', 'wide_video'),
      ('youtube', 'standard', 'youtube', 'wide_video'),
      ('youtube', 'vertical_shorts', 'youtube', 'vertical_shorts'),
      ('youtube shorts', 'wide_video', 'youtube', 'vertical_shorts'),
      ('shorts', 'standard', 'youtube', 'vertical_shorts'),
      ('video', 'standard', 'video', 'wide_video'),
      ('instagram', 'standard', 'instagram', 'standard'),
      ('instagram', null, 'instagram', 'standard'),
      ('https://vimeo.com/123', 'wide_video', null, 'wide_video'),
      ('docs', 'nonsense', 'docs', 'standard'),
    ];
    for (final (name, layout, appId, want) in cases) {
      test('"$name" with $layout opens $want', () => expect(resolveLayout(name, layout, appId: appId), want));
    }
  });

  group('scripted commands reach the window port with their layout', () {
    /// The model's answer for each command, round by round.
    List<Map<String, Object?>> model(String command, int round) {
      final c = command.toLowerCase();
      if (c.contains('play lofi')) {
        return switch (round) {
          0 => <Map<String, Object?>>[
              tool('p1', 'open_app', <String, Object?>{'name': 'youtube', 'layout': 'wide_video', 'query': 'lofi'}),
            ],
          1 => <Map<String, Object?>>[tool('p2', 'tap', <String, Object?>{'id': 'youtube', 'x': 0.3, 'y': 0.4})],
          _ => <Map<String, Object?>>[tool('p3', 'say', <String, Object?>{'text': '[warm] Lofi is playing.'})],
        };
      }
      if (c.contains('shorts')) {
        return round == 0
            ? <Map<String, Object?>>[tool('s1', 'open_app', <String, Object?>{'name': 'youtube', 'layout': 'vertical_shorts', 'query': ''})]
            : <Map<String, Object?>>[tool('s2', 'say', <String, Object?>{'text': '[calm] Here are the shorts.'})];
      }
      return round == 0
          ? <Map<String, Object?>>[tool('y1', 'open_app', <String, Object?>{'name': 'youtube', 'layout': 'wide_video', 'query': ''})]
          : <Map<String, Object?>>[tool('y2', 'say', <String, Object?>{'text': '[warm] YouTube is up.'})];
    }

    Future<(FakeWindowManager, List<String>)> run(String command) async {
      var round = 0;
      final client = MockClient.streaming((req, body) async {
        await body.bytesToString();
        final blocks = model(command, round);
        final last = command.contains('play') ? 2 : 1;
        final stop = round < last ? 'tool_use' : 'end_turn';
        round++;
        return http.StreamedResponse(Stream<List<int>>.value(utf8.encode(sse(blocks, stopReason: stop))), 200);
      });
      final wm = FakeWindowManager(shotProvider: (_) => tinyJpeg);
      final a = OrionAssistant(windows: wm, keyProvider: () async => 'scripted', tts: FakeTextToSpeech(), httpClient: client);
      final r = await a.handleCommand(command);
      expect(r.error, isNull);
      return (wm, wm.calls);
    }

    test('"open YouTube" opens the big screen', () async {
      final (wm, calls) = await run('open YouTube');
      expect(calls.first, 'open youtube wide_video');
      expect(wm.windows.map((w) => w.id), <String>['youtube']);
    });

    test('"open YouTube Shorts" opens the vertical feed, its own window', () async {
      final (wm, calls) = await run('open YouTube Shorts');
      expect(calls.first, 'open shorts vertical_shorts');
      expect(wm.windows.map((w) => w.id), <String>['shorts']);
    });

    test('"play lofi on YouTube" opens the big screen on the results and taps the first video', () async {
      final (wm, calls) = await run('play lofi on YouTube');
      expect(calls, containsAllInOrder(<String>['open youtube wide_video "lofi"', 'screenshot youtube', 'tap youtube 0.30 0.40']));
      expect(wm.lastQuery['youtube'], 'lofi');
    });
  });
}
