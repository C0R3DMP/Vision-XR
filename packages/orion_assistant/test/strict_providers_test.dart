import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:orion_assistant/orion_assistant.dart';

import 'strict/provider_mocks.dart';

/// The providers without a key on this machine, driven through what the app
/// really does against strict local stand-ins (test/strict/provider_mocks.dart):
/// the setup screen's key check, a voice command whose reply calls tools
/// (open the browser and search "machine learning"), the follow-up request
/// that carries the tool results, a plain answer, and every documented error,
/// each of which must end in a clear line for the wearer. A stand-in refuses
/// any request its provider would refuse, so a test passes only when the
/// client's requests are ones the real API takes.
class Lane {
  Lane(this.provider, this.make, {String? model}) : model = model ?? provider.defaultModel;
  final LlmProvider provider;
  final StrictMock Function() make;
  final String model;
}

final List<Lane> lanes = <Lane>[
  Lane(LlmProvider.openAi, ResponsesMock.new),
  Lane(LlmProvider.openAi, ResponsesMock.new, model: 'gpt-6.2-astra'),
  Lane(LlmProvider.gemini, GeminiMock.new),
  Lane(LlmProvider.gemini, GeminiMock.new, model: 'gemini-4-hydrogen'),
  Lane(LlmProvider.openRouter, () => ChatMock(Chat.openRouter)),
  Lane(LlmProvider.groq, () => ChatMock(Chat.groq)),
  Lane(LlmProvider.deepSeek, () => ChatMock(Chat.deepSeek)),
  Lane(LlmProvider.deepSeek, () => ChatMock(Chat.deepSeek), model: 'deepseek-v4-pro'),
  Lane(LlmProvider.xai, () => ChatMock(Chat.xai)),
  Lane(LlmProvider.mistral, () => ChatMock(Chat.mistral)),
];

/// A real 32 x 32 PNG: the focused window's screenshot.
final Uint8List png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAKklEQVR42u3NMQ0AAAgDsPlXtgdPqOAgadK/aedUBAKBQCAQCAQCwZdgAZPudIjXoPekAAAAAElFTkSuQmCC');

const String command = 'open the browser and search machine learning';
const Duration noHang = Duration(seconds: 20);

/// [body] posted straight to [mock] the way its provider is called: the
/// status and the raw answer.
Future<(int, String)> rawPost(LlmProtocol protocol, StrictMock mock, Map<String, Object?> body) async {
  final (url, headers) = switch (protocol) {
    LlmProtocol.openAiResponses => ('${mock.baseUrl}/responses', <String, String>{'authorization': 'Bearer ${StrictMock.goodKey}'}),
    LlmProtocol.gemini => ('${mock.baseUrl}/v1beta/models/${mock.lastModel}:streamGenerateContent?alt=sse', <String, String>{'x-goog-api-key': StrictMock.goodKey}),
    _ => ('${mock.baseUrl}/chat/completions', <String, String>{'authorization': 'Bearer ${StrictMock.goodKey}'}),
  };
  final res = await http.post(Uri.parse(url), headers: <String, String>{'content-type': 'application/json', ...headers}, body: jsonEncode(body));
  // The decoded answer, so its words read without JSON escapes.
  var text = res.body;
  try {
    text = '${jsonDecode(res.body)}';
  } catch (_) {}
  return (res.statusCode, text);
}

void main() {
  for (final lane in lanes) {
    group('${lane.provider.id} ${lane.model}', () {
      late StrictMock mock;

      setUp(() async {
        mock = lane.make();
        await mock.start();
      });

      tearDown(() => mock.close());

      LlmClient client([String key = StrictMock.goodKey]) => lane.provider.client(keyProvider: () async => key, baseUrl: mock.baseUrl);

      OrionAssistant assistant(FakeWindowManager wm, FakeTextToSpeech tts, {String key = StrictMock.goodKey}) => OrionAssistant(
            windows: wm,
            keyProvider: () async => key,
            tts: tts,
            client: client(key),
            model: () => lane.model,
          );

      test('setup screen: the model list, the key check, a wrong key, an unknown model', () async {
        final models = await client().listModels();
        expect(models.map((m) => m.id), contains(lane.model));
        expect(lane.provider.order(models).first.id, lane.provider.defaultModel, reason: 'the suggested model comes first');

        final ok = await checkLlmKey(client(), lane.model).timeout(noHang);
        expect(ok.state, KeyState.ok, reason: '${ok.message} ${mock.refused}');

        final wrong = await checkLlmKey(client('sk-wrong-key-00000000000000000000'), lane.model).timeout(noHang);
        expect(wrong.state, KeyState.wrongKey);
        expect(wrong.message, 'This key was rejected. Check that it is copied in full.');
        await expectLater(
          client('sk-wrong-key-00000000000000000000').listModels(),
          throwsA(isA<LlmException>().having((e) => e.type, 'type', LlmError.authentication)),
        );

        final unknown = await checkLlmKey(client(), 'no-such-model-9').timeout(noHang);
        expect(unknown.state, KeyState.noModel, reason: unknown.message);
        expect(unknown.message, 'That model is not available for this key. Pick another one.');

        expect(mock.refused.where((r) => r != 'model'), isEmpty, reason: 'every other request was one the provider takes');
      });

      test('a voice command: the tool calls, their results in the next request, then the answer', () async {
        mock.steps
          ..add(const Step.call(<(String, Map<String, Object?>)>[
            ('open_app', <String, Object?>{'name': 'browser', 'layout': 'standard', 'query': 'machine learning'}),
            ('say', <String, Object?>{'text': 'Searching for machine learning.'}),
          ]))
          ..add(const Step.say('Here are the results for machine learning.'));
        final wm = FakeWindowManager(shotProvider: (_) => png)..seed('notes', 'Notes');
        final tts = FakeTextToSpeech();
        final a = assistant(wm, tts);
        final rec = await a.handleCommand(command).timeout(noHang);
        expect(mock.refused, isEmpty, reason: 'the provider would have refused: ${mock.refused}');
        expect(rec.error, isNull);
        expect(wm.calls.where((c) => c.startsWith('open ')).single, contains('"machine learning"'));
        expect(tts.spoken.join(' '), contains('Searching for machine learning.'));
        expect(mock.accepted, hasLength(2), reason: 'the command, then the tool results');
        final second = jsonEncode(mock.accepted[1]);
        expect(second, contains('Opened window id'), reason: 'the tool result went back');
        expect(rec.rounds, 2);
        if (lane.provider.id == 'openai') {
          for (final body in mock.accepted) {
            expect(body['store'], isFalse);
          }
        }
        a.dispose();
      });

      test('a plain answer: one request, the text reaches the wearer', () async {
        mock.steps.add(const Step.say('Machine learning is how computers learn patterns from examples.'));
        final wm = FakeWindowManager(shotProvider: (_) => png)..seed('notes', 'Notes');
        final tts = FakeTextToSpeech();
        final a = assistant(wm, tts);
        final rec = await a.handleCommand('what is machine learning').timeout(noHang);
        expect(mock.refused, isEmpty, reason: '${mock.refused}');
        expect(rec.error, isNull);
        expect(rec.rounds, 1);
        expect(<String>[...tts.spoken, ...a.transcript.map((t) => t.text)].join(' '), contains('Machine learning is how computers learn'));
        a.dispose();
      });

      test('a key that stops working: the wearer is told to check it', () async {
        final wm = FakeWindowManager(shotProvider: (_) => png)..seed('notes', 'Notes');
        final a = assistant(wm, FakeTextToSpeech(), key: 'sk-revoked-key-0000000000000000');
        final rec = await a.handleCommand(command).timeout(noHang);
        expect(rec.error, LlmError.authentication);
        expect(a.transcript.last.kind, TranscriptKind.error);
        expect(a.transcript.last.text, 'The API key was rejected. Check it in Settings.');
        a.dispose();
      });

      test('the stand-in is strict: the follow-up request with one rule broken is refused with the provider\'s error', () async {
        mock.steps
          ..add(const Step.call(<(String, Map<String, Object?>)>[
            ('open_app', <String, Object?>{'name': 'browser', 'layout': 'standard', 'query': 'machine learning'}),
            ('say', <String, Object?>{'text': 'Searching for machine learning.'}),
          ]))
          ..add(const Step.say('Done.'));
        final a = assistant(FakeWindowManager(shotProvider: (_) => png)..seed('notes', 'Notes'), FakeTextToSpeech());
        await a.handleCommand(command).timeout(noHang);
        a.dispose();
        expect(mock.accepted, hasLength(2));
        final good = mock.accepted[1];
        Map<String, Object?> copy() => (jsonDecode(jsonEncode(good)) as Map).cast<String, Object?>();
        final broken = <(String, Map<String, Object?>)>[];
        switch (lane.provider.protocol) {
          case LlmProtocol.openAiResponses:
            List<Map<String, Object?>> items(Map<String, Object?> b) => (b['input'] as List).cast<Map<String, Object?>>();
            broken
              ..add(("without its required 'reasoning' item", copy()..['input'] = items(copy()).where((i) => i['type'] != 'reasoning').toList()))
              ..add((
                'Items are not persisted when `store` is set to false',
                copy()..['input'] = <Map<String, Object?>>[for (final i in items(copy())) i['type'] == 'reasoning' ? (Map<String, Object?>.from(i)..remove('encrypted_content')) : i],
              ))
              ..add(('No tool call found for function call output with call_id', copy()..['input'] = items(copy()).where((i) => i['type'] != 'function_call').toList()))
              ..add(('No tool output found for function call', copy()..['input'] = items(copy()).where((i) => i['type'] != 'function_call_output').toList()))
              ..add(('integer below minimum value', copy()..['max_output_tokens'] = 8));
          case LlmProtocol.gemini:
            List<Map<String, Object?>> contents(Map<String, Object?> b) => (b['contents'] as List).cast<Map<String, Object?>>();
            final noSig = copy();
            final modelTurn = contents(noSig).lastWhere((c) => c['role'] == 'model');
            ((modelTurn['parts'] as List).firstWhere((p) => (p as Map).containsKey('functionCall')) as Map).remove('thoughtSignature');
            final oneLess = copy();
            final responses = contents(oneLess).last['parts'] as List;
            responses.removeAt(responses.indexWhere((p) => (p as Map).containsKey('functionResponse')));
            final loose = copy();
            ((((loose['tools'] as List).first as Map)['functionDeclarations'] as List).first as Map)['parameters'] = <String, Object?>{
              'type': 'OBJECT',
              'properties': <String, Object?>{},
              'additionalProperties': false,
            };
            broken
              ..add(('is missing a `thought_signature`', noSig))
              ..add(('number of function response parts is equal to the number of function call parts', oneLess))
              ..add(('Unknown name "additionalProperties"', loose));
          case LlmProtocol.openAiChat:
            List<Map<String, Object?>> messages(Map<String, Object?> b) => (b['messages'] as List).cast<Map<String, Object?>>();
            broken
              ..add(('did not have response messages', copy()..['messages'] = messages(copy()).where((m) => m['role'] != 'tool').toList()))
              ..add((
                'must be a response to a preceeding message',
                copy()..['messages'] = <Map<String, Object?>>[for (final m in messages(copy())) m['role'] == 'tool' ? <String, Object?>{...m, 'tool_call_id': 'zzzzzzzzz'} : m],
              ));
            switch (lane.provider.id) {
              case 'deepseek':
                broken.add((
                  'Missing `reasoning_content` field',
                  copy()..['messages'] = <Map<String, Object?>>[for (final m in messages(copy())) Map<String, Object?>.from(m)..remove('reasoning_content')],
                ));
                if (lane.model == 'deepseek-v4-pro') {
                  final withPicture = copy();
                  messages(withPicture).add(<String, Object?>{
                    'role': 'user',
                    'content': <Object?>[
                      <String, Object?>{'type': 'image_url', 'image_url': <String, Object?>{'url': 'data:image/png;base64,${base64Encode(png)}'}},
                    ],
                  });
                  broken.add(('value must be a string', withPicture));
                }
              case 'openrouter':
                broken.add((
                  'Expected `thinking` or `redacted_thinking`',
                  copy()..['messages'] = <Map<String, Object?>>[for (final m in messages(copy())) Map<String, Object?>.from(m)..remove('reasoning_details')],
                ));
              case 'mistral':
                final ids = copy();
                for (final m in messages(ids)) {
                  for (final c in (m['tool_calls'] as List?) ?? const <Object?>[]) {
                    (c as Map)['id'] = 'call_${c['id']}';
                  }
                  if (m['role'] == 'tool') m['tool_call_id'] = 'call_${m['tool_call_id']}';
                }
                broken
                  ..add(('with a length of 9', ids))
                  ..add(("Unexpected role 'user' after role 'tool'", copy()..['messages'] = <Map<String, Object?>>[...messages(copy()), <String, Object?>{'role': 'user', 'content': 'and?'}]))
                  ..add(('Extra inputs are not permitted', copy()..['stream_options'] = <String, Object?>{'include_usage': true}));
              case 'groq':
                broken.add((
                  "property 'name' is unsupported",
                  copy()..['messages'] = <Map<String, Object?>>[for (final m in messages(copy())) m['role'] == 'tool' ? <String, Object?>{...m, 'name': 'open_app'} : m],
                ));
              case 'xai':
                final gif = copy();
                messages(gif).add(<String, Object?>{
                  'role': 'user',
                  'content': <Object?>[
                    <String, Object?>{'type': 'image_url', 'image_url': <String, Object?>{'url': 'data:image/gif;base64,R0lGODlhAQABAAAAACw='}},
                  ],
                });
                broken.add(('only JPG/JPEG and PNG', gif));
            }
          case LlmProtocol.anthropic:
            break;
        }
        expect(broken, isNotEmpty);
        for (final (words, body) in broken) {
          final (status, text) = await rawPost(lane.provider.protocol, mock, body);
          expect(status, anyOf(400, 422), reason: words);
          expect(text, contains(words));
        }
        // The request as the client sent it still passes.
        final (status, _) = await rawPost(lane.provider.protocol, mock, copy());
        expect(status, 200);
      });

      test('a reply that fails in the middle of the stream: a clear line, no crash, no hang', () async {
        final type = switch (lane.provider.id) {
          'openai' || 'openrouter' => LlmError.server,
          'gemini' => LlmError.badResponse,
          'deepseek' => LlmError.overloaded,
          _ => LlmError.cut,
        };
        mock.faults.add(Fault.midStream);
        final a = assistant(FakeWindowManager(shotProvider: (_) => png)..seed('notes', 'Notes'), FakeTextToSpeech());
        final rec = await a.handleCommand(command).timeout(noHang);
        expect(rec.error, type);
        expect(a.transcript.last.kind, TranscriptKind.error);
        expect(a.transcript.last.text, LlmError.friendly(type));
        a.dispose();
        mock.faults.add(Fault.midStream);
        final check = await checkLlmKey(client(), lane.model).timeout(noHang);
        expect(check.state, KeyCheck.fromError(type).state);
      });

      for (final (fault, type, state) in <(Fault, String, KeyState)>[
        (Fault.invalid, LlmError.invalidRequest, KeyState.failed),
        (Fault.rateLimit, LlmError.rateLimit, KeyState.busy),
        (Fault.server, LlmError.server, KeyState.busy),
        (Fault.overloaded, LlmError.overloaded, KeyState.busy),
      ]) {
        test('${fault.name}: one clear line for the wearer, no crash, no hang, not sent again', () async {
          mock.faults.add(fault);
          final wm = FakeWindowManager(shotProvider: (_) => png)..seed('notes', 'Notes');
          final a = assistant(wm, FakeTextToSpeech());
          final rec = await a.handleCommand(command).timeout(noHang);
          expect(rec.error, type);
          expect(a.transcript.last.kind, TranscriptKind.error);
          expect(a.transcript.last.text, LlmError.friendly(type));
          expect(mock.seen.where((s) => s.startsWith('POST')), hasLength(1));
          a.dispose();

          mock.faults.add(fault);
          final check = await checkLlmKey(client(), lane.model).timeout(noHang);
          expect(check.state, state, reason: check.message);
          expect(check.message, isNotEmpty);
        });
      }
    });
  }
}
