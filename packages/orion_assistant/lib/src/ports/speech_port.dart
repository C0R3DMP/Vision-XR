import 'package:flutter/foundation.dart';

/// One recognised utterance.
class SpeechResult {
  const SpeechResult(this.text, {required this.isFinal, this.confidence});
  final String text;
  final bool isFinal;
  final double? confidence;
}

/// Speech to text. The app records the command itself and sends it to Fish
/// Audio, or uses the phone's own recognizer without a Fish key; tests use a
/// fake that emits scripted results.
abstract class SpeechToTextPort {
  Future<bool> initialize();
  bool get available;

  /// Starts a session. Results arrive on [results]; the session ends on
  /// [stop], on silence or on an error.
  Future<void> listen({String locale = 'en_US', Duration pauseFor = const Duration(seconds: 2)});
  Future<void> stop();
  Future<void> cancel();
  bool get isListening;
  Stream<SpeechResult> get results;

  /// Peak input level 0..1 for the listening animation.
  Stream<double> get level;
}

/// No voice input: nothing listens, and the assistant says that a command
/// can be typed instead. For tests and for phones with no recognizer.
class NoSpeechToText implements SpeechToTextPort {
  const NoSpeechToText();

  @override
  Future<bool> initialize() async => false;

  @override
  bool get available => false;

  @override
  bool get isListening => false;

  @override
  Stream<SpeechResult> get results => const Stream<SpeechResult>.empty();

  @override
  Stream<double> get level => const Stream<double>.empty();

  @override
  Future<void> listen({String locale = 'en_US', Duration pauseFor = const Duration(seconds: 2)}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> cancel() async {}
}

/// Text to speech. Spoken answers are short; [speak] queues and resolves
/// when the utterance finished (or was cut by [stop]). The text may carry
/// tone tags in square brackets; an engine that cannot voice them strips
/// them with `stripVoiceTags`.
abstract class TextToSpeechPort {
  Future<void> initialize();
  Future<void> speak(String text, {String language = 'en-US'});
  Future<void> stop();
  bool get isSpeaking;

  /// A short name of the engine for the HUD.
  String get engineName => 'tts';

  /// True when [speak] may be called again before the previous call resolved:
  /// the engine keeps its own queue and starts fetching at once. The loop
  /// then hands lines over immediately instead of chaining them.
  bool get queuesInternally => false;

  /// A live status line when the engine has one (the Fish voice: the model,
  /// no key, a fallback and why). Null for engines without state.
  ValueListenable<String>? get status => null;

  /// Reads its key again. Called when the assistant re-checks its own key.
  Future<void> refresh() async {}
}
