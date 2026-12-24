import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orion_assistant/orion_assistant.dart';

void main() {
  test('cleanTranscript drops markers, cues and a leading wake word', () {
    expect(cleanTranscript('<|speaker:0|> Orion, open YouTube.'), 'open YouTube.');
    expect(cleanTranscript('Hey Orion open instagram and scroll'), 'open instagram and scroll');
    expect(cleanTranscript('[laughter] what time is it'), 'what time is it');
    expect(cleanTranscript('أوريون، افتح يوتيوب'), 'افتح يوتيوب');
    expect(cleanTranscript('Orion'), 'Orion');
    expect(cleanTranscript('original plan please'), 'original plan please');
  });

  test('transcribe sends a WAV with the model header and reads the answer', () async {
    late http.BaseRequest seen;
    late List<int> body;
    final client = MockClient((req) async {
      seen = req;
      body = req.bodyBytes;
      return http.Response(jsonEncode({'text': 'Orion, open YouTube', 'duration': 1.5, 'language_code': 'en'}), 200,
          headers: {'content-type': 'application/json'});
    });
    final asr = FishAsr(keyProvider: () async => 'k', client: client);
    final r = await asr.transcribe(Uint8List(3200));
    expect(r.ok, isTrue);
    expect(r.text, 'open YouTube');
    expect(r.languageCode, 'en');
    expect(seen.headers['model'], 'transcribe-1');
    expect(seen.headers['Authorization'], 'Bearer k');
    final text = latin1.decode(body);
    expect(text, contains('name="audio"'));
    expect(text, contains('RIFF'));
    expect(text, contains('name="ignore_timestamps"'));
  });

  test('no key and HTTP errors come back as errors, not text', () async {
    final none = FishAsr(keyProvider: () async => null);
    expect((await none.transcribe(Uint8List(10))).error, 'no_key');
    final bad = FishAsr(keyProvider: () async => 'k', client: MockClient((_) async => http.Response('no', 401)));
    expect((await bad.transcribe(Uint8List(10))).error, 'http_401');
  });
}
