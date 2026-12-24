import 'package:http/http.dart' as http;

import 'anthropic_client.dart';
import 'gemini_client.dart';
import 'llm_client.dart';
import 'openai_client.dart';
import 'openai_responses_client.dart';

/// The wire format a provider speaks.
enum LlmProtocol {
  /// Claude's Messages API.
  anthropic,

  /// OpenAI's Responses API.
  openAiResponses,

  /// The Chat Completions format of the OpenAI-compatible providers.
  openAiChat,

  /// Gemini's GenerateContent API.
  gemini,
}

/// One language model provider the wearer can choose.
///
/// The model ids below were read from each provider's own documentation on
/// 2026-11-23 (Claude: the Models API; OpenAI: developers.openai.com models;
/// Gemini: the AI Studio models page; DeepSeek: Models and Pricing; xAI:
/// docs.x.ai models; Groq: console.groq.com models; Mistral: the changelog
/// and the vision guide; OpenRouter: its public model list), and checked
/// again on 2026-11-24 (Groq's llama-3.3-70b-versatile left: deprecated).
/// The picker shows the provider's live list when the key can fetch it.
class LlmProvider {
  const LlmProvider({
    required this.id,
    required this.name,
    required this.protocol,
    required this.baseUrl,
    required this.keyPage,
    this.keyHint = '',
    this.models = const <String>[],
    this.dialect = const OpenAiDialect(),
    this.modelFilter,
  });

  /// Stable id, saved in the settings.
  final String id;

  /// As shown to the wearer.
  final String name;
  final LlmProtocol protocol;

  /// The provider's address; empty for [custom], where the wearer names it.
  final String baseUrl;

  /// Where a key is made (an https address), or empty.
  final String keyPage;

  /// What a key looks like, for the field's placeholder.
  final String keyHint;

  /// Known chat models with tools, the default first. The picker shows the
  /// provider's own list when the key can fetch it; these are the fallback
  /// and the order of preference.
  final List<String> models;

  /// For [LlmProtocol.openAiChat]: how this provider differs.
  final OpenAiDialect dialect;

  /// For [LlmProtocol.openAiResponses]: the chat models of the list.
  final bool Function(Map<String, Object?> model)? modelFilter;

  String get defaultModel => models.isEmpty ? '' : models.first;

  bool get isCustom => id == 'custom';

  /// [keyPage] without the scheme, as shown in the text.
  String get keyPageShown => keyPage.replaceFirst(RegExp(r'^https://'), '');

  /// A client for this provider. [baseUrl] replaces the provider's own
  /// address (the custom provider needs one).
  LlmClient client({required Future<String?> Function() keyProvider, String? baseUrl, http.Client? httpClient}) {
    final url = cleanBaseUrl(baseUrl == null || baseUrl.trim().isEmpty ? this.baseUrl : baseUrl);
    return switch (protocol) {
      LlmProtocol.anthropic => AnthropicClient(keyProvider: keyProvider, client: httpClient, baseUrl: url),
      LlmProtocol.gemini => GeminiClient(keyProvider: keyProvider, client: httpClient, baseUrl: url),
      LlmProtocol.openAiResponses => OpenAiResponsesClient(keyProvider: keyProvider, client: httpClient, baseUrl: url, modelFilter: modelFilter),
      LlmProtocol.openAiChat => OpenAiClient(keyProvider: keyProvider, client: httpClient, baseUrl: url, dialect: dialect),
    };
  }

  /// [models] first in their order, then the rest of [fetched] as the
  /// provider listed it.
  List<LlmModel> order(List<LlmModel> fetched) {
    final byId = <String, LlmModel>{for (final m in fetched) m.id: m};
    return <LlmModel>[
      for (final id in models)
        if (byId.containsKey(id)) byId[id]!,
      for (final m in fetched)
        if (!models.contains(m.id)) m,
    ];
  }

  /// An address as the clients want it: trimmed, no trailing slash, and
  /// without a `/chat/completions` someone pasted with it.
  static String cleanBaseUrl(String url) {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    for (final tail in const <String>['/chat/completions', '/responses', '/models']) {
      if (u.endsWith(tail)) u = u.substring(0, u.length - tail.length);
    }
    return u;
  }

  /// Why [url] cannot be a custom provider's address, or null. Only https:
  /// the key must never travel in clear text.
  static String? baseUrlProblem(String url) {
    final u = Uri.tryParse(cleanBaseUrl(url));
    if (url.trim().isEmpty) return 'Enter the address of the API.';
    if (u == null || !u.hasScheme || u.host.isEmpty) return 'That is not a web address.';
    if (u.scheme != 'https') return 'The address must start with https://';
    return null;
  }

  static bool _named(Map<String, Object?> m, List<String> words) => words.any('${m['id']}'.toLowerCase().contains);

  static const LlmProvider anthropic = LlmProvider(
    id: 'anthropic',
    name: 'Claude (Anthropic)',
    protocol: LlmProtocol.anthropic,
    baseUrl: 'https://api.anthropic.com',
    keyPage: 'https://platform.claude.com/settings/keys',
    keyHint: 'sk-ant-...',
    models: <String>['claude-sonnet-5-5', 'claude-haiku-5-5', 'claude-opus-5-5', 'claude-fable-5-2'],
  );

  static final LlmProvider openAi = LlmProvider(
    id: 'openai',
    name: 'ChatGPT (OpenAI)',
    protocol: LlmProtocol.openAiResponses,
    baseUrl: 'https://api.openai.com/v1',
    keyPage: 'https://platform.openai.com/api-keys',
    keyHint: 'sk-...',
    models: const <String>['gpt-6.1-terra', 'gpt-6-luna', 'gpt-6.2-sol', 'gpt-6.2-astra'],
    // The chat models: no image, sound, embedding or moderation models.
    modelFilter: (m) =>
        RegExp(r'^(gpt-|o\d|chatgpt-)').hasMatch('${m['id']}') &&
        !_named(m, const <String>[
          'image', 'audio', 'realtime', 'transcribe', 'tts', 'embedding', 'moderation', 'search', 'live', 'whisper', 'instruct',
          'rosalind', 'sora',
        ]),
  );

  static const LlmProvider gemini = LlmProvider(
    id: 'gemini',
    name: 'Gemini (Google)',
    protocol: LlmProtocol.gemini,
    baseUrl: 'https://generativelanguage.googleapis.com',
    keyPage: 'https://aistudio.google.com/apikey',
    keyHint: 'AIza...',
    models: <String>['gemini-3.8-flash', 'gemini-4-hydrogen', 'gemini-4-carbon', 'gemini-3.5-flash-lite'],
  );

  static final LlmProvider openRouter = LlmProvider(
    id: 'openrouter',
    name: 'OpenRouter',
    protocol: LlmProtocol.openAiChat,
    baseUrl: 'https://openrouter.ai/api/v1',
    keyPage: 'https://openrouter.ai/settings/keys',
    keyHint: 'sk-or-...',
    models: const <String>['anthropic/claude-sonnet-5.5', 'openai/gpt-6.1-terra', 'google/gemini-3.8-flash', 'anthropic/claude-haiku-5.5'],
    dialect: OpenAiDialect(
      // max_tokens is deprecated there.
      maxTokensField: 'max_completion_tokens',
      effort: EffortStyle.openRouter,
      echoReasoningDetails: true,
      // The models that take tools, without the batch-only copies.
      modelFilter: (m) {
        if ('${m['id']}'.endsWith(':batch')) return false;
        final p = m['supported_parameters'];
        return p is! List || p.contains('tools');
      },
    ),
  );

  static final LlmProvider groq = LlmProvider(
    id: 'groq',
    name: 'Groq',
    protocol: LlmProtocol.openAiChat,
    baseUrl: 'https://api.groq.com/openai/v1',
    keyPage: 'https://console.groq.com/keys',
    keyHint: 'gsk_...',
    // llama-3.3-70b-versatile is deprecated (shut down 2026-08-16 outside
    // enterprise contracts; Groq's deprecations page).
    models: const <String>['openai/gpt-oss-120b', 'openai/gpt-oss-20b'],
    dialect: OpenAiDialect(
      maxTokensField: 'max_completion_tokens',
      effort: EffortStyle.reasoningEffort,
      // Groq's production chat models read text only.
      images: false,
      modelFilter: (m) => !_named(m, const <String>['whisper', 'orpheus', 'guard', 'tts', 'safeguard']),
    ),
  );

  static const LlmProvider deepSeek = LlmProvider(
    id: 'deepseek',
    name: 'DeepSeek',
    protocol: LlmProtocol.openAiChat,
    baseUrl: 'https://api.deepseek.com',
    keyPage: 'https://platform.deepseek.com/api_keys',
    keyHint: 'sk-...',
    models: <String>['deepseek-flash', 'deepseek-v4-pro'],
    dialect: OpenAiDialect(
      effort: EffortStyle.reasoningEffort,
      echoReasoningContent: true,
      // Only the Flash models see pictures (deepseek-v4-pro reads text only).
      imageModels: _deepSeekSees,
    ),
  );

  static bool _deepSeekSees(String model) => model.contains('flash');

  static final LlmProvider xai = LlmProvider(
    id: 'xai',
    name: 'Grok (xAI)',
    protocol: LlmProtocol.openAiChat,
    baseUrl: 'https://api.x.ai/v1',
    keyPage: 'https://console.x.ai',
    keyHint: 'xai-...',
    models: const <String>['grok-4.7', 'grok-4.6', 'grok-4.5'],
    dialect: OpenAiDialect(modelFilter: (m) => !_named(m, const <String>['image', 'imagine', 'video', 'tts', 'voice', 'transcribe', 'embed'])),
  );

  static final LlmProvider mistral = LlmProvider(
    id: 'mistral',
    name: 'Mistral',
    protocol: LlmProtocol.openAiChat,
    baseUrl: 'https://api.mistral.ai/v1',
    keyPage: 'https://console.mistral.ai/api-keys',
    models: const <String>['mistral-large-latest', 'mistral-medium-latest', 'mistral-small-latest'],
    dialect: OpenAiDialect(
      toolPictures: ToolPictures.inTool,
      imageUrlAsString: true,
      modelFilter: (m) {
        final c = m['capabilities'];
        if (c is Map && (c['completion_chat'] == false || c['function_calling'] == false)) return false;
        return !_named(m, const <String>['embed', 'moderation', 'ocr', 'voxtral', 'transcribe', 'tts']);
      },
    ),
  );

  static const LlmProvider custom = LlmProvider(
    id: 'custom',
    name: 'Other (OpenAI-compatible)',
    protocol: LlmProtocol.openAiChat,
    baseUrl: '',
    keyPage: '',
  );

  /// Every choice, in the order the picker shows them.
  static final List<LlmProvider> all = <LlmProvider>[anthropic, openAi, gemini, openRouter, groq, deepSeek, xai, mistral, custom];

  /// The provider with [id]; Claude when the id is unknown.
  static LlmProvider byId(String? id) => all.firstWhere((p) => p.id == id, orElse: () => anthropic);
}

/// A client whose provider can change while the assistant runs (the wearer
/// picks another one in Settings): requests go to the client in use.
class SwitchingLlmClient extends LlmClient {
  SwitchingLlmClient(this._current) : super(keyProvider: _current.keyProvider, baseUrl: _current.baseUrl, client: _current.httpClient);

  LlmClient _current;

  LlmClient get current => _current;

  /// From now on requests go to [next]; the client before it is closed.
  void use(LlmClient next) {
    final old = _current;
    _current = next;
    if (!identical(old, next) && !identical(old.httpClient, next.httpClient)) old.close();
  }

  @override
  bool get webSearch => _current.webSearch;

  @override
  Stream<ApiEvent> stream(LlmRequest request, {Duration timeout = const Duration(seconds: 90)}) => _current.stream(request, timeout: timeout);

  @override
  Future<List<LlmModel>> listModels({Duration timeout = const Duration(seconds: 20)}) => _current.listModels(timeout: timeout);

  @override
  Future<Map<String, Object?>?> warm(LlmRequest request, {Duration timeout = const Duration(seconds: 30)}) => _current.warm(request, timeout: timeout);

  @override
  void close() => _current.close();
}

/// What a key check found.
enum KeyState {
  /// The key works.
  ok,

  /// The provider rejected the key.
  wrongKey,

  /// The key is right but the account cannot pay for a request.
  noCredit,

  /// Nothing reached the provider.
  noNetwork,

  /// The provider answered that it is busy or limits the rate: the key may
  /// well be right.
  busy,

  /// The key is right but this model is not available to it.
  noModel,

  /// Anything else.
  failed,
}

class KeyCheck {
  const KeyCheck(this.state, this.message);
  final KeyState state;

  /// One plain line for the wearer.
  final String message;

  bool get ok => state == KeyState.ok;

  /// The key itself was not refused: it can be kept and tried later.
  bool get keyMayBeRight => state != KeyState.wrongKey && state != KeyState.ok;

  /// From one of [LlmError]'s types.
  static KeyCheck fromError(String type) => switch (type) {
        LlmError.noKey => const KeyCheck(KeyState.wrongKey, 'Enter a key first.'),
        LlmError.authentication => const KeyCheck(KeyState.wrongKey, 'This key was rejected. Check that it is copied in full.'),
        LlmError.permission => const KeyCheck(KeyState.noModel, 'This key is not allowed to use that model.'),
        LlmError.billing => const KeyCheck(KeyState.noCredit, 'The key works, but the account has no credit.'),
        LlmError.rateLimit => const KeyCheck(KeyState.busy, 'The provider limits requests right now. Try again in a moment.'),
        LlmError.overloaded || LlmError.server => const KeyCheck(KeyState.busy, 'The provider is busy right now. Try again in a moment.'),
        LlmError.notFound => const KeyCheck(KeyState.noModel, 'That model is not available for this key. Pick another one.'),
        LlmError.timeout || LlmError.connection || LlmError.cut => const KeyCheck(KeyState.noNetwork, 'No connection. Check the internet and try again.'),
        _ => const KeyCheck(KeyState.failed, 'The provider refused the request. Check the model and the address.'),
      };
}

/// Checks a language model key with one real, tiny request to [model]: the
/// key, the model and the credit are proven by the same call. A reply cut
/// at the token limit still proves all three.
Future<KeyCheck> checkLlmKey(LlmClient client, String model, {Duration timeout = const Duration(seconds: 30)}) async {
  if (model.trim().isEmpty) return const KeyCheck(KeyState.noModel, 'Pick a model first.');
  final request = LlmRequest(
    model: model.trim(),
    system: 'Reply with the single word OK.',
    messages: const <Map<String, Object?>>[
      <String, Object?>{
        'role': 'user',
        'content': <Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': 'OK?'},
        ],
      },
    ],
    maxTokens: 256,
  );
  try {
    await for (final e in client.stream(request, timeout: timeout)) {
      if (e is ApiErrorEvent) return KeyCheck.fromError(e.type);
      if (e is MessageDoneEvent) return const KeyCheck(KeyState.ok, 'The key works.');
    }
  } catch (_) {
    return const KeyCheck(KeyState.noNetwork, 'No connection. Check the internet and try again.');
  }
  return const KeyCheck(KeyState.failed, 'The provider did not answer.');
}
