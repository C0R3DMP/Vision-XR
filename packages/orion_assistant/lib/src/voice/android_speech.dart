import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';

import '../ports/speech_port.dart';

/// Spoken replies through Android TextToSpeech (the flutter_tts plugin).
/// Orion's voice: a touch slower than default, slightly lower pitch, calm.
class AndroidTextToSpeech extends TextToSpeechPort {
  final FlutterTts _tts = FlutterTts();
  bool _speaking = false;
  String? _language;

  @override
  String get engineName => 'android';

  @override
  Future<void> initialize() async {
    await _tts.awaitSpeakCompletion(true);
    await _tts.setSpeechRate(0.5);
    await _tts.setPitch(0.95);
    await _tts.setVolume(1.0);
    await _tts.setQueueMode(1);
    _tts.setStartHandler(() => _speaking = true);
    _tts.setCompletionHandler(() => _speaking = false);
    _tts.setCancelHandler(() => _speaking = false);
    _tts.setErrorHandler((_) => _speaking = false);
  }

  @override
  bool get isSpeaking => _speaking;

  @override
  Future<void> speak(String text, {String language = 'en-US'}) async {
    if (text.trim().isEmpty) return;
    if (_language != language) {
      _language = language;
      await _tts.setLanguage(language);
    }
    _speaking = true;
    try {
      await _tts.speak(text);
    } finally {
      _speaking = false;
    }
  }

  @override
  Future<void> stop() async {
    await _tts.stop();
    _speaking = false;
  }
}
