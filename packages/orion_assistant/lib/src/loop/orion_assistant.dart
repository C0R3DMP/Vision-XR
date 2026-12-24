import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../api/anthropic_client.dart';
import '../api/llm_client.dart';
import '../fast/fast_lines.dart';
import '../fast/intent_router.dart';
import '../memory/memory_store.dart';
import '../ports/speech_port.dart';
import '../ports/window_port.dart';
import '../prompt/system_prompt.dart';
import '../tools/extra_tools.dart';
import '../tools/tool_schemas.dart';
import '../voice/fish_voice.dart' show stripVoiceTags;
import 'turn_timing.dart';

/// What the assistant is doing right now.
enum AssistantPhase { noKey, idle, listening, thinking, acting, speaking }

/// Tunables. The defaults are the fast path.
class AssistantConfig {
  const AssistantConfig({
    this.fastModel = 'claude-sonnet-5-5',
    this.deepModel,
    this.fastEffort = 'low',
    this.deepEffort = 'medium',
    this.maxTokens = 8192,
    this.deepMaxTokens = 16000,
    this.maxRounds = 6,
    this.screenshotMaxSide = 768,
    this.webSearch = true,
    this.locale = 'en_US',
    this.listenTimeout = const Duration(seconds: 10),
    this.speakReplies = true,
    this.fastThreshold = 0.8,
    this.cacheTtl = '1h',
    this.warmAfter = const Duration(minutes: 50),
  });

  /// The model for every command, unless the host names one as it runs
  /// ([OrionAssistant.model]).
  final String fastModel;

  /// A second model for the questions that ask for depth (explain,
  /// research, write). Null: the same model answers them, with
  /// [deepEffort].
  final String? deepModel;
  final String fastEffort;
  final String deepEffort;
  final int maxTokens;
  final int deepMaxTokens;
  final int maxRounds;
  final int screenshotMaxSide;
  final bool webSearch;
  final String locale;
  final Duration listenTimeout;
  final bool speakReplies;

  /// The fast path runs a routed command at or above this confidence.
  final double fastThreshold;

  /// The prompt cache's lifetime for the tools and the system prompt: `1h`,
  /// because my commands come minutes apart (8 of my 54 commands on
  /// 2026-11-16 to 18 rewrote the cache: 6.0 s to the first token against 2.0 s).
  final String? cacheTtl;

  /// [OrionAssistant.prewarm] refreshes the cache only when the last request
  /// is older than this.
  final Duration warmAfter;
}

/// One line of the visible transcript.
class TranscriptEntry {
  TranscriptEntry(this.kind, this.text) : at = DateTime.now();
  final TranscriptKind kind;
  final String text;
  final DateTime at;
}

enum TranscriptKind { user, orion, action, error }

/// The Orion Assistant: push to talk or wake word in, a language model's tool
/// loop in the middle, actions on the windows and speech out. The model is
/// whichever provider the host hands in as an [LlmClient].
///
/// Pure Dart apart from the ports: the window manager, speech to text and
/// text to speech are injected, so the loop runs in tests and in the desktop
/// latency harness against a fake window manager.
class OrionAssistant extends ChangeNotifier {
  OrionAssistant({
    required this.windows,
    required Future<String?> Function() keyProvider,
    MemoryStore? memory,
    this.stt,
    this.tts,
    this.config = const AssistantConfig(),
    TurnTimings? log,
    http.Client? httpClient,
    LlmClient? client,
    this._model,
    this.extraTools = const <AssistantExtraTool>[],
    bool Function()? fastCommands,
    bool Function()? skipSimpleFollowUp,
    this.localActions = const <String, Future<String> Function(Map<String, String> slots)>{},
  })  : fastCommands = fastCommands ?? _off,
        skipSimpleFollowUp = skipSimpleFollowUp ?? _off,
        memory = memory ?? InMemoryStore(),
        log = log ?? TurnTimings(),
        _keyProvider = keyProvider,
        _client = client ?? AnthropicClient(keyProvider: keyProvider, client: httpClient);

  final AssistantWindowPort windows;
  final MemoryStore memory;
  final SpeechToTextPort? stt;
  final TextToSpeechPort? tts;
  final AssistantConfig config;
  final TurnTimings log;
  final Future<String?> Function() _keyProvider;
  final LlmClient _client;
  final String Function()? _model;

  /// The model in use now: the host's choice, else the config's.
  String get model {
    final m = _model?.call().trim() ?? '';
    return m.isEmpty ? config.fastModel : m;
  }

  /// Tools registered by the host app.
  final List<AssistantExtraTool> extraTools;

  /// Both switches are off unless the host turns them on (the app does,
  /// from its settings; the package's own tests script the model).
  static bool _off() => false;

  /// Settings > Developer "Fast commands (on device)": simple commands run
  /// from the on-device grammar with no API call.
  final bool Function() fastCommands;

  /// Settings > Developer "End simple replies in one round": when the first
  /// reply is a say with one-step tools that all worked, the loop does not
  /// send the follow-up request.
  final bool Function() skipSimpleFollowUp;

  /// The app's actions the fast path can run that are not model tools:
  /// volume {step}, dim, undim, hide_keyboard, chime, stop.
  final Map<String, Future<String> Function(Map<String, String> slots)> localActions;

  IntentRouter? _router;

  /// The fast path's grammar over the window port's apps.
  IntentRouter get router => _router ??= IntentRouter(apps: <RouterApp>[
        for (final a in windows.apps) RouterApp(a.id, <String>[a.title, ...a.aliases]),
      ]);

  /// The last fast-path decision.
  RoutedIntent? lastRoute;

  DateTime? _lastRequestAt;
  bool _warming = false;

  /// What the cache refreshes cost since start (USD at list prices).
  double warmCostUsd = 0;

  /// The provider's own web search is offered to the model (Claude has
  /// one that works beside the tools; the others look things up in the
  /// Browser window).
  bool get webSearch => config.webSearch && _client.webSearch;

  /// The system prompt: Orion's, then each extra tool's rules.
  String get systemPrompt => <String>[
        orionSystemPromptFor(webSearch: webSearch),
        for (final t in extraTools)
          if (t.promptRules.isNotEmpty) t.promptRules,
      ].join('\n\n');

  AssistantPhase _phase = AssistantPhase.idle;
  AssistantPhase get phase => _phase;

  final List<TranscriptEntry> transcript = <TranscriptEntry>[];

  /// Text streaming in from the model, for the panel.
  final ValueNotifier<String> streamingText = ValueNotifier<String>('');

  /// Partial speech recognition, for the panel.
  final ValueNotifier<String> partialSpeech = ValueNotifier<String>('');

  /// Microphone level 0..1 while listening.
  final ValueNotifier<double> micLevel = ValueNotifier<double>(0);

  /// The last command's record, once it finished.
  CommandRecord? get lastRecord => log.records.lastOrNull;

  final List<(String, String)> _recent = <(String, String)>[];
  StreamSubscription<SpeechResult>? _sttSub;
  StreamSubscription<double>? _levelSub;
  Timer? _listenTimer;
  bool _cancelled = false;
  Future<void> _speech = Future<void>.value();
  bool _busy = false;
  bool _initialized = false;

  /// Checks the keys and the speech engines. Safe to call twice.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    await memory.open();
    await tts?.initialize();
    tts?.status?.addListener(notifyListeners);
    await stt?.initialize();
    await refreshKeyState();
  }

  /// The voice engine and its state, for the HUD: the Fish model when its
  /// key is in place, else why the Android voice is speaking.
  String get voiceStatus => tts?.status?.value ?? tts?.engineName ?? 'no voice';

  /// Reads the keys again; called after the wearer changes them.
  Future<bool> refreshKeyState() async {
    await tts?.refresh();
    final key = await _keyProvider();
    final has = key != null && key.trim().isNotEmpty;
    if (!has) {
      _setPhase(AssistantPhase.noKey);
    } else if (_phase == AssistantPhase.noKey) {
      _setPhase(AssistantPhase.idle);
    }
    return has;
  }

  bool get hasKey => _phase != AssistantPhase.noKey;

  void _setPhase(AssistantPhase p) {
    if (_phase == p) return;
    _phase = p;
    notifyListeners();
  }

  void _add(TranscriptKind k, String text) {
    transcript.add(TranscriptEntry(k, text));
    if (transcript.length > 200) transcript.removeAt(0);
    notifyListeners();
  }

  // Voice in --------------------------------------------------------------

  /// The wake word and the control bar call this: start listening, and run
  /// the command when the recogniser returns a final result.
  Future<void> start() async {
    await initialize();
    if (_phase == AssistantPhase.listening) return;
    if (_phase == AssistantPhase.speaking) await stopSpeaking();
    if (_busy) {
      cancel();
    }
    final s = stt;
    if (s == null || !s.available) {
      _add(TranscriptKind.error, 'Speech recognition is not available; type a command instead.');
      return;
    }
    if (_phase == AssistantPhase.noKey) {
      // Listen anyway so the wearer gets feedback, the command will say no key.
    }
    partialSpeech.value = '';
    _setPhase(AssistantPhase.listening);
    _sttSub?.cancel();
    _levelSub?.cancel();
    _levelSub = s.level.listen((v) => micLevel.value = v);
    _sttSub = s.results.listen((r) {
      if (r.isFinal) {
        _listenTimer?.cancel();
        _sttSub?.cancel();
        _levelSub?.cancel();
        micLevel.value = 0;
        partialSpeech.value = '';
        if (r.text.trim().isEmpty) {
          _setPhase(hasKey ? AssistantPhase.idle : AssistantPhase.noKey);
          return;
        }
        handleCommand(r.text.trim());
      } else {
        partialSpeech.value = r.text;
      }
    });
    _listenTimer?.cancel();
    _listenTimer = Timer(config.listenTimeout, () {
      if (_phase == AssistantPhase.listening) {
        s.stop();
        Timer(const Duration(milliseconds: 800), () {
          if (_phase == AssistantPhase.listening) {
            _sttSub?.cancel();
            _setPhase(hasKey ? AssistantPhase.idle : AssistantPhase.noKey);
          }
        });
      }
    });
    await s.listen(locale: config.locale);
  }

  DateTime? _pttDownAt;

  /// Push to talk pressed: same as [start].
  Future<void> pttDown() {
    _pttDownAt = DateTime.now();
    return start();
  }

  /// Push to talk released: end the recognition; the final result follows.
  /// A short press (a tap on the mark, a quick pinch) is not a hold: the
  /// recogniser keeps listening until the wearer stops talking.
  Future<void> pttUp() async {
    final held = _pttDownAt == null ? Duration.zero : DateTime.now().difference(_pttDownAt!);
    _pttDownAt = null;
    if (held < const Duration(milliseconds: 400)) return;
    if (_phase == AssistantPhase.listening) await stt?.stop();
  }

  /// Stops listening without running anything.
  Future<void> stopListening() async {
    _listenTimer?.cancel();
    await stt?.cancel();
    _sttSub?.cancel();
    _levelSub?.cancel();
    micLevel.value = 0;
    partialSpeech.value = '';
    if (_phase == AssistantPhase.listening) _setPhase(hasKey ? AssistantPhase.idle : AssistantPhase.noKey);
  }

  Future<void> stopSpeaking() async {
    await tts?.stop();
    if (_phase == AssistantPhase.speaking) _setPhase(AssistantPhase.idle);
  }

  /// Aborts the running command.
  void cancel() {
    _cancelled = true;
    tts?.stop();
  }

  // The loop ----------------------------------------------------------------

  /// Runs one command through the tool loop. Returns when the turn ended and
  /// the last reply was spoken.
  Future<CommandRecord> handleCommand(String text, {bool? deep}) async {
    await initialize();
    RoutedIntent? route;
    if (deep != true && fastCommands()) {
      route = lastRoute = router.route(text);
      if (route.matched && route.confidence >= config.fastThreshold) {
        final fast = await _runFast(text, route);
        if (fast != null) return fast;
      }
    }
    final useDeep = deep ?? _wantsDeep(text);
    final model = useDeep ? (config.deepModel ?? this.model) : this.model;
    final rec = CommandRecord(command: text, model: model, startedAt: DateTime.now());
    if (route != null) rec.route = <String, Object?>{...route.toJson(), 'claude_skipped': false};
    _add(TranscriptKind.user, text);
    if (!await refreshKeyState()) {
      rec.error = 'no_key';
      rec.markEnd();
      log.add(rec);
      _add(TranscriptKind.error, 'No API key yet. The manual controls still work.');
      notifyListeners();
      return rec;
    }
    if (_busy) cancel();
    while (_busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    _busy = true;
    _cancelled = false;
    _setPhase(AssistantPhase.thinking);
    streamingText.value = '';
    String lastSaid = '';
    try {
      final messages = <Map<String, Object?>>[await _firstUserMessage(text, rec)];
      final tools = allTools(extra: extraTools);
      final system = systemPrompt;

      for (var round = 0; round < config.maxRounds && !_cancelled; round++) {
        rec.rounds = round + 1;
        final request = LlmRequest(
          model: model,
          system: system,
          messages: messages,
          tools: tools,
          maxTokens: useDeep ? config.deepMaxTokens : config.maxTokens,
          effort: useDeep ? config.deepEffort : config.fastEffort,
          webSearch: webSearch,
          cacheTtl: config.cacheTtl,
        );
        rec.markRequestSent();
        _lastRequestAt = DateTime.now();
        final pending = <Future<_ToolOutcome>>[];
        final held = <Map<String, Object?>>[];
        final spokenTexts = <String>[];
        MessageDoneEvent? done;
        ApiErrorEvent? error;
        var textSoFar = '';

        await for (final ev in _client.stream(request)) {
          if (_cancelled) break;
          rec.markFirstEvent();
          switch (ev) {
            case TextDeltaEvent(:final text):
              textSoFar += text;
              streamingText.value = textSoFar;
            case BlockDoneEvent(:final block):
              if (block['type'] == 'tool_use') {
                final name = block['name'] as String;
                if (reversibleTools.contains(name) || extraTools.any((t) => t.name == name && t.reversible)) {
                  _setPhase(AssistantPhase.acting);
                  rec.markFirstAction(name);
                  pending.add(_runTool(block, rec).then((o) {
                    if (name == 'say') spokenTexts.add(block['input'] is Map ? '${(block['input'] as Map)['text']}' : '');
                    return o;
                  }));
                } else {
                  held.add(block);
                }
              }
            case MessageDoneEvent():
              done = ev;
            case ApiErrorEvent():
              error = ev;
            case MessageStartEvent():
            case ThinkingDeltaEvent():
              break;
          }
          if (error != null) break;
        }

        if (_cancelled) break;
        if (error != null) {
          rec.error = error.type;
          _add(TranscriptKind.error, LlmError.friendly(error.type));
          break;
        }
        if (done == null) {
          rec.error = LlmError.cut;
          _add(TranscriptKind.error, LlmError.friendly(LlmError.cut));
          break;
        }
        rec.addUsage(done.usage);
        rec.stopReason = done.stopReason;

        final safe = done.stopReason != 'refusal' && done.stopReason != 'max_tokens';
        if (safe) {
          for (final b in held) {
            _setPhase(AssistantPhase.acting);
            rec.markFirstAction(b['name'] as String);
            pending.add(_runTool(b, rec));
          }
        } else {
          for (final b in held) {
            pending.add(Future<_ToolOutcome>.value(_ToolOutcome(
              b['id'] as String,
              'not run: the reply was ${done.stopReason}',
              isError: true,
            )));
          }
        }
        final outcomes = await Future.wait(pending);
        final said = spokenTexts.where((s) => s.isNotEmpty).lastOrNull;
        if (said != null) lastSaid = said;

        messages.add(<String, Object?>{'role': 'assistant', 'content': done.content});

        if (done.stopReason == 'refusal') {
          _add(TranscriptKind.error, 'Orion declined that request.');
          await _say('I cannot help with that one.', rec);
          break;
        }
        if (done.stopReason == 'pause_turn') {
          continue;
        }
        if (done.stopReason == 'tool_use' &&
            round == 0 &&
            skipSimpleFollowUp() &&
            isSimpleReply(text, done.content, <bool>[for (final o in outcomes) o.isError])) {
          // A one-step command answered with its tool and a say, and every
          // tool worked: the follow-up request would only end the turn.
          rec.followUpSkipped = true;
          break;
        }
        if (done.stopReason == 'tool_use' && outcomes.isNotEmpty) {
          // All results in one user message, in the order the calls came,
          // with one fresh screenshot of the focused window on the last one.
          final results = <Map<String, Object?>>[];
          final shot = outcomes.any((o) => o.changedView) ? await _focusedShot(rec) : null;
          for (var i = 0; i < outcomes.length; i++) {
            final o = outcomes[i];
            final content = <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': o.text},
              if (o.image != null) _imageBlock(o.image!),
              if (i == outcomes.length - 1 && shot != null) ...<Map<String, Object?>>[
                <String, Object?>{'type': 'text', 'text': 'Focused window now:'},
                _imageBlock(shot),
              ],
            ];
            results.add(<String, Object?>{
              'type': 'tool_result',
              'tool_use_id': o.id,
              'content': content,
              if (o.isError) 'is_error': true,
            });
          }
          messages.add(<String, Object?>{'role': 'user', 'content': results});
          continue;
        }
        // end_turn, max_tokens, or tool_use with nothing to return.
        if (done.stopReason == 'max_tokens') {
          _add(TranscriptKind.error, 'The reply was cut short.');
        }
        final plain = textSoFar.trim();
        if (plain.isNotEmpty && lastSaid.isEmpty) {
          // The model answered in text instead of say: speak it.
          lastSaid = plain;
          await _say(plain, rec);
        } else if (plain.isNotEmpty) {
          // Already spoken through say this turn; a closing text is a
          // summary for the transcript, not a second reading.
          _add(TranscriptKind.orion, stripVoiceTags(plain));
        }
        break;
      }
    } catch (e) {
      rec.error = e.runtimeType.toString();
      _add(TranscriptKind.error, 'Something went wrong. Try again.');
    } finally {
      await _speech;
      rec.markEnd();
      log.add(rec);
      _recent.add((text, stripVoiceTags(lastSaid)));
      if (_recent.length > 6) _recent.removeAt(0);
      _busy = false;
      streamingText.value = '';
      _setPhase(hasKey ? AssistantPhase.idle : AssistantPhase.noKey);
    }
    return rec;
  }

  // The fast path ------------------------------------------------------------

  /// Tools whose result the model does not need to see for a one-step command.
  static const Set<String> _oneStepTools = <String>{
    'open_app', 'close_window', 'focus_window', 'move_window', 'resize_window', 'scroll', 'key', 'say', 'remember',
    'recenter',
  };

  static final RegExp _moreSteps =
      RegExp(r'\b(and|then|after|search|play|find|type|tap|click|read|look|what|why|how)\b|\sو\S|ثم|بعدين|ابحث|دور|شو|ليش|كيف');

  /// Whether a first reply ends the command: a say plus one-step tools that
  /// all worked, no search query, and a short command with no second step.
  static bool isSimpleReply(String command, List<Object?> content, List<bool> errors) {
    if (errors.any((e) => e)) return false;
    final words = command.trim().split(RegExp(r'\s+'));
    if (words.length > 10 || _moreSteps.hasMatch(command.toLowerCase())) return false;
    var said = false;
    var tools = 0;
    for (final b in content) {
      if (b is! Map || b['type'] != 'tool_use') continue;
      final name = b['name'];
      if (!_oneStepTools.contains(name)) return false;
      if (name == 'say') said = true;
      if (name == 'open_app') {
        final q = (b['input'] is Map ? (b['input'] as Map)['query'] : null)?.toString().trim() ?? '';
        if (q.isNotEmpty) return false;
      }
      tools++;
    }
    return said && tools >= 2;
  }

  /// Refreshes the prompt cache at the wake word, while the wearer is still
  /// talking, when the cached entry is about to expire: the last request is
  /// older than [AssistantConfig.warmAfter] but younger than the cache's
  /// hour. A refresh then costs a cache read (about 0.001 USD); an entry that
  /// already expired is not rewritten ahead, because the command may run on
  /// the device and need no cache at all.
  Future<Map<String, Object?>?> prewarm() async {
    final last = _lastRequestAt;
    if (_warming || last == null || config.cacheTtl != '1h') return null;
    final age = DateTime.now().difference(last);
    if (age < config.warmAfter || age >= const Duration(minutes: 59)) return null;
    // The key is read, not refreshed: the phase (and the capsule) stays as it is.
    final key = await _keyProvider();
    if (key == null || key.trim().isEmpty) return null;
    _warming = true;
    _lastRequestAt = DateTime.now();
    try {
      final usage = await _client.warm(LlmRequest(
        model: model,
        system: systemPrompt,
        tools: allTools(extra: extraTools),
        effort: config.fastEffort,
        webSearch: webSearch,
        cacheTtl: config.cacheTtl,
        messages: const <Map<String, Object?>>[
          <String, Object?>{'role': 'user', 'content': 'warm'},
        ],
      ));
      if (usage != null && usage['error'] == null) {
        final u = ApiUsage()..mergeStart(usage);
        warmCostUsd += u.costUsd(model);
      }
      return usage;
    } finally {
      _warming = false;
    }
  }

  /// Runs a routed command on the device. Returns null when it cannot run
  /// here (the window it names is not open, no window is focused, the app
  /// has no such action); the command then goes to the language model.
  Future<CommandRecord?> _runFast(String text, RoutedIntent r) async {
    final steps = _fastSteps(r);
    if (steps == null) return null;
    if (_busy) cancel();
    while (_busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    _busy = true;
    _cancelled = false;
    final rec = CommandRecord(command: text, model: 'local', startedAt: DateTime.now())
      ..route = <String, Object?>{...r.toJson(), 'claude_skipped': true};
    _add(TranscriptKind.user, text);
    final arabic = _arabic.hasMatch(text);
    var ok = true;
    try {
      if (r.intent == 'stop') {
        rec.markFirstAction('stop');
        await tts?.stop();
        await localActions['stop']?.call(r.slots);
      } else {
        _setPhase(AssistantPhase.acting);
        for (final (name, input) in steps) {
          rec.markFirstAction(name);
          final local = localActions[name];
          if (local != null && !_isTool(name)) {
            final sw = Stopwatch()..start();
            try {
              final out = await local(r.slots);
              _add(TranscriptKind.action, out);
              rec.addActionTiming(name, sw.elapsedMilliseconds);
            } catch (e) {
              ok = false;
              rec.addActionTiming(name, sw.elapsedMilliseconds, ok: false);
            }
          } else {
            final o = await _runTool(<String, Object?>{'id': 'fast_$name', 'name': name, 'input': input}, rec);
            if (o.isError) ok = false;
          }
        }
        final line = ok ? fastLine(r.intent, arabic: arabic, app: r.slots['app']) : fastFailLine(arabic: arabic);
        if (line != null) {
          rec.markFirstSpeech();
          unawaited(_say(line, rec));
        } else {
          await localActions['chime']?.call(const <String, String>{});
        }
      }
      if (!ok) rec.error = 'fast action failed';
    } catch (e) {
      rec.error = e.toString();
    } finally {
      await _speech;
      rec.markEnd();
      log.add(rec);
      _recent.add((text, ''));
      if (_recent.length > 6) _recent.removeAt(0);
      _busy = false;
      _setPhase(hasKey ? AssistantPhase.idle : AssistantPhase.noKey);
    }
    return rec;
  }

  bool _isTool(String name) =>
      extraTools.any((t) => t.name == name) || reversibleTools.contains(name) || heldTools.contains(name);

  static const Set<String> _reelFeeds = <String>{'instagram', 'shorts'};

  static String _layoutFor(String app) => app == 'shorts' ? 'vertical_shorts' : (app == 'youtube' ? 'wide_video' : 'standard');

  /// The tool calls (or app actions) for a routed intent, or null when it
  /// cannot run on the device.
  List<(String, Map<String, Object?>)>? _fastSteps(RoutedIntent r) {
    final app = r.slots['app'];
    final focused = windows.focused;
    bool hasExtra(String n) => extraTools.any((t) => t.name == n);
    bool known(String id) => windows.apps.any((a) => a.id == id);
    List<AssistantWindow> windowsOf(String id) =>
        windows.windows.where((w) => w.id == id || router.resolveApp(w.title)?.$1 == id).toList();
    List<(String, Map<String, Object?>)>? one((String, Map<String, Object?>)? s) =>
        s == null ? null : <(String, Map<String, Object?>)>[s];
    (String, Map<String, Object?>)? onFocused(String tool, Map<String, Object?> input) =>
        focused == null ? null : (tool, <String, Object?>{'id': focused.id, ...input});
    switch (r.intent) {
      case 'open_app':
        if (app == null || !known(app)) return null;
        return one(('open_app', <String, Object?>{'name': app, 'layout': _layoutFor(app), 'query': ''}));
      case 'focus_app':
        if (app == null) return null;
        final w = windowsOf(app);
        if (w.length == 1) return one(('focus_window', <String, Object?>{'id': w.single.id}));
        if (w.isEmpty && known(app)) return one(('open_app', <String, Object?>{'name': app, 'layout': _layoutFor(app), 'query': ''}));
        return null;
      case 'close_app':
        if (app == null) return null;
        final w = windowsOf(app);
        // By name only, and only when exactly one window answers to it.
        return w.length == 1 ? one(('close_window', <String, Object?>{'id': w.single.id})) : null;
      case 'close_window':
        return one(onFocused('close_window', const <String, Object?>{}));
      case 'close_all':
        final all = windows.windows;
        if (all.isEmpty) return null;
        return <(String, Map<String, Object?>)>[for (final w in all) ('close_window', <String, Object?>{'id': w.id})];
      case 'recenter':
        return hasExtra('recenter') ? one(('recenter', const <String, Object?>{})) : null;
      case 'center_window':
        return one(onFocused('move_window', const <String, Object?>{'to': 'center', 'amount': 1}));
      case 'move_window':
        return one(onFocused('move_window', <String, Object?>{'to': r.slots['dir'] ?? 'left', 'amount': 1}));
      case 'resize_window':
        return one(onFocused('resize_window', <String, Object?>{'scale': double.tryParse(r.slots['scale'] ?? '') ?? 1.25}));
      case 'pin_window':
        return one(onFocused('move_window', const <String, Object?>{'to': 'pin', 'amount': 1}));
      case 'follow_window':
        return one(onFocused('move_window', const <String, Object?>{'to': 'follow', 'amount': 1}));
      case 'leave_window':
        return one(onFocused('move_window', const <String, Object?>{'to': 'leave', 'amount': 1}));
      case 'scroll':
        // "Next reel" is a reel step only in the reels and Shorts feeds; on
        // the big screen or a page it means something else (the model decides).
        if (r.slots['reel'] == 'true' && !_reelFeeds.contains(focused?.id)) return null;
        return one(onFocused('scroll', <String, Object?>{'direction': r.slots['direction'] ?? 'down', 'amount': 1}));
      case 'back':
        // In the feeds "back" is the previous reel (the prompt's rule), so
        // only a page goes back on the device.
        if (_reelFeeds.contains(focused?.id)) return null;
        return one(onFocused('key', <String, Object?>{'name': 'back'}));
      case 'home':
        // A page's home key or Orion's Home View: ambiguous, the model decides.
        return null;
      case 'volume':
      case 'dim':
      case 'undim':
      case 'hide_keyboard':
        return localActions.containsKey(r.intent) ? one((r.intent, const <String, Object?>{})) : null;
      case 'stop':
        // The wake word rests while Orion speaks, so a spoken "stop" arrives
        // when nothing is speaking: it may mean the browser.
        return null;
    }
    return null;
  }


  static final RegExp _deepWords = RegExp(
    r'\b(explain|why|research|compare|summari[sz]e|write|draft|plan|think hard|deeply|in detail|history of|how does)\b',
    caseSensitive: false,
  );

  bool _wantsDeep(String text) => text.length > 40 && _deepWords.hasMatch(text);

  Future<Map<String, Object?>> _firstUserMessage(String command, CommandRecord rec) async {
    final now = DateTime.now();
    final notes = await memory.notes(limit: 12);
    final ctx = StringBuffer()
      ..writeln('Time: ${now.toIso8601String().substring(0, 16)}')
      ..writeln('Open windows (front last): ${jsonEncode(windows.windows.map((w) => w.toJson()).toList())}')
      ..writeln('Apps: ${windows.apps.map((a) => a.id).join(', ')}');
    if (notes.isNotEmpty) {
      ctx.writeln('Notes about the wearer: ${notes.map((n) => n.text).join(' | ')}');
    }
    if (_recent.isNotEmpty) {
      ctx.writeln('Earlier in this session:');
      for (final (u, o) in _recent) {
        ctx.writeln('  wearer: $u');
        if (o.isNotEmpty) ctx.writeln('  orion: $o');
      }
    }
    final focused = windows.focused;
    final shot = await _focusedShot(rec);
    return <String, Object?>{
      'role': 'user',
      'content': <Map<String, Object?>>[
        <String, Object?>{'type': 'text', 'text': ctx.toString()},
        if (shot != null) ...<Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': 'Screenshot of the focused window "${focused?.id}":'},
          _imageBlock(shot),
        ] else if (focused != null && focused.secureField)
          <String, Object?>{'type': 'text', 'text': 'The focused window "${focused.id}" has a secure field focused; no screenshot.'}
        else
          <String, Object?>{'type': 'text', 'text': 'No window is focused.'},
        <String, Object?>{'type': 'text', 'text': 'Wearer: $command'},
      ],
    };
  }

  Future<Uint8List?> _focusedShot(CommandRecord rec) async {
    final f = windows.focused;
    if (f == null || f.secureField) return null;
    final sw = Stopwatch()..start();
    final bytes = await windows.screenshot(f.id, maxSide: config.screenshotMaxSide);
    rec.screenshotMs += sw.elapsedMilliseconds;
    rec.screenshotBytes += bytes?.length ?? 0;
    return bytes;
  }

  static Map<String, Object?> _imageBlock(Uint8List jpeg) => <String, Object?>{
        'type': 'image',
        'source': <String, Object?>{
          'type': 'base64',
          'media_type': _isPng(jpeg) ? 'image/png' : 'image/jpeg',
          'data': base64Encode(jpeg),
        },
      };

  static bool _isPng(Uint8List b) => b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;

  Future<_ToolOutcome> _runTool(Map<String, Object?> block, CommandRecord rec) async {
    final id = block['id'] as String;
    final name = block['name'] as String;
    final input = block['input'];
    final invalid = block['_invalid_json'];
    if (invalid != null) {
      return _ToolOutcome(id, 'Invalid JSON in the tool input, send it again: $invalid', isError: true);
    }
    final problem = validateToolInput(name, input, extra: extraTools);
    if (problem != null) return _ToolOutcome(id, 'Invalid input: $problem', isError: true);
    final sw = Stopwatch()..start();
    final out = await _execute(id, name, input as Map, rec);
    rec.addActionTiming(name, sw.elapsedMilliseconds, ok: !out.isError);
    return out;
  }

  Future<_ToolOutcome> _execute(String id, String name, Map a, CommandRecord rec) async {
    String s(String k) => '${a[k]}';
    double d(String k) => (a[k] as num).toDouble();
    try {
      final extra = extraTools.where((t) => t.name == name).firstOrNull;
      if (extra != null) {
        final text = await extra.run(Map<String, Object?>.from(a));
        _add(TranscriptKind.action, extra.actionLabel ?? text);
        return _ToolOutcome(id, text);
      }
      switch (name) {
        case 'open_app':
          final q = s('name').trim();
          final app = _findApp(q);
          final layout = resolveLayout(q, a['layout'] as String?, appId: app?.id);
          final query = (a['query'] as String?)?.trim();
          final search = query == null || query.isEmpty ? null : query;
          final w = app != null
              ? await windows.open(appId: app.id, title: app.title, url: app.url, layout: layout, query: search)
              : await windows.open(url: q.startsWith('http') ? q : 'https://$q', title: q, layout: layout, query: search);
          _add(TranscriptKind.action, 'Opened ${w.title}${search == null ? '' : ' for "$search"'}');
          final shape = switch (layout) {
            'wide_video' => ', on the big 16:9 screen',
            'vertical_shorts' => ', the vertical feed',
            _ => '',
          };
          return _ToolOutcome(id, 'Opened window id "${w.id}" (${w.title}$shape${search == null ? '' : ', results for "$search"'}).',
              changedView: true);
        case 'close_window':
          await windows.close(s('id'));
          _add(TranscriptKind.action, 'Closed ${s('id')}');
          return _ToolOutcome(id, 'Closed.', changedView: true);
        case 'focus_window':
          await windows.focus(s('id'));
          return _ToolOutcome(id, 'Focused.', changedView: true);
        case 'move_window':
          final place = WindowPlace.values.byName(s('to'));
          await windows.move(s('id'), place, amount: d('amount'));
          _add(TranscriptKind.action, 'Moved ${s('id')} ${place.name}');
          return _ToolOutcome(id, 'Moved.');
        case 'resize_window':
          await windows.resize(s('id'), d('scale').clamp(0.5, 2.0));
          _add(TranscriptKind.action, 'Resized ${s('id')}');
          return _ToolOutcome(id, 'Resized.');
        case 'tap':
          final r = await windows.inject(s('id'), TapInput(d('x'), d('y')));
          _add(TranscriptKind.action, 'Tapped ${s('id')} at ${d('x').toStringAsFixed(2)}, ${d('y').toStringAsFixed(2)}');
          return _ToolOutcome(id, r.ok ? 'Tapped.' : _failed('Tap', r.error), isError: !r.ok, changedView: true);
        case 'drag':
          final r = await windows.inject(s('id'), DragInput(d('from_x'), d('from_y'), d('to_x'), d('to_y')));
          _add(TranscriptKind.action, 'Dragged in ${s('id')}');
          return _ToolOutcome(id, r.ok ? 'Dragged.' : _failed('Drag', r.error), isError: !r.ok, changedView: true);
        case 'scroll':
          final amount = d('amount').clamp(0.05, 1.0);
          final dir = s('direction');
          final dx = dir == 'left' ? -amount : dir == 'right' ? amount : 0.0;
          final dy = dir == 'up' ? -amount : dir == 'down' ? amount : 0.0;
          final r = await windows.inject(s('id'), ScrollInput(0.5, 0.5, dx, dy));
          _add(TranscriptKind.action, 'Scrolled ${s('id')} $dir');
          return _ToolOutcome(id, r.ok ? 'Scrolled.' : _failed('Scroll', r.error), isError: !r.ok, changedView: true);
        case 'type_text':
          final w = windows.windows.where((w) => w.id == s('id')).firstOrNull;
          if (w != null && w.secureField) {
            return _ToolOutcome(id, 'Refused: a secure field is focused. The wearer types it on the glass keyboard.',
                isError: true);
          }
          final r = await windows.inject(s('id'), TypeInput(s('text')));
          _add(TranscriptKind.action, 'Typed into ${s('id')}');
          return _ToolOutcome(id, r.ok ? 'Typed.' : _failed('Typing', r.error), isError: !r.ok, changedView: true);
        case 'key':
          final r = await windows.inject(s('id'), KeyInput(s('name')));
          _add(TranscriptKind.action, 'Key ${s('name')} in ${s('id')}');
          return _ToolOutcome(id, r.ok ? 'Pressed.' : _failed('Key', r.error), isError: !r.ok, changedView: true);
        case 'say':
          final text = s('text');
          rec.markFirstSpeech();
          _say(text, rec);
          return _ToolOutcome(id, 'Spoken.');
        case 'look':
          final target = s('id');
          final bytes = target == 'camera'
              ? await windows.cameraFrame(maxSide: config.screenshotMaxSide)
              : await windows.screenshot(target, maxSide: config.screenshotMaxSide);
          if (bytes == null) return _ToolOutcome(id, 'No image available for "$target".', isError: true);
          return _ToolOutcome(id, target == 'camera' ? 'The room:' : 'Window "$target":', image: bytes);
        case 'remember':
          await memory.remember(s('note'));
          _add(TranscriptKind.action, 'Remembered');
          return _ToolOutcome(id, 'Saved.');
      }
    } catch (e) {
      return _ToolOutcome(id, 'Error: $e', isError: true);
    }
    return _ToolOutcome(id, 'Unknown tool $name', isError: true);
  }

  /// A failed action: the model gets the reason and a fresh screenshot
  /// (changedView) and is asked for one different attempt.
  static String _failed(String what, String? error) =>
      '$what failed: ${error ?? 'unknown error'}. A fresh screenshot follows; retry once with a different target or action, then tell the wearer what you see.';

  AssistantApp? _findApp(String q) {
    final l = q.toLowerCase();
    for (final a in windows.apps) {
      if (a.id.toLowerCase() == l || a.title.toLowerCase() == l || a.aliases.contains(l)) return a;
    }
    for (final a in windows.apps) {
      if (l.contains(a.id.toLowerCase()) || l.contains(a.title.toLowerCase()) || a.aliases.any(l.contains)) return a;
    }
    return null;
  }

  static final RegExp _arabic = RegExp(r'[؀-ۿ]');

  /// Speaks [text] as the voice engine gets it (tone tags included; the Fish
  /// voice plays them, the Android voice strips them). The transcript shows
  /// the words only.
  Future<void> _say(String text, CommandRecord rec) {
    _add(TranscriptKind.orion, stripVoiceTags(text));
    final t = tts;
    if (t == null || !config.speakReplies) return Future<void>.value();
    final lang = _arabic.hasMatch(text) ? 'ar' : 'en-US';
    if (_cancelled) return _speech;
    if (t.queuesInternally) {
      // The engine fetches this line now and plays it after the previous one,
      // so the next sentence's first chunk is ready when the current one ends.
      _setPhase(AssistantPhase.speaking);
      final f = t.speak(text, language: lang).catchError((Object _) {});
      _speech = Future.wait<void>(<Future<void>>[_speech, f]).then((_) {});
      return f;
    }
    _speech = _speech.then((_) async {
      if (_cancelled) return;
      _setPhase(AssistantPhase.speaking);
      try {
        await t.speak(text, language: lang);
      } catch (_) {}
    });
    return _speech;
  }

  @override
  void dispose() {
    _sttSub?.cancel();
    _levelSub?.cancel();
    _listenTimer?.cancel();
    tts?.status?.removeListener(notifyListeners);
    _client.close();
    streamingText.dispose();
    partialSpeech.dispose();
    micLevel.dispose();
    super.dispose();
  }
}

class _ToolOutcome {
  _ToolOutcome(this.id, this.text, {this.isError = false, this.changedView = false, this.image});
  final String id;
  final String text;
  final bool isError;
  final bool changedView;
  final Uint8List? image;
}
