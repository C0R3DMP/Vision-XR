import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'wav.dart';

/// One transcription.
class AsrResult {
  const AsrResult({required this.text, this.languageCode, this.durationS, required this.ms, this.error});

  /// The words, trimmed; empty when nothing was said or the request failed.
  final String text;

  /// ISO 639-1 code Fish detected ("en", "ar"), when it reports one.
  final String? languageCode;
  final double? durationS;

  /// Request sent to answer parsed.
  final int ms;

  /// Why there is no text: no_key, http_401, http_5xx, timeout, offline ...
  final String? error;

  bool get ok => error == null;
}

/// Speech to text through Fish Audio (`POST /v1/asr`, checked against
/// docs.fish.audio on 2026-11-16): multipart with the audio file, the model
/// in the `model` header (`transcribe-1`, made for short recordings), no
/// language hint so English and Arabic are both detected, timestamps off.
/// The same Fish Audio key as Orion's voice (the phone's Keystore).
class FishAsr {
  FishAsr({
    required this.keyProvider,
    http.Client? client,
    this.endpoint = 'https://api.fish.audio/v1/asr',
    this.model = 'transcribe-1',
    this.timeout = const Duration(seconds: 10),
  }) : _client = client ?? http.Client();

  final Future<String?> Function() keyProvider;
  final http.Client _client;
  final String endpoint;
  final String model;
  final Duration timeout;

  Future<bool> hasKey() async => ((await keyProvider()) ?? '').trim().isNotEmpty;

  /// Transcribes 16-bit mono PCM at [sampleRate].
  Future<AsrResult> transcribe(Uint8List pcm, {int sampleRate = 16000}) async {
    final sw = Stopwatch()..start();
    final key = (await keyProvider())?.trim();
    if (key == null || key.isEmpty) return AsrResult(text: '', ms: 0, error: 'no_key');
    final wav = wavFile(pcm, sampleRate: sampleRate, channels: 1);
    final req = http.MultipartRequest('POST', Uri.parse(endpoint))
      ..headers['Authorization'] = 'Bearer $key'
      ..headers['model'] = model
      ..fields['ignore_timestamps'] = 'true'
      ..files.add(http.MultipartFile.fromBytes('audio', wav, filename: 'command.wav'));
    try {
      final res = await http.Response.fromStream(await _client.send(req).timeout(timeout)).timeout(timeout);
      if (res.statusCode != 200) {
        return AsrResult(text: '', ms: sw.elapsedMilliseconds, error: 'http_${res.statusCode}');
      }
      final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      return AsrResult(
        text: cleanTranscript('${j['text'] ?? ''}'),
        languageCode: j['language_code'] as String?,
        durationS: (j['duration'] as num?)?.toDouble(),
        ms: sw.elapsedMilliseconds,
      );
    } on TimeoutException {
      return AsrResult(text: '', ms: sw.elapsedMilliseconds, error: 'timeout');
    } catch (e) {
      return AsrResult(text: '', ms: sw.elapsedMilliseconds, error: 'offline: $e');
    }
  }

  void close() => _client.close();
}

/// Removes speaker markers and sound cues ("<|speaker:0|>", "[laughter]"),
/// and the wake word itself when the recording began with its tail
/// ("Orion, open YouTube" -> "open YouTube"), in English or Arabic.
String cleanTranscript(String t) {
  var s = t.replaceAll(RegExp(r'<\|[^|]*\|>'), ' ').replaceAll(RegExp(r'\[[^\]]{1,40}\]'), ' ');
  s = s.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  final wake = RegExp(
    r'^(?:(?:hey|hi|ok|okay)[\s,]+)?(?:orion|oryan|o\s?ryan|orian|o\x27ryan|ryan|rion)\b[\s,.!?،]*|'
    r'^(?:(?:هاي|هيه|يا)\s+)?(?:أوريون|اوريون|أوريان|اوريان|أورايون|اورايون)[\s,.!?،]*',
    caseSensitive: false,
  );
  final m = wake.firstMatch(s);
  if (m != null && m.end < s.length) s = s.substring(m.end).trim();
  return s;
}
