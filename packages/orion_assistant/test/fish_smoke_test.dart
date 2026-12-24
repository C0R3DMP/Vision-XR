import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_assistant/orion_assistant.dart';

/// One real Drama 3 line per language. Skipped unless `FISH_API_KEY` is in
/// the environment of the test run; the key is used for the call only and
/// never printed. The audio stays in memory; the fixed-line cache lives in
/// a temporary folder that is deleted at the end.
String? _fishKey() {
  final env = Platform.environment['FISH_API_KEY']?.trim();
  return env == null || env.isEmpty ? null : env;
}

void main() {
  test('fish smoke: one Drama 3 line in English and one in Arabic', () async {
    final key = _fishKey();
    if (key == null) {
      markTestSkipped('no Fish key: set FISH_API_KEY for this run');
      return;
    }
    final out = Directory.systemTemp.createTempSync('voice_smoke');
    addTearDown(() => out.deleteSync(recursive: true));
    final sink = FakePcmSink();
    final log = TurnTimings();
    final voice = FishVoice(
      keyProvider: () async => key,
      sink: sink,
      cacheDir: Directory('${out.path}/cache'),
      log: log,
    );
    await voice.initialize();
    expect(voice.status.value, 'drama-3');

    const lines = <String, (String, String)>{
      'en': ('en-US', '[warm] Hello, I am Orion. [calm] Your windows are ready whenever you are.'),
      'ar': ('ar', '[warm] أهلاً، أنا أوريون. [calm] نوافذك جاهزة متى ما أردت.'),
    };
    for (final e in lines.entries) {
      final (lang, text) = e.value;
      // A fixed line: rendered once into the cache, then played from it.
      expect(await voice.prefetch(text, language: lang), isTrue, reason: e.key);
      await voice.speak(text, language: lang);
      final rec = log.voiceRecords.last;
      // ignore: avoid_print
      print('SMOKE ${e.key}: ${rec.summary}');
      expect(rec.error, isNull, reason: e.key);
      expect(rec.cached, isTrue, reason: e.key);
      expect(rec.engine, startsWith('drama-3'));
      expect(sink.utterances.last.length, greaterThan(44100), reason: 'at least half a second of audio');
    }
    // A reply made for the wearer comes from the network and is not kept.
    final cache = Directory('${out.path}/cache');
    final before = cache.listSync().length;
    await voice.speak('[calm] This sentence is made for you and is not kept.', language: 'en-US');
    final reply = log.voiceRecords.last;
    // ignore: avoid_print
    print('SMOKE reply: ${reply.summary}');
    expect(reply.error, isNull);
    expect(reply.cached, isFalse);
    expect(sink.utterances.last.length, greaterThan(44100));
    expect(cache.listSync().length, before, reason: 'nothing new written to the phone');
    voice.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));
}
