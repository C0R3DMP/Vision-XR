import 'dart:async';

import '../ports/speech_port.dart';

/// Scripted speech recognition for tests: [say] emits a partial then a
/// final result as if the wearer spoke.
class FakeSpeechToText implements SpeechToTextPort {
  final StreamController<SpeechResult> _results = StreamController<SpeechResult>.broadcast();
  final StreamController<double> _level = StreamController<double>.broadcast();
  bool _listening = false;
  final List<String> calls = <String>[];

  @override
  Future<bool> initialize() async => true;

  @override
  bool get available => true;

  @override
  bool get isListening => _listening;

  @override
  Stream<SpeechResult> get results => _results.stream;

  @override
  Stream<double> get level => _level.stream;

  @override
  Future<void> listen({String locale = 'en_US', Duration pauseFor = const Duration(seconds: 2)}) async {
    calls.add('listen $locale');
    _listening = true;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    _listening = false;
  }

  @override
  Future<void> cancel() async {
    calls.add('cancel');
    _listening = false;
  }

  /// Simulates the wearer saying [text].
  void say(String text) {
    _level.add(0.6);
    _results.add(SpeechResult(text.substring(0, text.length ~/ 2), isFinal: false));
    _results.add(SpeechResult(text, isFinal: true, confidence: 0.9));
    _listening = false;
  }
}

/// Records what would be spoken.
class FakeTextToSpeech extends TextToSpeechPort {
  final List<String> spoken = <String>[];
  final Duration perUtterance;
  bool _speaking = false;

  FakeTextToSpeech({this.perUtterance = Duration.zero});

  @override
  Future<void> initialize() async {}

  @override
  bool get isSpeaking => _speaking;

  @override
  Future<void> speak(String text, {String language = 'en-US'}) async {
    spoken.add('[$language] $text');
    _speaking = true;
    if (perUtterance > Duration.zero) await Future<void>.delayed(perUtterance);
    _speaking = false;
  }

  @override
  Future<void> stop() async {
    _speaking = false;
  }
}
