import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'llm_client.dart';

/// Where a tool result's pictures go in a Chat Completions conversation.
enum ToolPictures {
  /// In a `user` message right after the tool messages (a `tool` message
  /// carries text only at most providers).
  followingUser,

  /// Inside the `tool` message as content parts: Mistral, which refuses a
  /// `user` message right after a `tool` message.
  inTool,
}

/// How the request asks for less or more thinking.
enum EffortStyle {
  /// Not sent.
  none,

  /// `reasoning_effort: low | medium | high` (OpenAI's name; DeepSeek and
  /// Groq take it too).
  reasoningEffort,

  /// `reasoning: {effort}` (OpenRouter's own, for every model it routes).
  openRouter,
}

/// How one OpenAI-compatible provider differs from the others.
class OpenAiDialect {
  const OpenAiDialect({
    this.maxTokensField = 'max_tokens',
    this.effort = EffortStyle.none,
    this.modelFilter,
    this.modelsPath = '/models',
    this.images = true,
    this.imageModels,
    this.toolPictures = ToolPictures.followingUser,
    this.imageUrlAsString = false,
    this.echoReasoningContent = false,
    this.echoReasoningDetails = false,
  });

  /// `max_completion_tokens` (OpenAI's current name) or `max_tokens`.
  final String maxTokensField;

  final EffortStyle effort;

  /// Keeps the chat models of the provider's list (null: every model).
  final bool Function(Map<String, Object?> model)? modelFilter;

  final String modelsPath;

  /// Pictures are sent (the provider's models can see).
  final bool images;

  /// When only some of the provider's models can see: those that can (null:
  /// all of them, as [images] says).
  final bool Function(String model)? imageModels;

  /// Whether [model] is sent pictures.
  bool seesImages(String model) => images && (imageModels == null || imageModels!(model));

  final ToolPictures toolPictures;

  /// `image_url` as the data URL itself (Mistral's form) rather than
  /// `{url: ...}`.
  final bool imageUrlAsString;

  /// The reply's `reasoning_content` goes back on its assistant message in
  /// the next requests (DeepSeek refuses a tool loop without it).
  final bool echoReasoningContent;

  /// The reply's `reasoning_details` go back on its assistant message
  /// (OpenRouter: how a reasoning model keeps its thinking across tool
  /// calls).
  final bool echoReasoningDetails;
}

/// The OpenAI Chat Completions API (`POST {baseUrl}/chat/completions`) as
/// the OpenAI-compatible providers speak it: OpenRouter, Groq, DeepSeek,
/// xAI, Mistral, or an address the user names. (OpenAI itself is spoken to
/// through its Responses API, `OpenAiResponsesClient`.)
///
/// The neutral conversation is translated on the way out (tool results
/// become `tool` messages; their pictures follow where [OpenAiDialect]
/// says) and the streamed chunks are put together on the way back (a tool
/// call's arguments arrive in pieces; a call is complete when the next one
/// starts or the reply ends).
class OpenAiClient extends LlmClient {
  OpenAiClient({
    required super.keyProvider,
    super.client,
    required super.baseUrl,
    this.dialect = const OpenAiDialect(),
  });

  final OpenAiDialect dialect;
  final ModelQuirks _quirks = ModelQuirks();

  Map<String, String> _headers(String key) => <String, String>{'authorization': 'Bearer $key'};

  String _maxTokensField(String model) {
    if (!_quirks.has(model, 'max_tokens_name')) return dialect.maxTokensField;
    return dialect.maxTokensField == 'max_tokens' ? 'max_completion_tokens' : 'max_tokens';
  }

  /// The request body for [r], without what this model refused.
  Map<String, Object?> buildBody(LlmRequest r) {
    final m = r.model;
    final effortOk = !_quirks.has(m, 'effort');
    return <String, Object?>{
      'model': m,
      'messages': toWire(
        r,
        images: dialect.seesImages(m) && !_quirks.has(m, 'images'),
        systemRole: _quirks.has(m, 'system_role') ? 'developer' : 'system',
        dialect: dialect,
      ),
      if (r.tools.isNotEmpty)
        'tools': <Map<String, Object?>>[
          for (final t in r.tools)
            <String, Object?>{
              'type': 'function',
              'function': <String, Object?>{
                'name': t['name'],
                'description': t['description'] ?? '',
                'parameters': t['input_schema'] ?? const <String, Object?>{'type': 'object', 'properties': <String, Object?>{}},
              },
            },
        ],
      if (!_quirks.has(m, 'max_tokens')) _maxTokensField(m): r.maxTokens,
      if (effortOk && dialect.effort == EffortStyle.reasoningEffort) 'reasoning_effort': r.effort,
      if (effortOk && dialect.effort == EffortStyle.openRouter) 'reasoning': <String, Object?>{'effort': r.effort},
      'stream': true,
    };
  }

  static Map<String, Object?> _image(Map<String, Object?> b, OpenAiDialect dialect) {
    final src = (b['source'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
    final data = '${src['data'] ?? ''}';
    final url = 'data:${src['media_type'] ?? LlmClient.imageType(data)};base64,$data';
    return <String, Object?>{
      'type': 'image_url',
      'image_url': dialect.imageUrlAsString ? url : <String, Object?>{'url': url},
    };
  }

  static const Map<String, Object?> _noPicture = <String, Object?>{
    'type': 'text',
    'text': '(A picture was taken here, but this model cannot see pictures.)',
  };

  /// The neutral conversation as chat messages.
  static List<Map<String, Object?>> toWire(
    LlmRequest r, {
    bool images = true,
    String systemRole = 'system',
    OpenAiDialect dialect = const OpenAiDialect(),
  }) {
    final out = <Map<String, Object?>>[
      if (r.system.isNotEmpty) <String, Object?>{'role': systemRole, 'content': r.system},
    ];
    for (final msg in r.messages) {
      final content = msg['content'];
      final blocks = content is List
          ? <Map<String, Object?>>[
              for (final b in content)
                if (b is Map) b.cast<String, Object?>(),
            ]
          : <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': '${content ?? ''}'},
            ];
      if (msg['role'] == 'assistant') {
        final text = blocks.where((b) => b['type'] == 'text').map((b) => '${b['text'] ?? ''}').join();
        final calls = <Map<String, Object?>>[
          for (final b in blocks)
            if (b['type'] == 'tool_use')
              <String, Object?>{
                'id': b['id'],
                'type': 'function',
                'function': <String, Object?>{'name': b['name'], 'arguments': jsonEncode(b['input'] ?? const <String, Object?>{})},
              },
        ];
        // The reply's own thinking, kept by this client (never another
        // provider's).
        final thought = blocks.where((b) => b['type'] == 'chat_reasoning').firstOrNull;
        final reasoning = thought == null ? '' : '${thought['reasoning_content'] ?? ''}';
        final details = thought == null ? null : thought['reasoning_details'];
        if (text.isEmpty && calls.isEmpty) continue;
        out.add(<String, Object?>{
          'role': 'assistant',
          'content': text.isEmpty ? null : text,
          if (calls.isNotEmpty) 'tool_calls': calls,
          if (dialect.echoReasoningContent && reasoning.isNotEmpty) 'reasoning_content': reasoning,
          if (dialect.echoReasoningDetails && details is List && details.isNotEmpty) 'reasoning_details': details,
        });
        continue;
      }
      // A user message: the tool results first (they must follow the calls),
      // then whatever else it carries, with the results' pictures.
      final parts = <Map<String, Object?>>[];
      for (final b in blocks) {
        if (b['type'] != 'tool_result') continue;
        final inner = b['content'];
        final texts = <String>[];
        final pictures = <Map<String, Object?>>[];
        if (inner is List) {
          for (final c in inner) {
            if (c is! Map) continue;
            if (c['type'] == 'text') {
              // A caption for a picture goes with the picture.
              if (pictures.isNotEmpty) {
                pictures.add(<String, Object?>{'type': 'text', 'text': '${c['text'] ?? ''}'});
              } else {
                texts.add('${c['text'] ?? ''}');
              }
            } else if (c['type'] == 'image') {
              pictures.add(images ? _image(c.cast<String, Object?>(), dialect) : _noPicture);
            }
          }
        } else if (inner != null) {
          texts.add('$inner');
        }
        var text = texts.join('\n');
        if (b['is_error'] == true && !text.toLowerCase().startsWith('error')) text = 'Error: $text';
        if (text.isEmpty) text = 'Done.';
        final realPictures = pictures.any((p) => p['type'] == 'image_url');
        if (realPictures && dialect.toolPictures == ToolPictures.inTool) {
          out.add(<String, Object?>{
            'role': 'tool',
            'tool_call_id': b['tool_use_id'],
            'content': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': text},
              ...pictures,
            ],
          });
          continue;
        }
        if (pictures.isNotEmpty) {
          if (realPictures) {
            text = '$text (picture in the next message)';
            parts.add(<String, Object?>{'type': 'text', 'text': 'Picture for the result of ${b['tool_use_id']}:'});
          }
          parts.addAll(pictures);
        }
        out.add(<String, Object?>{'role': 'tool', 'tool_call_id': b['tool_use_id'], 'content': text});
      }
      for (final b in blocks) {
        if (b['type'] == 'text') {
          final t = '${b['text'] ?? ''}';
          if (t.isNotEmpty) parts.add(<String, Object?>{'type': 'text', 'text': t});
        } else if (b['type'] == 'image') {
          parts.add(images ? _image(b, dialect) : _noPicture);
        }
      }
      if (parts.isEmpty) continue;
      final onlyText = parts.every((p) => p['type'] == 'text');
      final afterTool = out.isNotEmpty && out.last['role'] == 'tool';
      if (afterTool && dialect.toolPictures == ToolPictures.inTool) {
        // Mistral takes no user message right after a tool message: the
        // words join the last tool message instead.
        final last = out.last;
        final lastContent = last['content'];
        last['content'] = <Map<String, Object?>>[
          if (lastContent is String) <String, Object?>{'type': 'text', 'text': lastContent} else ...?(lastContent as List?)?.cast<Map<String, Object?>>(),
          ...parts,
        ];
        continue;
      }
      out.add(<String, Object?>{
        'role': 'user',
        'content': onlyText ? parts.map((p) => p['text']).join('\n') : parts,
      });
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
    if (msg.contains('max_completion_tokens') || msg.contains('max_tokens')) {
      // The other name first; then no limit at all.
      return _quirks.add(m, 'max_tokens_name') || _quirks.add(m, 'max_tokens');
    }
    if (msg.contains('reasoning_effort') || msg.contains('reasoning effort') || msg.contains('reasoning.effort') || msg.contains("'reasoning'")) {
      return _quirks.add(m, 'effort');
    }
    if (msg.contains('developer') || (msg.contains('system') && msg.contains('role'))) return _quirks.add(m, 'system_role');
    if (_hasImages(r) &&
        (msg.contains('image') || msg.contains('vision') || msg.contains('multimodal') || msg.contains('modalit') || msg.contains('content must be a string'))) {
      return _quirks.add(m, 'images');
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
      if (j is Map) {
        final err = j['error'];
        if (err is Map) {
          message = LlmClient.cutText('${err['message'] ?? body}');
          apiType = '${err['type'] ?? ''}';
          code = '${err['code'] ?? ''}';
        } else if (err is String) {
          message = LlmClient.cutText(err);
        } else if (j['message'] != null) {
          message = LlmClient.cutText('${j['message']}');
          apiType = '${j['type'] ?? ''}';
          code = '${j['code'] ?? ''}';
        } else if (j['detail'] != null) {
          message = LlmClient.cutText('${j['detail']}');
        }
      } else if (j is List && j.isNotEmpty && j.first is Map && (j.first as Map)['error'] is Map) {
        // Some compatible endpoints wrap the error in a list.
        message = LlmClient.cutText('${((j.first as Map)['error'] as Map)['message'] ?? body}');
      }
    } catch (_) {}
    return ApiErrorEvent(classify(status, apiType, code, message), message, status: status);
  }

  static const Set<String> _billingCodes = <String>{
    'insufficient_quota',
    'credit_balance_exhausted',
    'billing_hard_limit_reached',
    'billing_not_active',
    'organization_spend_limit_exceeded',
    'project_spend_limit_exceeded',
    'organization_usage_limit_exceeded',
    'insufficient_balance',
    'insufficient_credits',
  };

  /// How the providers word an unknown model when they answer it with a 400:
  /// OpenRouter "x is not a valid model ID", DeepSeek "Model Not Exist",
  /// Mistral "Invalid model: x", and "The model x does not exist".
  static final RegExp _unknownModel = RegExp(r'not a valid model|model not exist|invalid model|model \S+ does not exist|model .{0,80}not found');

  /// The provider's error in the loop's words.
  static String classify(int? status, String apiType, String code, String message) {
    final low = message.toLowerCase();
    if (status == 402 ||
        _billingCodes.contains(code) ||
        _billingCodes.contains(apiType) ||
        low.contains('insufficient balance') ||
        low.contains('insufficient credit') ||
        low.contains('exceeded your current quota') ||
        low.contains('credit balance')) {
      return LlmError.billing;
    }
    if (code == 'invalid_api_key' || apiType == 'invalid_api_key' || apiType == 'authentication_error' || low.contains('incorrect api key')) {
      return LlmError.authentication;
    }
    if (code == 'model_not_found' || code == 'model_not_available' || apiType == 'invalid_model' || _unknownModel.hasMatch(low)) return LlmError.notFound;
    if (apiType == 'service_unavailable_error' || code == 'server_is_overloaded') return LlmError.overloaded;
    if (code == 'rate_limit_exceeded' || apiType == 'rate_limit_error' || apiType == 'requests' || apiType == 'tokens') {
      return LlmError.rateLimit;
    }
    if (status == null) return code.contains('invalid') || apiType.contains('invalid') ? LlmError.invalidRequest : LlmError.server;
    return LlmError.fromStatus(status);
  }

  @override
  Stream<ApiEvent> stream(LlmRequest request, {Duration timeout = const Duration(seconds: 90)}) async* {
    final key = await readKey();
    if (key == null) {
      yield const ApiErrorEvent(LlmError.noKey, 'No API key');
      return;
    }
    final url = Uri.parse('$baseUrl/chat/completions');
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
      yield* _events(res, timeout);
      return;
    }
    yield const ApiErrorEvent(LlmError.invalidRequest, 'The request was refused');
  }

  /// Merges a streamed piece of `reasoning_details` into [all]: the pieces
  /// of one detail share its `index` and their text, summary and data run
  /// together; any other field takes its latest value.
  static void mergeDetail(List<Map<String, Object?>> all, Map<String, Object?> piece) {
    final index = piece['index'];
    final at = index == null ? null : all.where((d) => d['index'] == index && d['type'] == piece['type']).firstOrNull;
    if (at == null) {
      all.add(Map<String, Object?>.from(piece));
      return;
    }
    for (final e in piece.entries) {
      if (e.value == null) continue;
      if ((e.key == 'text' || e.key == 'summary' || e.key == 'data') && e.value is String && at[e.key] is String) {
        at[e.key] = '${at[e.key]}${e.value}';
      } else {
        at[e.key] = e.value;
      }
    }
  }

  Stream<ApiEvent> _events(http.StreamedResponse res, Duration timeout) async* {
    final text = StringBuffer();
    final reasoning = StringBuffer();
    final details = <Map<String, Object?>>[];
    // Tool calls by their index in the reply, in the order they began.
    final calls = <int, _Call>{};
    final order = <int>[];
    final emitted = <int>{};
    final usage = ApiUsage();
    String? finish;
    var started = false;
    var done = false;
    var ids = 0;

    Map<String, Object?> blockOf(_Call c) {
      final raw = c.arguments.toString().trim();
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
        'id': c.id.isEmpty ? 'call_${ids++}' : c.id,
        'name': c.name,
        'input': input is Map ? input : <String, Object?>{},
        '_invalid_json': ?invalid,
      };
    }

    // A text block is index 0; tool call n is block n + 1.
    Iterable<ApiEvent> finishCallsBefore(int? next) sync* {
      for (final i in order) {
        if (emitted.contains(i) || (next != null && i == next)) continue;
        emitted.add(i);
        final c = calls[i]!;
        c.block = blockOf(c);
        yield BlockDoneEvent(i + 1, c.block!);
      }
    }

    MessageDoneEvent message() {
      final content = <Map<String, Object?>>[
        if (reasoning.isNotEmpty || details.isNotEmpty)
          <String, Object?>{
            'type': 'chat_reasoning',
            '_provider': 'openai_compatible',
            if (reasoning.isNotEmpty) 'reasoning_content': reasoning.toString(),
            if (details.isNotEmpty) 'reasoning_details': details,
          },
        if (text.isNotEmpty) <String, Object?>{'type': 'text', 'text': text.toString()},
        for (final i in order) Map<String, Object?>.from(calls[i]!.block ?? blockOf(calls[i]!))..remove('_invalid_json'),
      ];
      final stop = switch (finish) {
        'length' => StopReason.maxTokens,
        'content_filter' => StopReason.refusal,
        // Some servers say "stop" with tool calls in the reply.
        _ => order.isEmpty ? StopReason.endTurn : StopReason.toolUse,
      };
      return MessageDoneEvent(stopReason: stop, content: content, usage: usage);
    }

    try {
      await for (final (_, payload) in LlmClient.sse(res, timeout)) {
        if (payload.trim() == '[DONE]') {
          done = true;
          break;
        }
        Map<String, Object?> j;
        try {
          j = (jsonDecode(payload) as Map).cast<String, Object?>();
        } catch (_) {
          continue;
        }
        // An error inside the stream (OpenRouter and others).
        final err = j['error'];
        if (err != null) {
          final m = err is Map ? err.cast<String, Object?>() : <String, Object?>{'message': '$err'};
          final message = LlmClient.cutText('${m['message'] ?? payload}');
          final code = m['code'];
          yield ApiErrorEvent(classify(code is int ? code : null, '${m['type'] ?? ''}', '${code ?? ''}', message), message, status: code is int ? code : null);
          return;
        }
        if (!started) {
          started = true;
          yield MessageStartEvent('${j['id'] ?? ''}', '${j['model'] ?? ''}', const <String, Object?>{});
        }
        final u = j['usage'];
        if (u is Map) {
          usage.inputTokens = (u['prompt_tokens'] as num?)?.toInt() ?? usage.inputTokens;
          usage.outputTokens = (u['completion_tokens'] as num?)?.toInt() ?? usage.outputTokens;
          final d = u['prompt_tokens_details'];
          if (d is Map && d['cached_tokens'] is num) usage.cacheReadInputTokens = (d['cached_tokens'] as num).toInt();
        }
        final choices = j['choices'];
        if (choices is! List || choices.isEmpty || choices.first is! Map) continue;
        final choice = (choices.first as Map).cast<String, Object?>();
        final delta = (choice['delta'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};

        final piece = _text(delta['content']);
        if (piece.isNotEmpty) {
          text.write(piece);
          yield TextDeltaEvent(0, piece);
        }
        final thought = delta['reasoning_content'] ?? delta['reasoning'];
        if (thought is String && thought.isNotEmpty) {
          if (delta['reasoning_content'] is String) reasoning.write(thought);
          yield ThinkingDeltaEvent(0, thought);
        }
        final rd = delta['reasoning_details'];
        if (rd is List) {
          for (final d in rd) {
            if (d is Map) mergeDetail(details, d.cast<String, Object?>());
          }
        }

        final tc = delta['tool_calls'];
        if (tc is List) {
          for (var n = 0; n < tc.length; n++) {
            final t = tc[n];
            if (t is! Map) continue;
            final index = (t['index'] as num?)?.toInt() ?? n;
            var c = calls[index];
            if (c == null) {
              // A new call began: the ones before it are complete.
              yield* Stream<ApiEvent>.fromIterable(finishCallsBefore(index).toList());
              c = calls[index] = _Call();
              order.add(index);
            }
            if (t['id'] is String && (t['id'] as String).isNotEmpty) c.id = t['id'] as String;
            final f = t['function'];
            if (f is Map) {
              if (f['name'] is String && (f['name'] as String).isNotEmpty) c.name = f['name'] as String;
              final a = f['arguments'];
              if (a is String) {
                c.arguments.write(a);
              } else if (a is Map) {
                c.arguments.write(jsonEncode(a));
              }
            }
          }
        }
        final fr = choice['finish_reason'];
        if (fr is String && fr.isNotEmpty) {
          if (fr == 'error') {
            yield const ApiErrorEvent(LlmError.server, 'The provider ended the reply with an error');
            return;
          }
          // DeepSeek: the reply stopped for want of capacity, or was aborted.
          if (fr == 'insufficient_system_resource') {
            yield const ApiErrorEvent(LlmError.overloaded, 'The provider ran out of capacity for this reply');
            return;
          }
          if (fr == 'aborted') {
            yield const ApiErrorEvent(LlmError.cut, 'The provider aborted the reply');
            return;
          }
          finish = fr;
          yield* Stream<ApiEvent>.fromIterable(finishCallsBefore(null).toList());
        }
      }
    } on TimeoutException {
      yield const ApiErrorEvent(LlmError.timeout, 'The reply stalled');
      return;
    } catch (e) {
      yield ApiErrorEvent(LlmError.cut, 'The connection dropped (${e.runtimeType})');
      return;
    }
    // Complete with a finish reason, with or without the closing [DONE].
    if (finish == null && !done) {
      yield const ApiErrorEvent(LlmError.cut, 'The reply ended early');
      return;
    }
    if (finish == null && text.isEmpty && order.isEmpty) {
      yield const ApiErrorEvent(LlmError.badResponse, 'The reply was empty');
      return;
    }
    yield* Stream<ApiEvent>.fromIterable(finishCallsBefore(null).toList());
    yield message();
  }

  /// A delta's content: a string, or (Mistral) a list of text pieces.
  static String _text(Object? content) {
    if (content is String) return content;
    if (content is List) {
      return content.map((c) => c is Map && c['type'] == 'text' ? '${c['text'] ?? ''}' : '').join();
    }
    return '';
  }

  @override
  Future<List<LlmModel>> listModels({Duration timeout = const Duration(seconds: 20)}) async {
    final key = await readKey();
    if (key == null) throw LlmException(LlmError.noKey, 'No API key');
    final j = await getJson(Uri.parse('$baseUrl${dialect.modelsPath}'), _headers(key), timeout);
    final list = j['data'] ?? j['models'];
    final out = <LlmModel>[];
    final seen = <String>{};
    if (list is List) {
      for (final m in list) {
        if (m is! Map || m['id'] is! String) continue;
        final model = m.cast<String, Object?>();
        if (dialect.modelFilter != null && !dialect.modelFilter!(model)) continue;
        if (seen.add(model['id'] as String)) out.add(LlmModel(model['id'] as String, label: model['name'] as String? ?? model['display_name'] as String?));
      }
    }
    return out;
  }
}

class _Call {
  String id = '';
  String name = '';
  final StringBuffer arguments = StringBuffer();
  Map<String, Object?>? block;
}
