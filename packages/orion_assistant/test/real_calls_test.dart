import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:orion_assistant/orion_assistant.dart';

/// Real calls to the providers whose key is given for the run, in the
/// environment only (never in a file of the project):
///
///   ANTHROPIC_API_KEY, OPENAI_API_KEY, GEMINI_API_KEY, OPENROUTER_API_KEY,
///   GROQ_API_KEY, DEEPSEEK_API_KEY, XAI_API_KEY, MISTRAL_API_KEY,
///   FISH_API_KEY
///
/// Each provider's test is skipped without its key. With it: the model list,
/// the key check with the default model, a wrong key, and the whole
/// assistant loop (the model calls the tools, the result goes back, the turn
/// ends). Keys are used for the calls only and never printed.
String? _env(String name) {
  final v = Platform.environment[name]?.trim();
  return v == null || v.isEmpty ? null : v;
}

const Map<String, String> _keyNames = <String, String>{
  'anthropic': 'ANTHROPIC_API_KEY',
  'openai': 'OPENAI_API_KEY',
  'gemini': 'GEMINI_API_KEY',
  'openrouter': 'OPENROUTER_API_KEY',
  'groq': 'GROQ_API_KEY',
  'deepseek': 'DEEPSEEK_API_KEY',
  'xai': 'XAI_API_KEY',
  'mistral': 'MISTRAL_API_KEY',
};

/// A real 32 x 32 PNG (a grey square): a real API refuses a broken picture.
final Uint8List _tinyJpeg = base64Decode('iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAKklEQVR42u3NMQ0AAAgDsPlXtgdPqOAgadK/aedUBAKBQCAQCAQCwZdgAZPudIjXoPekAAAAAElFTkSuQmCC');

void main() {
  for (final p in LlmProvider.all.where((p) => !p.isCustom)) {
    final keyName = _keyNames[p.id]!;
    group('real ${p.id}', () {
      test('the model list holds the default model', () async {
        final key = _env(keyName);
        if (key == null) {
          markTestSkipped('no $keyName for this run');
          return;
        }
        final c = p.client(keyProvider: () async => key);
        final models = await c.listModels();
        // ignore: avoid_print
        print('REAL ${p.id}: ${models.length} chat models listed, default ${p.defaultModel} ${models.any((m) => m.id == p.defaultModel) ? 'listed' : 'NOT listed'}');
        expect(models, isNotEmpty);
        expect(models.map((m) => m.id), contains(p.defaultModel));
        c.close();
      }, timeout: const Timeout(Duration(minutes: 1)));

      test('the key check passes with the default model; a wrong key is refused', () async {
        final key = _env(keyName);
        if (key == null) {
          markTestSkipped('no $keyName for this run');
          return;
        }
        final ok = await checkLlmKey(p.client(keyProvider: () async => key), p.defaultModel);
        expect(ok.state, KeyState.ok, reason: ok.message);
        final wrong = await checkLlmKey(p.client(keyProvider: () async => 'wrong-key-for-a-test-0000000000000000'), p.defaultModel);
        expect(wrong.state, KeyState.wrongKey, reason: wrong.message);
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('the whole loop on the real model: it opens the app and ends the turn', () async {
        final key = _env(keyName);
        if (key == null) {
          markTestSkipped('no $keyName for this run');
          return;
        }
        final wm = FakeWindowManager(shotProvider: (_) => _tinyJpeg)..seed('notes', 'Notes');
        final tts = FakeTextToSpeech();
        final a = OrionAssistant(
          windows: wm,
          keyProvider: () async => key,
          tts: tts,
          client: p.client(keyProvider: () async => key),
          model: () => p.defaultModel,
        );
        final rec = await a.handleCommand('open youtube');
        // ignore: avoid_print
        print('REAL ${p.id} loop: ${rec.summary}; actions ${wm.calls.where((c) => !c.startsWith('screenshot')).toList()}');
        expect(rec.error, isNull);
        expect(wm.calls.any((c) => c.startsWith('open youtube')), isTrue, reason: 'the model opened YouTube');
        expect(rec.rounds, greaterThanOrEqualTo(1));
        a.dispose();
      }, timeout: const Timeout(Duration(minutes: 3)));

      test('the demo command: the browser opens on the search, the results go back; then a plain answer', () async {
        final key = _env(keyName);
        if (key == null) {
          markTestSkipped('no $keyName for this run');
          return;
        }
        final wm = FakeWindowManager(shotProvider: (_) => _tinyJpeg)..seed('notes', 'Notes');
        final tts = FakeTextToSpeech();
        final a = OrionAssistant(
          windows: wm,
          keyProvider: () async => key,
          tts: tts,
          client: p.client(keyProvider: () async => key),
          model: () => p.defaultModel,
        );
        final rec = await a.handleCommand('open the browser and search machine learning');
        // ignore: avoid_print
        print('REAL ${p.id} demo: ${rec.summary}; actions ${wm.calls.where((c) => !c.startsWith('screenshot')).toList()}');
        expect(rec.error, isNull);
        // The model picks how to search: the browser with the words, or the
        // browser and then the words.
        expect(wm.calls.any((c) => c.startsWith('open google') || (c.startsWith('open ') && c.toLowerCase().contains('machine learning'))), isTrue,
            reason: 'the browser was opened');
        expect(rec.rounds, greaterThanOrEqualTo(2), reason: 'the tool results went back to the model');
        final plain = await a.handleCommand('in one short sentence, what is machine learning?');
        // ignore: avoid_print
        print('REAL ${p.id} plain: ${plain.summary}');
        expect(plain.error, isNull);
        expect(<String>[...tts.spoken, ...a.transcript.map((t) => t.text)].join(' ').toLowerCase(), contains('learn'));
        a.dispose();
      }, timeout: const Timeout(Duration(minutes: 3)));

      test('an unknown model is told apart from a wrong key', () async {
        final key = _env(keyName);
        if (key == null) {
          markTestSkipped('no $keyName for this run');
          return;
        }
        final check = await checkLlmKey(p.client(keyProvider: () async => key), 'no-such-model-9');
        expect(check.state, KeyState.noModel, reason: check.message);
      }, timeout: const Timeout(Duration(minutes: 1)));
    });
  }

  group('real Fish Audio', () {
    test('the key check: the real key works, a wrong key is refused', () async {
      final key = _env('FISH_API_KEY');
      if (key == null) {
        markTestSkipped('no FISH_API_KEY for this run');
        return;
      }
      expect((await FishAccount.check(key)).state, KeyState.ok);
      expect((await FishAccount.check('wrong-key-for-a-test')).state, KeyState.wrongKey);
    });

    test('speech to text on a line the Orion voice just spoke', () async {
      final key = _env('FISH_API_KEY');
      if (key == null) {
        markTestSkipped('no FISH_API_KEY for this run');
        return;
      }
      final sink = FakePcmSink();
      final voice = FishVoice(keyProvider: () async => key, sink: sink, client: http.Client());
      await voice.initialize();
      await voice.speak('Open YouTube and search for lo-fi music.');
      expect(sink.utterances, isNotEmpty);
      final pcm = sink.utterances.last;
      // The voice speaks at the sink's rate; the recogniser takes it as it is.
      final asr = FishAsr(keyProvider: () async => key);
      final r = await asr.transcribe(Uint8List.fromList(pcm), sampleRate: sink.sampleRate);
      // ignore: avoid_print
      print('REAL fish asr: ${r.ok ? '"${r.text}"' : r.error} in ${r.ms} ms, language ${r.languageCode}');
      expect(r.ok, isTrue, reason: '${r.error}');
      expect(r.text.toLowerCase(), contains('youtube'));
      final wrong = await FishAsr(keyProvider: () async => 'wrong-key-for-a-test').transcribe(Uint8List.fromList(pcm), sampleRate: sink.sampleRate);
      expect(wrong.error, 'http_401');
      voice.dispose();
      asr.close();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
