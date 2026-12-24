import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orion_assistant/orion_assistant.dart';

/// Builds an SSE body for one assistant message with the given blocks.
String sse(List<Map<String, Object?>> blocks, {String stopReason = 'end_turn'}) {
  final b = StringBuffer();
  void ev(String type, Map<String, Object?> data) {
    b.write('event: $type\ndata: ${jsonEncode(<String, Object?>{'type': type, ...data})}\n\n');
  }

  ev('message_start', <String, Object?>{
    'message': <String, Object?>{
      'id': 'msg_1',
      'model': 'claude-sonnet-5-5',
      'usage': <String, Object?>{'input_tokens': 1200, 'cache_read_input_tokens': 900, 'output_tokens': 1},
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
      final json = jsonEncode(blk['input']);
      final half = json.length ~/ 2;
      ev('content_block_delta', <String, Object?>{'index': i, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': json.substring(0, half)}});
      ev('content_block_delta', <String, Object?>{'index': i, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': json.substring(half)}});
    }
    ev('content_block_stop', <String, Object?>{'index': i});
  }
  ev('message_delta', <String, Object?>{'delta': <String, Object?>{'stop_reason': stopReason}, 'usage': <String, Object?>{'output_tokens': 40}});
  ev('message_stop', <String, Object?>{});
  return b.toString();
}

Map<String, Object?> tool(String id, String name, Map<String, Object?> input) =>
    <String, Object?>{'type': 'tool_use', 'id': id, 'name': name, 'input': input};

Map<String, Object?> text(String t) => <String, Object?>{'type': 'text', 'text': t};

final Uint8List tinyJpeg = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xD9]);

void main() {
  test('opens an app, scrolls, speaks; results go back in one message', () async {
    final bodies = <Map<String, Object?>>[];
    var call = 0;
    final client = MockClient.streaming((req, bodyStream) async {
      final body = jsonDecode(await bodyStream.bytesToString()) as Map<String, Object?>;
      bodies.add(body);
      call++;
      final out = call == 1
          ? sse(<Map<String, Object?>>[
              tool('t1', 'open_app', <String, Object?>{'name': 'instagram', 'layout': 'standard', 'query': ''}),
              tool('t2', 'say', <String, Object?>{'text': 'Opening Instagram.'}),
            ], stopReason: 'tool_use')
          : sse(<Map<String, Object?>>[
              tool('t3', 'scroll', <String, Object?>{'id': 'instagram', 'direction': 'down', 'amount': 1}),
              tool('t4', 'say', <String, Object?>{'text': 'Next reel.'}),
            ], stopReason: call == 2 ? 'tool_use' : 'end_turn');
      if (call == 3) {
        return http.StreamedResponse(Stream<List<int>>.value(utf8.encode(sse(<Map<String, Object?>>[text('Done.')]))), 200);
      }
      return http.StreamedResponse(Stream<List<int>>.value(utf8.encode(out)), 200);
    });

    final wm = FakeWindowManager(shotProvider: (_) => tinyJpeg);
    final tts = FakeTextToSpeech();
    final a = OrionAssistant(
      windows: wm,
      keyProvider: () async => 'sk-test',
      tts: tts,
      httpClient: client,
    );
    final rec = await a.handleCommand('open instagram and show me the next reel');

    expect(rec.error, isNull);
    expect(wm.calls, containsAllInOrder(<String>['open instagram', 'screenshot instagram', 'scroll instagram 0.0 1.0']));
    // The closing text after the says goes to the transcript, not the speaker.
    expect(tts.spoken, <String>['[en-US] Opening Instagram.', '[en-US] Next reel.']);
    expect(a.transcript.last.text, 'Done.');
    expect(rec.firstActionMs, isNotNull);
    expect(rec.rounds, 3);
    expect(rec.usage.cacheReadInputTokens, 2700);

    // Request shape: cached system, strict eager tools, web search, effort low, fallbacks.
    final first = bodies.first;
    expect(first['model'], 'claude-sonnet-5-5');
    expect((first['system'] as List).first['cache_control'], <String, Object?>{'type': 'ephemeral', 'ttl': '1h'});
    final tools = first['tools'] as List;
    expect(tools.last['type'], 'web_search_20260209');
    expect(tools.first['strict'], true);
    expect(tools.first['eager_input_streaming'], true);
    expect((first['output_config'] as Map)['effort'], 'low');
    expect(first['fallbacks'], 'default');
    expect(first['stream'], true);
    expect(first.containsKey('thinking'), isFalse);
    expect(first.containsKey('tool_choice'), isFalse);

    // Second request: assistant content echoed, then one user message with both results.
    final second = bodies[1];
    final msgs = second['messages'] as List;
    expect(msgs.length, 3);
    expect(msgs[1]['role'], 'assistant');
    final results = (msgs[2]['content'] as List).cast<Map<String, Object?>>();
    expect(results.map((r) => r['tool_use_id']), <String>['t1', 't2']);
    // The fresh screenshot rides on the last result.
    final lastContent = results.last['content'] as List;
    expect(lastContent.any((c) => c['type'] == 'image'), isTrue);
  });

  test('held tools do not run after a refusal; secure fields block typing', () async {
    var call = 0;
    final client = MockClient.streaming((req, bodyStream) async {
      await bodyStream.bytesToString();
      call++;
      final out = call == 1
          ? sse(<Map<String, Object?>>[tool('t1', 'tap', <String, Object?>{'id': 'x', 'x': 0.5, 'y': 0.5})], stopReason: 'refusal')
          : sse(<Map<String, Object?>>[tool('t2', 'type_text', <String, Object?>{'id': 'bank', 'text': 'hunter2'})], stopReason: 'tool_use');
      return http.StreamedResponse(Stream<List<int>>.value(utf8.encode(out)), 200);
    });
    final wm = FakeWindowManager(shotProvider: (_) => tinyJpeg);
    wm.seed('x', 'X');
    final tts = FakeTextToSpeech();
    final a = OrionAssistant(windows: wm, keyProvider: () async => 'k', tts: tts, httpClient: client);
    final rec = await a.handleCommand('tap it');
    expect(rec.stopReason, 'refusal');
    expect(wm.calls.where((c) => c.startsWith('tap')), isEmpty);
    expect(tts.spoken.single, contains('cannot'));

    wm.seed('bank', 'Bank', secureField: true);
    final bodies = <String>[];
    var n = 0;
    final client2 = MockClient.streaming((req, bodyStream) async {
      bodies.add(await bodyStream.bytesToString());
      n++;
      final out = n == 1
          ? sse(<Map<String, Object?>>[tool('t2', 'type_text', <String, Object?>{'id': 'bank', 'text': 'hunter2'})], stopReason: 'tool_use')
          : sse(<Map<String, Object?>>[text('Please type it on the keyboard.')]);
      return http.StreamedResponse(Stream<List<int>>.value(utf8.encode(out)), 200);
    });
    final b = OrionAssistant(windows: wm, keyProvider: () async => 'k', tts: tts, httpClient: client2);
    await b.handleCommand('type my password');
    expect(wm.calls.where((c) => c.startsWith('type')), isEmpty);
    expect(bodies.first, contains('secure field focused; no screenshot'));
    expect(bodies[1], contains('Refused: a secure field is focused'));
  });

  test('no key: clear state, nothing sent', () async {
    final client = MockClient((req) async => throw StateError('must not be called'));
    final a = OrionAssistant(windows: FakeWindowManager(), keyProvider: () async => null, httpClient: client);
    await a.initialize();
    expect(a.phase, AssistantPhase.noKey);
    final rec = await a.handleCommand('hello');
    expect(rec.error, 'no_key');
    expect(a.transcript.last.kind, TranscriptKind.error);
  });

  test('voice: start listens, a final result runs the command', () async {
    final client = MockClient.streaming((req, bodyStream) async {
      await bodyStream.bytesToString();
      return http.StreamedResponse(
        Stream<List<int>>.value(utf8.encode(sse(<Map<String, Object?>>[tool('t', 'say', <String, Object?>{'text': 'Hi.'})]))),
        200,
      );
    });
    final stt = FakeSpeechToText();
    final tts = FakeTextToSpeech();
    final a = OrionAssistant(windows: FakeWindowManager(), keyProvider: () async => 'k', stt: stt, tts: tts, httpClient: client);
    await a.start();
    expect(a.phase, AssistantPhase.listening);
    expect(stt.calls, <String>['listen en_US']);
    stt.say('hey orion what time is it');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    while (a.phase != AssistantPhase.idle) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(a.transcript.first.text, 'hey orion what time is it');
    expect(tts.spoken, <String>['[en-US] Hi.']);
  });

  test('api error is reported, not thrown', () async {
    final client = MockClient.streaming((req, bodyStream) async {
      await bodyStream.bytesToString();
      return http.StreamedResponse(
        Stream<List<int>>.value(utf8.encode('{"type":"error","error":{"type":"authentication_error","message":"bad key"}}')),
        401,
      );
    });
    final a = OrionAssistant(windows: FakeWindowManager(), keyProvider: () async => 'k', httpClient: client);
    final rec = await a.handleCommand('hi');
    expect(rec.error, contains('authentication_error'));
    expect(a.transcript.last.text, contains('rejected'));
  });

  test('tool input validation', () {
    expect(validateToolInput('tap', <String, Object?>{'id': 'a', 'x': 0.5, 'y': 0.2}), isNull);
    expect(validateToolInput('tap', <String, Object?>{'id': 'a', 'x': 1.5, 'y': 0.2}), contains('between 0 and 1'));
    expect(validateToolInput('scroll', <String, Object?>{'id': 'a', 'direction': 'sideways', 'amount': 1}), contains('one of'));
    expect(validateToolInput('say', <String, Object?>{}), contains('missing'));
  });
}
