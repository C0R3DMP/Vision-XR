import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'llm_client.dart';

/// Claude over the Anthropic Messages API (`POST /v1/messages`).
///
/// Dart has no official SDK, so this speaks the wire format: SSE events,
/// `input_json_delta` accumulation for tool inputs (tools declare
/// `eager_input_streaming`, so the accumulated JSON is validated by the loop
/// before a tool runs), usage from `message_start` and `message_delta`. The
/// neutral conversation is Claude's own, so messages go out as they are.
/// One `http.Client` is kept so the TLS connection is reused between turns.
class AnthropicClient extends LlmClient {
  AnthropicClient({
    required super.keyProvider,
    super.client,
    super.baseUrl = 'https://api.anthropic.com',
    this.version = '2026-10-21',
    this.fallbackBeta = 'server-side-fallback-2026-07-01',
  });

  /// The `anthropic-version` header.
  final String version;

  /// The beta behind `fallbacks: "default"`: a safety decline is run again
  /// on the fallback model inside the same call.
  final String fallbackBeta;

  final ModelQuirks _quirks = ModelQuirks();

  @override
  bool get webSearch => true;

  /// The server web search tool, for knowledge questions.
  static const Map<String, Object?> webSearchTool = <String, Object?>{
    'type': 'web_search_20260209',
    'name': 'web_search',
    'max_uses': 3,
  };

  /// The variant older models take.
  static const Map<String, Object?> webSearchToolBasic = <String, Object?>{
    'type': 'web_search_20250305',
    'name': 'web_search',
    'max_uses': 3,
  };

  Map<String, String> _headers(String key, {required bool beta}) => <String, String>{
        'x-api-key': key,
        'anthropic-version': version,
        if (beta) 'anthropic-beta': fallbackBeta,
      };

  bool _dropped(String model, String quirk) => _quirks.has(model, quirk);

  /// The request body for [r], without the fields this model refused.
  Map<String, Object?> buildBody(LlmRequest r) {
    final m = r.model;
    final tools = <Map<String, Object?>>[
      for (final t in r.tools)
        <String, Object?>{
          for (final e in t.entries)
            if (!(e.key == 'strict' && _dropped(m, 'strict')) && !(e.key == 'eager_input_streaming' && _dropped(m, 'eager'))) e.key: e.value,
        },
      if (r.webSearch && !_dropped(m, 'web_search')) _dropped(m, 'web_search_new') ? webSearchToolBasic : webSearchTool,
    ];
    return <String, Object?>{
      'model': m,
      'max_tokens': r.maxTokens,
      'system': <Map<String, Object?>>[
        <String, Object?>{
          'type': 'text',
          'text': r.system,
          'cache_control': <String, Object?>{'type': 'ephemeral', if (r.cacheTtl != null && !_dropped(m, 'ttl')) 'ttl': r.cacheTtl},
        },
      ],
      if (tools.isNotEmpty) 'tools': tools,
      if (!_dropped(m, 'effort')) 'output_config': <String, Object?>{'effort': r.effort},
      if (!_dropped(m, 'fallbacks')) 'fallbacks': 'default',
      'messages': <Map<String, Object?>>[for (final msg in r.messages) _wire(msg)],
    };
  }

  /// A message as Claude takes it: without the private fields (keys with a
  /// leading underscore), without another provider's own blocks (its
  /// reasoning, marked `_provider`) and without empty text, which Claude
  /// refuses.
  static Map<String, Object?> _wire(Map<String, Object?> msg) {
    final content = msg['content'];
    if (content is! List) return msg;
    return <String, Object?>{
      'role': msg['role'],
      'content': <Object?>[
        for (final b in content)
          if (b is Map && (b['_provider'] != null || (b['type'] == 'text' && '${b['text'] ?? ''}'.isEmpty)))
            ...const <Object?>[]
          else if (b is Map && b.keys.any((k) => '$k'.startsWith('_')))
            <String, Object?>{
              for (final e in b.entries)
                if (!'${e.key}'.startsWith('_')) '${e.key}': e.value,
            }
          else
            b,
      ],
    };
  }

  /// Learns from a refusal: true when a field this model does not take was
  /// found in the message, so the request is worth sending again without it.
  bool _learn(String model, ApiErrorEvent e, LlmRequest r) {
    if (e.status != 400) return false;
    final msg = e.message.toLowerCase();
    if (msg.contains('effort') || msg.contains('output_config')) return _quirks.add(model, 'effort');
    if (msg.contains('fallback') || msg.contains('anthropic-beta')) return _quirks.add(model, 'fallbacks');
    if (msg.contains('web_search') && r.webSearch) {
      return _quirks.add(model, 'web_search_new') || _quirks.add(model, 'web_search');
    }
    if (msg.contains('eager_input_streaming')) return _quirks.add(model, 'eager');
    if (msg.contains('strict')) return _quirks.add(model, 'strict');
    if (msg.contains('ttl')) return _quirks.add(model, 'ttl');
    return false;
  }

  @override
  ApiErrorEvent errorFromBody(int status, String body) {
    var type = LlmError.fromStatus(status);
    var message = LlmClient.cutText(body);
    try {
      final j = jsonDecode(body);
      final err = j is Map ? j['error'] : null;
      if (err is Map) {
        message = LlmClient.cutText('${err['message'] ?? body}');
        type = _type('${err['type'] ?? ''}', status, message);
      }
    } catch (_) {}
    return ApiErrorEvent(type, message, status: status);
  }

  /// Claude's error type in the loop's words.
  static String _type(String apiType, int? status, String message) {
    final low = message.toLowerCase();
    if (low.contains('credit balance') || apiType == 'billing_error') return LlmError.billing;
    return switch (apiType) {
      'authentication_error' => LlmError.authentication,
      'permission_error' => LlmError.permission,
      'not_found_error' => LlmError.notFound,
      'rate_limit_error' => LlmError.rateLimit,
      'overloaded_error' => LlmError.overloaded,
      'api_error' => LlmError.server,
      'timeout_error' => LlmError.timeout,
      'invalid_request_error' || 'request_too_large' => LlmError.invalidRequest,
      _ => status == null ? LlmError.server : LlmError.fromStatus(status),
    };
  }

  @override
  Stream<ApiEvent> stream(LlmRequest request, {Duration timeout = const Duration(seconds: 90)}) async* {
    final key = await readKey();
    if (key == null) {
      yield const ApiErrorEvent(LlmError.noKey, 'No API key');
      return;
    }
    final url = Uri.parse('$baseUrl/v1/messages');
    // A refused field is dropped and the request sent again, once per field.
    for (var attempt = 0; attempt < 6; attempt++) {
      final body = <String, Object?>{...buildBody(request), 'stream': true};
      final (res, failed) = await postJson(
        url,
        <String, String>{..._headers(key, beta: body.containsKey('fallbacks')), 'accept': 'text/event-stream'},
        body,
        timeout,
      );
      if (res == null) {
        yield failed!;
        return;
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        final e = errorFromBody(res.statusCode, await res.stream.bytesToString());
        if (_learn(request.model, e, request)) continue;
        yield e;
        return;
      }
      yield* _events(res, timeout);
      return;
    }
    yield const ApiErrorEvent(LlmError.invalidRequest, 'The request was refused');
  }

  Stream<ApiEvent> _events(http.StreamedResponse res, Duration timeout) async* {
    final blocks = <int, Map<String, Object?>>{};
    final partialJson = <int, StringBuffer>{};
    final usage = ApiUsage();
    String? stopReason;
    Map<String, Object?>? stopDetails;
    var ended = false;
    try {
      await for (final (name, payload) in LlmClient.sse(res, timeout)) {
        Map<String, Object?> j;
        try {
          j = (jsonDecode(payload) as Map).cast<String, Object?>();
        } catch (_) {
          continue;
        }
        final type = (j['type'] ?? name) as String?;
        switch (type) {
          case 'message_start':
            final m = (j['message'] as Map).cast<String, Object?>();
            final u = (m['usage'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
            usage.mergeStart(u);
            yield MessageStartEvent('${m['id']}', '${m['model']}', u);
          case 'content_block_start':
            final i = (j['index'] as num).toInt();
            final b = Map<String, Object?>.from(j['content_block'] as Map);
            blocks[i] = b;
            // The start block carries an empty input; the deltas fill it.
            if (b['type'] == 'tool_use' || b['type'] == 'server_tool_use') partialJson[i] = StringBuffer();
            if (b['type'] == 'text') b['text'] = '';
            if (b['type'] == 'thinking') b['thinking'] = '';
          case 'content_block_delta':
            final i = (j['index'] as num).toInt();
            final d = (j['delta'] as Map).cast<String, Object?>();
            final b = blocks[i];
            if (b == null) continue;
            switch (d['type']) {
              case 'text_delta':
                final t = d['text'] as String? ?? '';
                b['text'] = (b['text'] as String? ?? '') + t;
                yield TextDeltaEvent(i, t);
              case 'input_json_delta':
                partialJson[i]?.write(d['partial_json'] as String? ?? '');
              case 'thinking_delta':
                final t = d['thinking'] as String? ?? '';
                b['thinking'] = (b['thinking'] as String? ?? '') + t;
                yield ThinkingDeltaEvent(i, t);
              case 'signature_delta':
                b['signature'] = (b['signature'] as String? ?? '') + (d['signature'] as String? ?? '');
              case 'citations_delta':
                final c = d['citation'];
                if (c != null) {
                  final list = (b['citations'] as List<Object?>?) ?? <Object?>[];
                  b['citations'] = <Object?>[...list, c];
                }
              default:
                break;
            }
          case 'content_block_stop':
            final i = (j['index'] as num).toInt();
            final b = blocks[i];
            if (b == null) continue;
            final pj = partialJson.remove(i);
            if (pj != null) {
              final raw = pj.toString().trim();
              if (raw.isEmpty) {
                b['input'] = <String, Object?>{};
              } else {
                try {
                  b['input'] = jsonDecode(raw);
                } catch (_) {
                  b['input'] = <String, Object?>{};
                  b['_invalid_json'] = raw;
                }
              }
            }
            yield BlockDoneEvent(i, b);
          case 'message_delta':
            final d = (j['delta'] as Map?)?.cast<String, Object?>();
            stopReason = d?['stop_reason'] as String? ?? stopReason;
            stopDetails = (d?['stop_details'] as Map?)?.cast<String, Object?>() ?? stopDetails;
            final u = (j['usage'] as Map?)?.cast<String, Object?>();
            if (u != null) usage.mergeDelta(u);
          case 'message_stop':
            ended = true;
            final ordered = blocks.keys.toList()..sort();
            yield MessageDoneEvent(
              stopReason: stopReason,
              content: <Map<String, Object?>>[for (final k in ordered) _clean(blocks[k]!)],
              usage: usage,
              stopDetails: stopDetails,
            );
          case 'error':
            ended = true;
            final e = (j['error'] as Map?)?.cast<String, Object?>();
            final message = LlmClient.cutText('${e?['message'] ?? payload}');
            yield ApiErrorEvent(_type('${e?['type'] ?? ''}', null, message), message);
          default:
            break;
        }
      }
    } on TimeoutException {
      yield const ApiErrorEvent(LlmError.timeout, 'The reply stalled');
      return;
    } catch (e) {
      yield ApiErrorEvent(LlmError.cut, 'The connection dropped (${e.runtimeType})');
      return;
    }
    if (!ended) yield const ApiErrorEvent(LlmError.cut, 'The reply ended early');
  }

  /// Drops the client-only fields so the block can be echoed back verbatim.
  static Map<String, Object?> _clean(Map<String, Object?> b) => Map<String, Object?>.from(b)..remove('_invalid_json');

  @override
  Future<List<LlmModel>> listModels({Duration timeout = const Duration(seconds: 20)}) async {
    final key = await readKey();
    if (key == null) throw LlmException(LlmError.noKey, 'No API key');
    final j = await getJson(Uri.parse('$baseUrl/v1/models?limit=1000'), _headers(key, beta: false), timeout);
    return <LlmModel>[
      for (final m in (j['data'] as List? ?? const <Object?>[]))
        if (m is Map && m['id'] is String) LlmModel(m['id'] as String, label: m['display_name'] as String?),
    ];
  }

  /// Writes or refreshes the prompt cache for [request]'s prefix without a
  /// reply (`max_tokens: 0`, not streamed). Returns the usage, or null
  /// without a key.
  @override
  Future<Map<String, Object?>?> warm(LlmRequest request, {Duration timeout = const Duration(seconds: 30)}) async {
    final key = await readKey();
    if (key == null) return null;
    try {
      final body = <String, Object?>{...buildBody(request), 'max_tokens': 0};
      final res = await httpClient
          .post(
            Uri.parse('$baseUrl/v1/messages'),
            headers: <String, String>{'content-type': 'application/json', ..._headers(key, beta: body.containsKey('fallbacks'))},
            body: jsonEncode(body),
          )
          .timeout(timeout);
      if (res.statusCode != 200) return <String, Object?>{'error': 'http_${res.statusCode}'};
      final j = (jsonDecode(res.body) as Map).cast<String, Object?>();
      return (j['usage'] as Map?)?.cast<String, Object?>() ?? <String, Object?>{};
    } catch (e) {
      return <String, Object?>{'error': e.runtimeType.toString()};
    }
  }
}
