import '../api/llm_types.dart';

/// Timings and cost of one command, from the moment the text was final to
/// the end of the turn.
class CommandRecord {
  CommandRecord({required this.command, required this.model, required this.startedAt});

  final String command;
  final String model;
  final DateTime startedAt;
  final Stopwatch _sw = Stopwatch()..start();

  int? requestSentMs;
  int? firstEventMs;
  int? firstActionMs;
  int? firstSpeechMs;
  int? endMs;
  int rounds = 0;
  int screenshotMs = 0;
  int screenshotBytes = 0;
  final List<String> actions = <String>[];

  /// Each executed action with the time the shell took to run it (the
  /// action path: dispatch, inject, render), independent of the model.
  final List<ActionTiming> actionTimings = <ActionTiming>[];
  final ApiUsage usage = ApiUsage();
  String? error;
  String? stopReason;

  /// The fast path's decision for this command (intent, slots, confidence,
  /// rule, us, and whether the model was skipped).
  Map<String, Object?>? route;

  /// The follow-up round after a simple one-step reply was not sent.
  bool followUpSkipped = false;

  int get nowMs => _sw.elapsedMilliseconds;

  void markRequestSent() => requestSentMs ??= nowMs;
  void markFirstEvent() => firstEventMs ??= nowMs;
  void markFirstAction(String name) {
    firstActionMs ??= nowMs;
    actions.add(name);
  }

  void markFirstSpeech() => firstSpeechMs ??= nowMs;

  void addActionTiming(String name, int ms, {bool ok = true}) =>
      actionTimings.add(ActionTiming(name, ms, ok: ok, atMs: nowMs));
  void markEnd() => endMs = nowMs;

  void addUsage(ApiUsage u) {
    usage.inputTokens += u.inputTokens;
    usage.outputTokens += u.outputTokens;
    usage.cacheReadInputTokens += u.cacheReadInputTokens;
    usage.cacheCreationInputTokens += u.cacheCreationInputTokens;
    usage.cacheCreation1hTokens += u.cacheCreation1hTokens;
  }

  double get costUsd => usage.costUsd(model);

  Map<String, Object?> toJson() => <String, Object?>{
        'kind': 'command',
        'at': startedAt.toIso8601String(),
        'command': command,
        'model': model,
        'request_sent_ms': requestSentMs,
        'first_event_ms': firstEventMs,
        'first_action_ms': firstActionMs,
        'first_speech_ms': firstSpeechMs,
        'end_ms': endMs,
        'rounds': rounds,
        'screenshot_ms': screenshotMs,
        'screenshot_bytes': screenshotBytes,
        'actions': actions,
        'action_timings': <Object?>[for (final t in actionTimings) t.toJson()],
        'usage': usage.toJson(),
        'cost_usd': double.parse(costUsd.toStringAsFixed(5)),
        'stop_reason': stopReason,
        if (route != null) 'route': route,
        if (followUpSkipped) 'follow_up_skipped': true,
        if (error != null) 'error': error,
      };

  String get summary =>
      '${model == 'local' ? 'on device (${route?['intent']}, ${route?['us']} us), ' : ''}${firstActionMs ?? '-'} ms to first action, ${firstEventMs ?? '-'} ms to first token, '
      '${endMs ?? '-'} ms total, $rounds rounds, ${usage.inputTokens}+${usage.cacheReadInputTokens} cached in / '
      '${usage.outputTokens} out, \$${costUsd.toStringAsFixed(4)}'
      '${actionTimings.isEmpty ? '' : '; actions ${actionTimings.map((t) => '${t.name} ${t.ms} ms').join(', ')}'}';
}

/// One executed action and how long the shell took.
class ActionTiming {
  const ActionTiming(this.name, this.ms, {this.ok = true, this.atMs = 0});
  final String name;
  final int ms;
  final bool ok;

  /// When it started, ms after the command.
  final int atMs;

  Map<String, Object?> toJson() => <String, Object?>{'name': name, 'ms': ms, 'ok': ok, 'at_ms': atMs};
}

/// Timings of one spoken line: from the moment the line was handed to the
/// voice to the end of its playback. Written by the Fish voice.
class VoiceRecord {
  VoiceRecord({required this.text, required this.language, required this.startedAt});

  final String text;
  final String language;
  final DateTime startedAt;
  final Stopwatch _sw = Stopwatch()..start();

  /// Engine that spoke in the end: the Fish model, the same with "(cached)",
  /// or android-tts.
  String engine = '';
  bool cached = false;
  int? requestSentMs;
  int? firstAudioMs;
  int? firstPlayMs;
  int? endMs;
  int bytes = 0;
  String? error;

  /// Ms from the start to the first write handed to the sink (the old
  /// "first play"; the sink may hold it in its pre-roll).
  int? firstWriteMs;

  /// The sink's numbers for the line:
  /// played_at_ms (open to sound), start_wait_ms (first byte to sound),
  /// preroll_target_ms, stalls, stall_ms, underruns, delivery_rate, max_gap_ms,
  /// chunks, audio_ms, stream_end_ms.
  Map<String, Object?>? playback;

  /// Thermal state and UI timer lag while the line played, from the app.
  Map<String, Object?>? device;

  int get nowMs => _sw.elapsedMilliseconds;
  void markRequestSent() => requestSentMs ??= nowMs;
  void markFirstAudio() => firstAudioMs ??= nowMs;
  void markFirstPlay() => firstPlayMs ??= nowMs;
  void markEnd() => endMs = nowMs;

  /// Network and model time: request sent to the first audio byte.
  int? get requestToFirstAudioMs =>
      requestSentMs == null || firstAudioMs == null ? null : firstAudioMs! - requestSentMs!;

  Map<String, Object?> toJson() => <String, Object?>{
        'kind': 'voice',
        'at': startedAt.toIso8601String(),
        'text': text,
        'language': language,
        'engine': engine,
        'cached': cached,
        'request_sent_ms': requestSentMs,
        'first_audio_ms': firstAudioMs,
        'request_to_first_audio_ms': requestToFirstAudioMs,
        'first_play_ms': firstPlayMs,
        'end_ms': endMs,
        'bytes': bytes,
        if (firstWriteMs != null) 'first_write_ms': firstWriteMs,
        if (playback != null) 'playback': playback,
        if (device != null) 'device': device,
        if (error != null) 'error': error,
      };

  String get summary =>
      '$engine: ${requestToFirstAudioMs ?? '-'} ms request to first audio, ${firstPlayMs ?? '-'} ms to first play, '
      '${endMs ?? '-'} ms total, $bytes bytes${_playbackSummary()}${error == null ? '' : ', error $error'}';

  String _playbackSummary() {
    final p = playback;
    if (p == null) return '';
    return ', stalls ${p['stalls'] ?? '-'} (${p['stall_ms'] ?? '-'} ms), underruns ${p['underruns'] ?? '-'}, '
        'pre-roll ${p['start_wait_ms'] ?? '-'} ms, delivery ${p['delivery_rate'] ?? '-'}x';
  }
}

/// The timings of the last few commands and spoken lines, in memory only,
/// for the on-screen status and the tests. Nothing is written to a file or
/// sent anywhere, and older records are dropped.
class TurnTimings {
  TurnTimings({this.keep = 32});

  /// How many records of each kind are kept.
  final int keep;
  final List<CommandRecord> records = <CommandRecord>[];
  final List<VoiceRecord> voiceRecords = <VoiceRecord>[];

  void add(CommandRecord r) {
    records.add(r);
    if (records.length > keep) records.removeAt(0);
  }

  void addVoice(VoiceRecord r) {
    voiceRecords.add(r);
    if (voiceRecords.length > keep) voiceRecords.removeAt(0);
  }

  /// Median of a field over the records that have it.
  int? median(int? Function(CommandRecord r) field) {
    final v = records.map(field).whereType<int>().toList()..sort();
    if (v.isEmpty) return null;
    return v[v.length ~/ 2];
  }

  String get summary {
    if (records.isEmpty) return 'no commands yet';
    return '${records.length} commands, median first action ${median((r) => r.firstActionMs) ?? '-'} ms, '
        'median first token ${median((r) => r.firstEventMs) ?? '-'} ms, '
        'median total ${median((r) => r.endMs) ?? '-'} ms, '
        'total cost \$${records.fold<double>(0, (s, r) => s + r.costUsd).toStringAsFixed(4)}';
  }
}
