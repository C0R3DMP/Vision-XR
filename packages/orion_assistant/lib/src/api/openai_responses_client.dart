import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'llm_client.dart';
import 'openai_client.dart' show OpenAiClient;

/// OpenAI's Responses API (`POST {baseUrl}/responses`), the route OpenAI
/// gives for function calling with its current models (the GPT-6 model
/// pages, read 2026-11-23: "Tool calling requires the Responses API";
/// Chat Completions takes tools only with reasoning off).
///
/// What is particular to it:
/// - `store: false`: OpenAI keeps no copy of the conversation. The model's
///   reasoning then comes back encrypted in each `reasoning` item, and the
///   next request of the same command sends every output item back exactly
///   as it came (the neutral block keeps it under `_openai_item`).
/// - A tool's result is a `function_call_output` item; its pictures ride in
///   it as `input_image` parts.
/// - The stream is typed events (`response.output_text.delta`,
///   `response.output_item.done`, `response.completed`, ...).
class OpenAiResponsesClient extends LlmClient {
  OpenAiResponsesClient({
    required super.keyProvider,
    super.client,
    super.baseUrl = 'https://api.openai.com/v1',
    this.modelFilter,
  });

  /// Keeps the chat models of the provider's list (null: every model).
  final bool Function(Map<String, Object?> model)? modelFilter;

  final ModelQuirks _quirks = ModelQuirks();

  Map<String, String> _headers(String key) => <String, String>{'authorization': 'Bearer $key'};

  /// The request body for [r], without what this model refused.
  Map<String, Object?> buildBody(LlmRequest r) {
    final m = r.model;
    return <String, Object?>{
      'model': m,
      if (r.system.isNotEmpty) 'instructions': r.system,
      'input': toInput(
        r.messages,
        images: !_quirks.has(m, 'images'),
        picturesInOutput: !_quirks.has(m, 'output_parts'),
      ),
      if (r.tools.isNotEmpty) 'tools': <Map<String, Object?>>[for (final t in r.tools) tool(t)],
      if (r.tools.isNotEmpty) 'tool_choice': 'auto',
      if (!_quirks.has(m, 'max_output_tokens')) 'max_output_tokens': r.maxTokens,
      if (!_quirks.has(m, 'effort')) 'reasoning': <String, Object?>{'effort': r.effort},
      if (!_quirks.has(m, 'include')) 'include': const <String>['reasoning.encrypted_content'],
      'store': false,
      'stream': true,
    };
  }

  /// A neutral tool as a Responses function tool. Strict only when the
  /// schema meets strict mode's rules (every property required, no others
  /// allowed), so a looser schema is never refused.
  static Map<String, Object?> tool(Map<String, Object?> t) {
    final schema = t['input_schema'] ?? const <String, Object?>{'type': 'object', 'properties': <String, Object?>{}};
    return <String, Object?>{
      'type': 'function',
      'name': t['name'],
      'description': t['description'] ?? '',
      'parameters': schema,
      'strict': strictOk(schema),
    };
  }

  /// Whether [s] meets strict mode: each object lists every property as
  /// required and allows no others, all the way down.
  static bool strictOk(Object? s) {
    if (s is! Map) return true;
    if (s['type'] == 'object') {
      final props = s['properties'];
      final required = s['required'];
      if (s['additionalProperties'] != false) return false;
      if (props is Map) {
        if (required is! List || props.keys.any((k) => !required.contains(k))) return false;
        if (props.values.any((v) => !strictOk(v))) return false;
      }
    }
    if (s['items'] != null && !strictOk(s['items'])) return false;
    return true;
  }

  static List<Map<String, Object?>> _blocks(Object? content) => content is List
      ? <Map<String, Object?>>[
          for (final b in content)
            if (b is Map) b.cast<String, Object?>(),
        ]
      : <Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': '${content ?? ''}'},
        ];

  static String _dataUrl(Map<String, Object?> image) {
    final src = (image['source'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
    final data = '${src['data'] ?? ''}';
    return 'data:${src['media_type'] ?? LlmClient.imageType(data)};base64,$data';
  }

  static const Map<String, Object?> _noPicture = <String, Object?>{
    'type': 'input_text',
    'text': '(A picture was taken here, but this model cannot see pictures.)',
  };

  /// The neutral conversation as Responses input items. The model's own
  /// earlier items go back exactly as they came; another provider's turns
  /// become plain assistant text and function calls.
  static List<Map<String, Object?>> toInput(List<Map<String, Object?>> messages, {bool images = true, bool picturesInOutput = true}) {
    final out = <Map<String, Object?>>[];
    for (final msg in messages) {
      final blocks = _blocks(msg['content']);
      if (msg['role'] == 'assistant') {
        for (final b in blocks) {
          final item = b['_openai_item'];
          if (item is Map) {
            out.add(item.cast<String, Object?>());
            continue;
          }
          if (b['type'] == 'text') {
            final text = '${b['text'] ?? ''}';
            if (text.isNotEmpty) out.add(<String, Object?>{'role': 'assistant', 'content': text});
          } else if (b['type'] == 'tool_use') {
            out.add(<String, Object?>{
              'type': 'function_call',
              'call_id': b['id'],
              'name': b['name'],
              'arguments': jsonEncode(b['input'] ?? const <String, Object?>{}),
            });
          }
          // Anything else is another provider's own (its reasoning): left out.
        }
        continue;
      }
      // A user turn: the tool results first (they answer the calls just
      // before), then whatever else it carries.
      final loose = <Map<String, Object?>>[];
      for (final b in blocks) {
        if (b['type'] != 'tool_result') continue;
        final inner = b['content'];
        final texts = <String>[];
        final pictures = <Map<String, Object?>>[];
        if (inner is List) {
          for (final c in inner) {
            if (c is! Map) continue;
            if (c['type'] == 'text') {
              texts.add('${c['text'] ?? ''}');
            } else if (c['type'] == 'image') {
              pictures.add(images ? <String, Object?>{'type': 'input_image', 'image_url': _dataUrl(c.cast<String, Object?>())} : _noPicture);
            }
          }
        } else if (inner != null) {
          texts.add('$inner');
        }
        var text = texts.join('\n');
        if (b['is_error'] == true && !text.toLowerCase().startsWith('error')) text = 'Error: $text';
        if (text.isEmpty) text = 'Done.';
        final Object output;
        if (pictures.isEmpty) {
          output = text;
        } else if (picturesInOutput) {
          output = <Map<String, Object?>>[
            <String, Object?>{'type': 'input_text', 'text': text},
            ...pictures,
          ];
        } else {
          output = '$text (picture in the next message)';
          loose.add(<String, Object?>{'type': 'input_text', 'text': 'Picture for the result of ${b['tool_use_id']}:'});
          loose.addAll(pictures);
        }
        out.add(<String, Object?>{'type': 'function_call_output', 'call_id': b['tool_use_id'], 'output': output});
      }
      final parts = <Map<String, Object?>>[...loose];
      for (final b in blocks) {
        if (b['type'] == 'text') {
          final text = '${b['text'] ?? ''}';
          if (text.isNotEmpty) parts.add(<String, Object?>{'type': 'input_text', 'text': text});
        } else if (b['type'] == 'image') {
          parts.add(images ? <String, Object?>{'type': 'input_image', 'image_url': _dataUrl(b)} : _noPicture);
        }
      }
      if (parts.isNotEmpty) out.add(<String, Object?>{'role': 'user', 'content': parts});
    }
    return out;
  }

  bool _hasImages(LlmRequest r) {
    bool inBlocks(Object? content) {
      if (content is! List) return false;
      for (final b in content) {
        if (b is! Map) continue;
        if (b['type'] == 'image') return true;
        if (b['type'] == 'tool_result' && inBlocks(b['content'])) return true;
      }
      return false;
    }

    return r.messages.any((m) => inBlocks(m['content']));
  }

  /// Learns from a refusal: true when the request is worth sending again
  /// in another shape.
  bool _learn(LlmRequest r, ApiErrorEvent e) {
    if (e.status != 400 && e.status != 422) return false;
    final m = r.model;
    final msg = e.message.toLowerCase();
    if (msg.contains('encrypted_content') || msg.contains("'include'") || msg.contains('include[')) return _quirks.add(m, 'include');
    if (msg.contains('reasoning.effort') || msg.contains('reasoning effort') || msg.contains("'reasoning'")) return _quirks.add(m, 'effort');
    if (msg.contains('max_output_tokens')) return _quirks.add(m, 'max_output_tokens');
    if (_hasImages(r) && (msg.contains('image') || msg.contains('function_call_output'))) {
      // Pictures beside the result first, then no pictures at all.
      return _quirks.add(m, 'output_parts') || (msg.contains('image') && _quirks.add(m, 'images'));
    }
    return false;
  }

  @override
  ApiErrorEvent errorFromBody(int status, String body) {
    var message = LlmClient.cutText(body);
    var apiType = '';
    var code = '';
    try {
      final j = jsonDecode(body);
      final err = j is Map ? j['error'] : null;
      if (err is Map) {
        message = LlmClient.cutText('${err['message'] ?? body}');
        apiType = '${err['type'] ?? ''}';
        code = '${err['code'] ?? ''}';
      }
    } catch (_) {}
    return ApiErrorEvent(OpenAiClient.classify(status, apiType, code, message), message, status: status);
  }

  @override
  Stream<ApiEvent> stream(LlmRequest request, {Duration timeout = const Duration(seconds: 90)}) async* {
    final key = await readKey();
    if (key == null) {
      yield const ApiErrorEvent(LlmError.noKey, 'No API key');
      return;
    }
    final url = Uri.parse('$baseUrl/responses');
    for (var attempt = 0; attempt < 6; attempt++) {
      final (res, failed) = await postJson(url, <String, String>{..._headers(key), 'accept': 'text/event-stream'}, buildBody(request), timeout);
      if (res == null) {
        yield failed!;
        return;
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        final e = errorFromBody(res.statusCode, await res.stream.bytesToString());
        if (_learn(request, e)) continue;
        yield e;
        return;
      }
      yield* _events(res, request.model, timeout);
      return;
    }
    yield const ApiErrorEvent(LlmError.invalidRequest, 'The request was refused');
  }

  /// One output item as a neutral block (null for an item the loop has no
  /// use for and that need not go back, such as a web search's record).
  static Map<String, Object?>? blockOf(Map<String, Object?> item) {
    switch (item['type']) {
      case 'function_call':
        final raw = '${item['arguments'] ?? ''}'.trim();
        Object? input = <String, Object?>{};
        String? invalid;
        if (raw.isNotEmpty) {
          try {
            input = jsonDecode(raw);
          } catch (_) {
            invalid = raw;
          }
        }
        return <String, Object?>{
          'type': 'tool_use',
          'id': '${item['call_id'] ?? item['id'] ?? ''}',
          'name': '${item['name'] ?? ''}',
          'input': input is Map ? input : <String, Object?>{},
          '_invalid_json': ?invalid,
          '_openai_item': item,
        };
      case 'message':
        final text = StringBuffer();
        final content = item['content'];
        if (content is List) {
          for (final c in content) {
            if (c is Map && c['type'] == 'output_text') text.write('${c['text'] ?? ''}');
            if (c is Map && c['type'] == 'refusal') text.write('${c['refusal'] ?? ''}');
          }
        }
        return <String, Object?>{'type': 'text', 'text': text.toString(), '_openai_item': item};
      case 'reasoning':
        return <String, Object?>{'type': 'openai_reasoning', '_provider': 'openai', '_openai_item': item};
      default:
        return null;
    }
  }

  static bool _refused(Map<String, Object?> item) {
    final content = item['content'];
    return item['type'] == 'message' && content is List && content.any((c) => c is Map && c['type'] == 'refusal');
  }

  Stream<ApiEvent> _events(http.StreamedResponse res, String model, Duration timeout) async* {
    // The finished output items by their place in the reply.
    final items = <int, Map<String, Object?>>{};
    final usage = ApiUsage();
    var started = false;
    var ended = false;
    try {
      await for (final (name, payload) in LlmClient.sse(res, timeout)) {
        if (payload.trim() == '[DONE]') break;
        Map<String, Object?> j;
        try {
          j = (jsonDecode(payload) as Map).cast<String, Object?>();
        } catch (_) {
          continue;
        }
        final type = '${j['type'] ?? name ?? ''}';
        switch (type) {
          case 'response.created':
            final r = (j['response'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
            started = true;
            yield MessageStartEvent('${r['id'] ?? ''}', '${r['model'] ?? model}', const <String, Object?>{});
          case 'response.output_text.delta' || 'response.refusal.delta':
            if (!started) {
              started = true;
              yield MessageStartEvent('', model, const <String, Object?>{});
            }
            final d = '${j['delta'] ?? ''}';
            if (d.isNotEmpty) yield TextDeltaEvent((j['output_index'] as num?)?.toInt() ?? 0, d);
          case 'response.reasoning_summary_text.delta':
            final d = '${j['delta'] ?? ''}';
            if (d.isNotEmpty) yield ThinkingDeltaEvent((j['output_index'] as num?)?.toInt() ?? 0, d);
          case 'response.output_item.done':
            final item = (j['item'] as Map?)?.cast<String, Object?>();
            if (item == null) continue;
            final i = (j['output_index'] as num?)?.toInt() ?? items.length;
            items[i] = item;
            final block = blockOf(item);
            if (block != null && item['type'] != 'reasoning') yield BlockDoneEvent(i, block);
          case 'response.completed' || 'response.incomplete':
            ended = true;
            final r = (j['response'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
            final u = r['usage'];
            if (u is Map) {
              final cached = ((u['input_tokens_details'] as Map?)?['cached_tokens'] as num?)?.toInt() ?? 0;
              usage
                ..cacheReadInputTokens = cached
                ..inputTokens = ((u['input_tokens'] as num?)?.toInt() ?? 0) - cached
                ..outputTokens = (u['output_tokens'] as num?)?.toInt() ?? 0;
            }
            // The response's own list is the whole reply; the items seen
            // done are the same ones when it is missing.
            final output = r['output'] is List && (r['output'] as List).isNotEmpty
                ? <Map<String, Object?>>[
                    for (final o in r['output'] as List)
                      if (o is Map) o.cast<String, Object?>(),
                  ]
                : <Map<String, Object?>>[for (final k in items.keys.toList()..sort()) items[k]!];
            final content = <Map<String, Object?>>[
              for (final o in output) ?blockOf(o),
            ].map((b) => Map<String, Object?>.from(b)..remove('_invalid_json')).toList();
            final reason = '${(r['incomplete_details'] as Map?)?['reason'] ?? ''}';
            final String stop;
            if (type == 'response.incomplete' || r['status'] == 'incomplete') {
              stop = reason == 'content_filter' ? StopReason.refusal : StopReason.maxTokens;
            } else if (output.any(_refused)) {
              stop = StopReason.refusal;
            } else if (output.any((o) => o['type'] == 'function_call')) {
              stop = StopReason.toolUse;
            } else {
              stop = StopReason.endTurn;
            }
            yield MessageDoneEvent(stopReason: stop, content: content, usage: usage);
          case 'response.failed':
            ended = true;
            final r = (j['response'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
            final e = (r['error'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
            final message = LlmClient.cutText('${e['message'] ?? 'The reply failed'}');
            yield ApiErrorEvent(OpenAiClient.classify(null, '', '${e['code'] ?? ''}', message), message);
          case 'error':
            ended = true;
            final e = j['error'] is Map ? (j['error'] as Map).cast<String, Object?>() : j;
            final message = LlmClient.cutText('${e['message'] ?? payload}');
            yield ApiErrorEvent(OpenAiClient.classify(null, '${e['type'] ?? ''}', '${e['code'] ?? ''}', message), message);
          default:
            break;
        }
        if (ended) break;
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

  @override
  Future<List<LlmModel>> listModels({Duration timeout = const Duration(seconds: 20)}) async {
    final key = await readKey();
    if (key == null) throw LlmException(LlmError.noKey, 'No API key');
    final j = await getJson(Uri.parse('$baseUrl/models'), _headers(key), timeout);
    final out = <LlmModel>[];
    final list = j['data'];
    if (list is List) {
      for (final m in list) {
        if (m is! Map || m['id'] is! String) continue;
        final model = m.cast<String, Object?>();
        if (modelFilter != null && !modelFilter!(model)) continue;
        out.add(LlmModel(model['id'] as String));
      }
    }
    return out;
  }
}
