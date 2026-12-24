import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orion_assistant/orion_assistant.dart';

/// The demo scenario against a scripted stream (no key needed):
///   1. "Orion, open Instagram and scroll the reels"
///   2. "open YouTube and search for lo-fi"
///   3. "type my email in this field"
///   4. "close this window"
/// It checks the actions the shell would receive and records each step's
/// latency to test/demo_scenario.jsonl. The same four commands run live in
/// test/live_latency_test.dart once the key file exists.
String sse(List<Map<String, Object?>> blocks, {String stopReason = 'end_turn'}) {
  final b = StringBuffer();
  void ev(String type, Map<String, Object?> data) {
    b.write('event: $type\ndata: ${jsonEncode(<String, Object?>{'type': type, ...data})}\n\n');
  }

  ev('message_start', <String, Object?>{
    'message': <String, Object?>{
      'id': 'msg',
      'model': 'claude-sonnet-5-5',
      'usage': <String, Object?>{'input_tokens': 1400, 'cache_read_input_tokens': 1300, 'output_tokens': 1},
    },
  });
  for (var i = 0; i < blocks.length; i++) {
    final blk = blocks[i];
    if (blk['type'] == 'text') {
      ev('content_block_start', <String, Object?>{'index': i, 'content_block': <String, Object?>{'type': 'text', 'text': ''}});
      ev('content_block_delta', <String, Object?>{'index': i, 'delta': <String, Object?>{'type': 'text_delta', 'text': blk['text']}});
    } else {
      ev('content_block_start', <String, Object?>{
        'index': i,
        'content_block': <String, Object?>{'type': 'tool_use', 'id': blk['id'], 'name': blk['name'], 'input': <String, Object?>{}},
      });
      ev('content_block_delta', <String, Object?>{'index': i, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': jsonEncode(blk['input'])}});
    }
    ev('content_block_stop', <String, Object?>{'index': i});
  }
  ev('message_delta', <String, Object?>{'delta': <String, Object?>{'stop_reason': stopReason}, 'usage': <String, Object?>{'output_tokens': 60}});
  ev('message_stop', <String, Object?>{});
  return b.toString();
}

Map<String, Object?> tool(String id, String name, Map<String, Object?> input) =>
    <String, Object?>{'type': 'tool_use', 'id': id, 'name': name, 'input': input};

final Uint8List tinyJpeg = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xD9]);

/// The script: what the model would answer, keyed by the wearer's text and
/// the round within that command.
List<Map<String, Object?>> script(String command, int round, {String stop = 'end_turn'}) {
  if (command.contains('Instagram')) {
    return round == 0
        ? <Map<String, Object?>>[
            tool('a1', 'say', <String, Object?>{'text': 'Opening Instagram reels.'}),
            tool('a2', 'open_app', <String, Object?>{'name': 'instagram', 'layout': 'standard', 'query': ''}),
          ]
        : <Map<String, Object?>>[
            tool('a3', 'scroll', <String, Object?>{'id': 'instagram', 'direction': 'down', 'amount': 1}),
            tool('a4', 'say', <String, Object?>{'text': 'Here is the next reel.'}),
          ];
  }
  if (command.contains('YouTube')) {
    return switch (round) {
      // The big screen opens straight on the results; the first video
      // is tapped from the screenshot and plays filling the window.
      0 => <Map<String, Object?>>[
          tool('b1', 'say', <String, Object?>{'text': 'Opening YouTube and searching for lo-fi.'}),
          tool('b2', 'open_app', <String, Object?>{'name': 'youtube', 'layout': 'wide_video', 'query': 'lo-fi'}),
        ],
      1 => <Map<String, Object?>>[tool('b3', 'tap', <String, Object?>{'id': 'youtube', 'x': 0.3, 'y': 0.4})],
      _ => <Map<String, Object?>>[tool('b6', 'say', <String, Object?>{'text': 'Lo-fi is playing.'})],
    };
  }
  if (command.contains('email')) {
    return round == 0
        ? <Map<String, Object?>>[
            tool('c1', 'type_text', <String, Object?>{'id': 'youtube', 'text': 'name@example.com'}),
          ]
        : <Map<String, Object?>>[tool('c2', 'say', <String, Object?>{'text': 'Typed your email.'})];
  }
  return round == 0
      ? <Map<String, Object?>>[
          tool('d1', 'close_window', <String, Object?>{'id': 'youtube'}),
          tool('d2', 'say', <String, Object?>{'text': 'Closed YouTube.'}),
        ]
      : <Map<String, Object?>>[];
}

void main() {
  test('demo scenario: four commands, actions and latency', () async {
    var round = 0;
    String current = '';
    final client = MockClient.streaming((req, bodyStream) async {
      final body = jsonDecode(await bodyStream.bytesToString()) as Map<String, Object?>;
      final msgs = body['messages'] as List;
      final first = (msgs.first['content'] as List).last['text'] as String;
      final cmd = first.replaceFirst('Wearer: ', '');
      if (cmd != current) {
        current = cmd;
        round = 0;
      }
      final blocks = script(cmd, round);
      final hasTools = blocks.any((b) => b['type'] == 'tool_use');
      final lastRound = cmd.contains('Instagram') ? 1 : cmd.contains('YouTube') ? 2 : cmd.contains('email') ? 1 : 1;
      final stop = hasTools && round < lastRound ? 'tool_use' : 'end_turn';
      round++;
      return http.StreamedResponse(Stream<List<int>>.value(utf8.encode(sse(blocks, stopReason: stop))), 200);
    });

    final wm = FakeWindowManager(shotProvider: (_) => tinyJpeg);
    final tts = FakeTextToSpeech();
    final log = TurnTimings();
    final a = OrionAssistant(windows: wm, keyProvider: () async => 'scripted', tts: tts, httpClient: client, log: log);

    final commands = <String>[
      'Orion, open Instagram and scroll the reels',
      'open YouTube and search for lo-fi',
      'type my email in this field',
      'close this window',
    ];
    for (final c in commands) {
      final r = await a.handleCommand(c);
      expect(r.error, isNull, reason: c);
      // ignore: avoid_print
      print('DEMO "$c": ${r.summary}; actions=${r.actions}');
    }

    expect(wm.calls, containsAllInOrder(<String>[
      'open instagram',
      'screenshot instagram',
      'scroll instagram 0.0 1.0',
      'open youtube wide_video "lo-fi"',
      'screenshot youtube',
      'tap youtube 0.30 0.40',
      'type youtube "name@example.com"',
      'close youtube',
    ]));
    expect(tts.spoken, <String>[
      '[en-US] Opening Instagram reels.',
      '[en-US] Here is the next reel.',
      '[en-US] Opening YouTube and searching for lo-fi.',
      '[en-US] Lo-fi is playing.',
      '[en-US] Typed your email.',
      '[en-US] Closed YouTube.',
    ]);
    expect(wm.windows.map((w) => w.id), <String>['instagram']);
    for (final r in log.records) {
      expect(r.firstActionMs, isNotNull, reason: r.command);
    }
    // ignore: avoid_print
    print('DEMO summary: ${log.summary}');
  });
}
