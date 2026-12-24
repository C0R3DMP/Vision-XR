/// What every language model provider speaks to the loop: one request shape
/// in, one stream of events out. The conversation itself is kept in one
/// neutral form (below); each provider's client translates it to its own
/// wire format and back.
///
/// The neutral conversation is a list of messages, `{'role': 'user' |
/// 'assistant', 'content': [blocks]}`, with these blocks:
///
/// - `{'type': 'text', 'text': ...}`
/// - `{'type': 'image', 'source': {'type': 'base64', 'media_type': ..., 'data': ...}}`
/// - `{'type': 'tool_use', 'id': ..., 'name': ..., 'input': {...}}` (assistant)
/// - `{'type': 'tool_result', 'tool_use_id': ..., 'content': [text and image
///   blocks], 'is_error': true}` (user)
///
/// An assistant message is the `content` of a [MessageDoneEvent], echoed
/// back as it came: a client may leave blocks of its own in it (thinking
/// with a signature, a server tool's result) or private fields on a block
/// (keys that start with an underscore), and reads them again when the
/// message returns to it.
library;

/// Token usage of one request.
class ApiUsage {
  ApiUsage({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cacheCreationInputTokens = 0,
    this.cacheReadInputTokens = 0,
  });

  int inputTokens;
  int outputTokens;
  int cacheCreationInputTokens;
  int cacheReadInputTokens;

  /// The part of [cacheCreationInputTokens] written with the 1-hour TTL
  /// (Claude: `usage.cache_creation.ephemeral_1h_input_tokens`), priced at 2x input.
  int cacheCreation1hTokens = 0;

  void _merge1h(Map<String, Object?> u) {
    final c = u['cache_creation'];
    if (c is Map && c['ephemeral_1h_input_tokens'] is num) cacheCreation1hTokens = (c['ephemeral_1h_input_tokens'] as num).toInt();
  }

  /// Claude's `message_start` usage.
  void mergeStart(Map<String, Object?> u) {
    inputTokens = (u['input_tokens'] as num?)?.toInt() ?? inputTokens;
    cacheCreationInputTokens = (u['cache_creation_input_tokens'] as num?)?.toInt() ?? cacheCreationInputTokens;
    cacheReadInputTokens = (u['cache_read_input_tokens'] as num?)?.toInt() ?? cacheReadInputTokens;
    outputTokens = (u['output_tokens'] as num?)?.toInt() ?? outputTokens;
    _merge1h(u);
  }

  /// Claude's `message_delta` usage.
  void mergeDelta(Map<String, Object?> u) {
    outputTokens = (u['output_tokens'] as num?)?.toInt() ?? outputTokens;
    if (u['input_tokens'] != null) inputTokens = (u['input_tokens'] as num).toInt();
    if (u['cache_read_input_tokens'] != null) cacheReadInputTokens = (u['cache_read_input_tokens'] as num).toInt();
    if (u['cache_creation_input_tokens'] != null) {
      cacheCreationInputTokens = (u['cache_creation_input_tokens'] as num).toInt();
    }
    _merge1h(u);
  }

  /// Cost in USD for [model] at the Claude API list prices (2026-11). Other
  /// providers' prices are not known here: their cost reads as 0.
  double costUsd(String model) {
    final (inp, out, read, write) = switch (model) {
      final m when m.startsWith('claude-fable-5-2') => (8.0, 40.0, 0.20, 10.0),
      final m when m.startsWith('claude-opus-5-5') => (4.0, 20.0, 0.20, 5.0),
      final m when m.startsWith('claude-sonnet-5-5') => (2.0, 10.0, 0.10, 2.5),
      final m when m.startsWith('claude-haiku-5-5') => (0.10, 0.50, 0.01, 0.125),
      _ => (0.0, 0.0, 0.0, 0.0),
    };
    final w1h = cacheCreation1hTokens.clamp(0, cacheCreationInputTokens);
    return (inputTokens * inp +
            outputTokens * out +
            cacheReadInputTokens * read +
            (cacheCreationInputTokens - w1h) * write +
            w1h * inp * 2) /
        1e6;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'input': inputTokens,
        'output': outputTokens,
        'cache_read': cacheReadInputTokens,
        'cache_write': cacheCreationInputTokens,
        if (cacheCreation1hTokens > 0) 'cache_write_1h': cacheCreation1hTokens,
      };
}

/// Streaming events the loop cares about.
sealed class ApiEvent {
  const ApiEvent();
}

class MessageStartEvent extends ApiEvent {
  const MessageStartEvent(this.id, this.model, this.usage);
  final String id;
  final String model;
  final Map<String, Object?> usage;
}

class TextDeltaEvent extends ApiEvent {
  const TextDeltaEvent(this.index, this.text);
  final int index;
  final String text;
}

class ThinkingDeltaEvent extends ApiEvent {
  const ThinkingDeltaEvent(this.index, this.text);
  final int index;
  final String text;
}

/// A content block finished. [block] is the complete block in the neutral
/// form (text, tool_use with its parsed input, or a block of the provider's
/// own), ready to be echoed back.
class BlockDoneEvent extends ApiEvent {
  const BlockDoneEvent(this.index, this.block);
  final int index;
  final Map<String, Object?> block;
}

/// The reply ended. [stopReason] is one of [StopReason]'s values whatever
/// the provider calls it.
class MessageDoneEvent extends ApiEvent {
  const MessageDoneEvent({required this.stopReason, required this.content, required this.usage, this.stopDetails});
  final String? stopReason;
  final List<Map<String, Object?>> content;
  final ApiUsage usage;
  final Map<String, Object?>? stopDetails;
}

/// The request failed. [type] is one of [LlmError]'s values whatever the
/// provider calls it; [message] is the provider's own words.
class ApiErrorEvent extends ApiEvent {
  const ApiErrorEvent(this.type, this.message, {this.status});
  final String type;
  final String message;
  final int? status;
}

/// Why a reply ended, in the loop's words.
abstract final class StopReason {
  /// The model finished.
  static const String endTurn = 'end_turn';

  /// The model asked for tools; their results go back in the next request.
  static const String toolUse = 'tool_use';

  /// The reply hit the token limit: cut short.
  static const String maxTokens = 'max_tokens';

  /// The provider declined the request (a safety filter).
  static const String refusal = 'refusal';

  /// A server tool is still running (Claude): send the conversation again.
  static const String pauseTurn = 'pause_turn';
}

/// Why a request failed, in the loop's words.
abstract final class LlmError {
  /// No key is stored for the provider.
  static const String noKey = 'no_key';

  /// The key was rejected (401, or a provider's "invalid key" answer).
  static const String authentication = 'authentication_error';

  /// The key is valid but may not do this (403: a region, a model not granted).
  static const String permission = 'permission_error';

  /// No credit: the balance is used up or billing is not set up (402 and
  /// the providers that answer it as 429 or 400).
  static const String billing = 'billing_error';

  /// Too many requests (429).
  static const String rateLimit = 'rate_limit_error';

  /// The provider is over capacity (503, Claude's 529).
  static const String overloaded = 'overloaded_error';

  /// The provider failed (5xx).
  static const String server = 'api_error';

  /// The model does not exist or the key has no access to it (404).
  static const String notFound = 'not_found_error';

  /// The request was refused as malformed (400, 422).
  static const String invalidRequest = 'invalid_request_error';

  /// Nothing came back in time.
  static const String timeout = 'timeout';

  /// No connection to the provider.
  static const String connection = 'connection';

  /// The stream ended before the reply did.
  static const String cut = 'stream_cut';

  /// The reply could not be used (a broken tool call, a blocked answer).
  static const String badResponse = 'bad_response';

  /// From an HTTP status alone, when the body says nothing better.
  static String fromStatus(int status) => switch (status) {
        401 => authentication,
        402 => billing,
        403 => permission,
        404 => notFound,
        408 => timeout,
        429 => rateLimit,
        503 || 529 => overloaded,
        >= 500 => server,
        _ => invalidRequest,
      };

  /// A short line for the wearer, never the provider's raw text.
  static String friendly(String type) => switch (type) {
        noKey => 'No API key yet. Add it in Settings.',
        authentication => 'The API key was rejected. Check it in Settings.',
        permission => 'This key is not allowed to use that model.',
        billing => 'The account has no credit left.',
        rateLimit => 'Too many requests right now, try again in a moment.',
        overloaded => 'The service is busy, try again.',
        server => 'The service had a problem, try again.',
        notFound => 'That model is not available for this key.',
        timeout => 'The request timed out.',
        connection => 'No connection.',
        cut => 'The connection dropped, try again.',
        badResponse => 'The reply could not be used, try again.',
        _ => 'The request was refused.',
      };
}

/// One request to a language model, provider-neutral.
class LlmRequest {
  const LlmRequest({
    required this.model,
    required this.system,
    required this.messages,
    this.tools = const <Map<String, Object?>>[],
    this.maxTokens = 8192,
    this.effort = 'low',
    this.webSearch = false,
    this.cacheTtl,
  });

  final String model;

  /// The system prompt, one text.
  final String system;

  /// The conversation in the neutral form (see the library comment).
  final List<Map<String, Object?>> messages;

  /// Client tools: `{'name', 'description', 'input_schema'}` each (JSON
  /// Schema, an object with every property required). A provider may read
  /// further keys it knows (`strict`, `eager_input_streaming`).
  final List<Map<String, Object?>> tools;

  final int maxTokens;

  /// How hard the model should think: `low`, `medium` or `high`. Sent where
  /// the provider has such a setting, left out where it has none.
  final String effort;

  /// Add the provider's own web search where it has one that works beside
  /// client tools (Claude). Ignored elsewhere.
  final bool webSearch;

  /// Prompt cache lifetime for the tools and the system prompt where the
  /// provider caches on request (Claude: `5m` when null, or `1h`).
  final String? cacheTtl;
}

/// A model a key can use, for the picker.
class LlmModel {
  const LlmModel(this.id, {this.label});
  final String id;

  /// The provider's display name, when it gives one.
  final String? label;

  @override
  String toString() => id;
}

/// A call outside the stream failed (the model list, the key check).
class LlmException implements Exception {
  LlmException(this.type, this.message, {this.status});

  /// One of [LlmError]'s values.
  final String type;
  final String message;
  final int? status;

  @override
  String toString() => 'LlmException($type${status == null ? '' : ', $status'})';
}
