import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'llm_client.dart';

/// Google Gemini over the GenerateContent API
/// (`POST /v1beta/models/{model}:streamGenerateContent?alt=sse`).
///
/// What is particular to it:
/// - the key goes in the `x-goog-api-key` header, never in the address;
/// - a function call arrives whole in one part, with an `id` and, on the
///   first call of a step, a `thoughtSignature`. Every part of the model's
///   turn is kept as it came (`_gemini_part` on the neutral block) and sent
///   back unchanged, in order, because a missing signature is a 400;
/// - a tool's result is a `functionResponse` part in a `user` turn, with the
///   call's `id` and `name`; its pictures ride inside it (`parts` with
///   `inlineData`, each named and referenced once from the response).
class GeminiClient extends LlmClient {
  GeminiClient({
    required super.keyProvider,
    super.client,
    super.baseUrl = 'https://generativelanguage.googleapis.com',
    this.apiVersion = 'v1beta',
  });

  final String apiVersion;
  final ModelQuirks _quirks = ModelQuirks();

  Map<String, String> _headers(String key) => <String, String>{'x-goog-api-key': key};

  static String _level(String effort) => switch (effort) {
        'high' => 'HIGH',
        'medium' => 'MEDIUM',
        _ => 'LOW',
      };

  /// The request body for [r], without what this model refused.
  Map<String, Object?> buildBody(LlmRequest r) {
    final m = r.model;
    return <String, Object?>{
      if (r.system.isNotEmpty)
        'systemInstruction': <String, Object?>{
          'parts': <Map<String, Object?>>[
            <String, Object?>{'text': r.system},
          ],
        },
      'contents': toWire(r, picturesInResponses: !_quirks.has(m, 'response_parts')),
      if (r.tools.isNotEmpty)
        'tools': <Map<String, Object?>>[
          <String, Object?>{
            'functionDeclarations': <Map<String, Object?>>[
              for (final t in r.tools)
                <String, Object?>{
                  'name': t['name'],
                  'description': t['description'] ?? '',
                  'parameters': schema(t['input_schema']),
                },
            ],
          },
        ],
      'generationConfig': <String, Object?>{
        'maxOutputTokens': r.maxTokens,
        if (!_quirks.has(m, 'thinking'))
          'thinkingConfig': <String, Object?>{'thinkingLevel': _level(r.effort)},
      },
    };
  }

  /// A JSON Schema as Gemini's `Schema`: its type names in capitals, and
  /// without the keys it does not know.
  static Object? schema(Object? s) {
    if (s is! Map) return s;
    final out = <String, Object?>{};
    for (final e in s.entries) {
      switch (e.key) {
        case 'additionalProperties' || r'$schema' || 'strict':
          continue;
        case 'type':
          out['type'] = e.value is String ? (e.value as String).toUpperCase() : e.value;
        case 'properties':
          final p = e.value;
          out['properties'] = p is Map ? <String, Object?>{for (final q in p.entries) '${q.key}': schema(q.value)} : p;
        case 'items':
          out['items'] = schema(e.value);
        default:
          out['${e.key}'] = e.value;
      }
    }
    return out;
  }

  /// The neutral conversation as Gemini `contents`.
  static List<Map<String, Object?>> toWire(LlmRequest r, {bool picturesInResponses = true}) {
    // A result names its function: found by the call's id.
    final callName = <String, String>{};
    final callHasId = <String, bool>{};
    for (final msg in r.messages) {
      final content = msg['content'];
      if (msg['role'] != 'assistant' || content is! List) continue;
      for (final b in content) {
        if (b is Map && b['type'] == 'tool_use') {
          callName['${b['id']}'] = '${b['name']}';
          callHasId['${b['id']}'] = b['_gemini_has_id'] != false;
        }
      }
    }

    Map<String, Object?> inline(Map<Object?, Object?> image, {String? name}) {
      final src = (image['source'] as Map?) ?? const <Object?, Object?>{};
      final data = '${src['data'] ?? ''}';
      return <String, Object?>{
        'inlineData': <String, Object?>{
          'mimeType': '${src['media_type'] ?? LlmClient.imageType(data)}',
          'data': data,
          'displayName': ?name,
        },
      };
    }

    final out = <Map<String, Object?>>[];
    var pictures = 0;
    for (final msg in r.messages) {
      final content = msg['content'];
      final blocks = content is List
          ? content.whereType<Map<Object?, Object?>>().toList()
          : <Map<Object?, Object?>>[
              <Object?, Object?>{'type': 'text', 'text': '${content ?? ''}'},
            ];
      final parts = <Map<String, Object?>>[];
      if (msg['role'] == 'assistant') {
        for (final b in blocks) {
          final kept = b['_gemini_part'];
          if (kept is Map) {
            parts.add(kept.cast<String, Object?>());
          } else if (b['type'] == 'text') {
            if ('${b['text'] ?? ''}'.isNotEmpty) parts.add(<String, Object?>{'text': '${b['text']}'});
          } else if (b['type'] == 'tool_use') {
            parts.add(<String, Object?>{
              'functionCall': <String, Object?>{'name': b['name'], 'args': b['input'] ?? const <String, Object?>{}, 'id': b['id']},
            });
          }
        }
        if (parts.isNotEmpty) out.add(<String, Object?>{'role': 'model', 'parts': parts});
        continue;
      }
      // A user turn: the function responses first, then the rest.
      final loose = <Map<String, Object?>>[];
      for (final b in blocks) {
        if (b['type'] != 'tool_result') continue;
        final id = '${b['tool_use_id']}';
        final texts = <String>[];
        final media = <Map<String, Object?>>[];
        final refs = <Map<String, Object?>>[];
        final inner = b['content'];
        if (inner is List) {
          for (final c in inner) {
            if (c is! Map) continue;
            if (c['type'] == 'text') {
              texts.add('${c['text'] ?? ''}');
            } else if (c['type'] == 'image') {
              if (picturesInResponses) {
                final name = 'picture_${++pictures}';
                media.add(inline(c, name: name));
                refs.add(<String, Object?>{r'$ref': name});
              } else {
                loose.add(inline(c));
              }
            }
          }
        } else if (inner != null) {
          texts.add('$inner');
        }
        final text = texts.join('\n');
        parts.add(<String, Object?>{
          'functionResponse': <String, Object?>{
            if (callHasId[id] != false) 'id': id,
            'name': callName[id] ?? 'unknown',
            'response': <String, Object?>{
              b['is_error'] == true ? 'error' : 'result': text.isEmpty ? 'Done.' : text,
              if (refs.length == 1) 'picture': refs.single,
              if (refs.length > 1) 'pictures': refs,
            },
            if (media.isNotEmpty) 'parts': media,
          },
        });
      }
      for (final b in blocks) {
        if (b['type'] == 'text') {
          parts.add(<String, Object?>{'text': '${b['text'] ?? ''}'});
        } else if (b['type'] == 'image') {
          parts.add(inline(b));
        }
      }
      parts.addAll(loose);
      if (parts.isNotEmpty) out.add(<String, Object?>{'role': 'user', 'parts': parts});
    }
    return out;
  }

  bool _learn(LlmRequest r, ApiErrorEvent e) {
    if (e.status != 400) return false;
    final msg = e.message.toLowerCase();
    if (msg.contains('thinking')) return _quirks.add(r.model, 'thinking');
    if (msg.contains('function_response') || msg.contains('functionresponse') || msg.contains('displayname') || msg.contains('display_name')) {
      return _quirks.add(r.model, 'response_parts');
    }
    return false;
  }

  @override
  ApiErrorEvent errorFromBody(int status, String body) {
    var message = LlmClient.cutText(body);
    var apiStatus = '';
    var reason = '';
    try {
      Object? j = jsonDecode(body);
      // The streaming endpoint wraps the error in a list.
      if (j is List && j.isNotEmpty) j = j.first;
      final err = j is Map ? j['error'] : null;
      if (err is Map) {
        message = LlmClient.cutText('${err['message'] ?? body}');
        apiStatus = '${err['status'] ?? ''}';
        final details = err['details'];
        if (details is List) {
          for (final d in details) {
            if (d is Map && d['reason'] is String) reason = d['reason'] as String;
          }
        }
      }
    } catch (_) {}
    return ApiErrorEvent(classify(status, apiStatus, reason, message), message, status: status);
  }

  /// Gemini's error in the loop's words.
  static String classify(int? status, String apiStatus, String reason, String message) {
    final low = message.toLowerCase();
    // A key reported as leaked is refused for good (403 PERMISSION_DENIED).
    if (reason == 'API_KEY_INVALID' ||
        low.contains('api key not valid') ||
        low.contains('api key expired') ||
        low.contains('reported as leaked') ||
        apiStatus == 'UNAUTHENTICATED') {
      return LlmError.authentication;
    }
    if (status == 402 || apiStatus == 'FAILED_PRECONDITION' || low.contains('prepay') || low.contains('billing')) return LlmError.billing;
    return switch (apiStatus) {
      'PERMISSION_DENIED' => LlmError.permission,
      'NOT_FOUND' => LlmError.notFound,
      'RESOURCE_EXHAUSTED' => LlmError.rateLimit,
      'UNAVAILABLE' => LlmError.overloaded,
      'DEADLINE_EXCEEDED' => LlmError.timeout,
      'INTERNAL' => LlmError.server,
      'INVALID_ARGUMENT' => LlmError.invalidRequest,
      _ => status == null ? LlmError.server : (status == 504 ? LlmError.timeout : LlmError.fromStatus(status)),
    };
  }

  @override
  Stream<ApiEvent> stream(LlmRequest request, {Duration timeout = const Duration(seconds: 90)}) async* {
    final key = await readKey();
    if (key == null) {
      yield const ApiErrorEvent(LlmError.noKey, 'No API key');
      return;
    }
    final url = Uri.parse('$baseUrl/$apiVersion/models/${Uri.encodeComponent(request.model)}:streamGenerateContent?alt=sse');
    for (var attempt = 0; attempt < 4; attempt++) {
      final (res, failed) = await postJson(url, _headers(key), buildBody(request), timeout);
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

  static const Set<String> _refusals = <String>{
    'SAFETY',
    'RECITATION',
    'PROHIBITED_CONTENT',
    'BLOCKLIST',
    'SPII',
    'LANGUAGE',
    'IMAGE_SAFETY',
    'IMAGE_PROHIBITED_CONTENT',
    'IMAGE_RECITATION',
  };

  Stream<ApiEvent> _events(http.StreamedResponse res, String model, Duration timeout) async* {
    // The model's turn as neutral blocks, each with the part it came from.
    final content = <Map<String, Object?>>[];
    final usage = ApiUsage();
    String? finish;
    String? blocked;
    var started = false;
    var calls = 0;
    var synthetic = 0;

    try {
      await for (final (_, payload) in LlmClient.sse(res, timeout)) {
        Map<String, Object?> j;
        try {
          Object? decoded = jsonDecode(payload);
          if (decoded is List && decoded.isNotEmpty) decoded = decoded.first;
          j = (decoded as Map).cast<String, Object?>();
        } catch (_) {
          continue;
        }
        if (j['error'] is Map) {
          yield errorFromBody(((j['error'] as Map)['code'] as num?)?.toInt() ?? 500, payload);
          return;
        }
        if (!started) {
          started = true;
          yield MessageStartEvent('${j['responseId'] ?? ''}', '${j['modelVersion'] ?? model}', const <String, Object?>{});
        }
        final u = j['usageMetadata'];
        if (u is Map) {
          final cached = (u['cachedContentTokenCount'] as num?)?.toInt() ?? 0;
          usage.cacheReadInputTokens = cached;
          usage.inputTokens = ((u['promptTokenCount'] as num?)?.toInt() ?? 0) - cached;
          usage.outputTokens = ((u['candidatesTokenCount'] as num?)?.toInt() ?? 0) + ((u['thoughtsTokenCount'] as num?)?.toInt() ?? 0);
        }
        final feedback = j['promptFeedback'];
        if (feedback is Map && feedback['blockReason'] is String) blocked = feedback['blockReason'] as String;

        final candidates = j['candidates'];
        if (candidates is! List || candidates.isEmpty || candidates.first is! Map) continue;
        final candidate = (candidates.first as Map).cast<String, Object?>();
        final parts = (candidate['content'] as Map?)?['parts'];
        if (parts is List) {
          for (final p in parts) {
            if (p is! Map) continue;
            final part = p.cast<String, Object?>();
            final signed = part['thoughtSignature'] != null;
            final call = part['functionCall'];
            if (call is Map) {
              calls++;
              final hasId = call['id'] is String && (call['id'] as String).isNotEmpty;
              final block = <String, Object?>{
                'type': 'tool_use',
                'id': hasId ? call['id'] : 'gemini_call_${synthetic++}',
                'name': '${call['name'] ?? ''}',
                'input': call['args'] is Map ? call['args'] : <String, Object?>{},
                '_gemini_part': part,
                if (!hasId) '_gemini_has_id': false,
              };
              content.add(block);
              yield BlockDoneEvent(content.length - 1, block);
              continue;
            }
            final text = part['text'];
            if (part['thought'] == true) {
              if (text is String && text.isNotEmpty) yield ThinkingDeltaEvent(content.length, text);
              // A thought is not sent back unless it carries a signature.
              if (signed) content.add(<String, Object?>{'type': 'thinking', 'thinking': '', '_provider': 'gemini', '_gemini_part': part});
              continue;
            }
            if (text is String) {
              final last = content.isEmpty ? null : content.last;
              final lastPart = last?['_gemini_part'];
              // Plain text runs together; a signed part stays a part of its own.
              if (!signed && last != null && last['type'] == 'text' && lastPart is Map && lastPart['thoughtSignature'] == null) {
                last['text'] = '${last['text']}$text';
                lastPart['text'] = last['text'];
              } else if (text.isNotEmpty || signed) {
                content.add(<String, Object?>{'type': 'text', 'text': text, '_gemini_part': Map<String, Object?>.from(part)});
              }
              if (text.isNotEmpty) yield TextDeltaEvent(content.length - 1, text);
              continue;
            }
            // Anything else the model sent with a signature goes back too.
            if (signed) content.add(<String, Object?>{'type': 'gemini_part', '_provider': 'gemini', '_gemini_part': part});
          }
        }
        if (candidate['finishReason'] is String) finish = candidate['finishReason'] as String;
      }
    } on TimeoutException {
      yield const ApiErrorEvent(LlmError.timeout, 'The reply stalled');
      return;
    } catch (e) {
      yield ApiErrorEvent(LlmError.cut, 'The connection dropped (${e.runtimeType})');
      return;
    }

    if (finish == null && blocked != null) {
      yield MessageDoneEvent(
        stopReason: StopReason.refusal,
        content: const <Map<String, Object?>>[],
        usage: usage,
        stopDetails: <String, Object?>{'category': blocked},
      );
      return;
    }
    if (finish == null) {
      yield const ApiErrorEvent(LlmError.cut, 'The reply ended early');
      return;
    }
    final String stop;
    if (finish == 'STOP') {
      stop = calls > 0 ? StopReason.toolUse : StopReason.endTurn;
    } else if (finish == 'MAX_TOKENS' || finish == 'CONTINUATION') {
      stop = StopReason.maxTokens;
    } else if (_refusals.contains(finish)) {
      stop = StopReason.refusal;
    } else {
      yield ApiErrorEvent(LlmError.badResponse, 'The reply ended with $finish');
      return;
    }
    yield MessageDoneEvent(stopReason: stop, content: content, usage: usage);
  }

  static const List<String> _notChat = <String>[
    'image', 'tts', 'live', 'embedding', 'transcribe', 'banana', 'omni', 'robotics', 'decision', 'audio', 'computer-use', 'aqa', 'veo', 'imagen',
  ];

  @override
  Future<List<LlmModel>> listModels({Duration timeout = const Duration(seconds: 20)}) async {
    final key = await readKey();
    if (key == null) throw LlmException(LlmError.noKey, 'No API key');
    final out = <LlmModel>[];
    String? page;
    for (var i = 0; i < 5; i++) {
      final j = await getJson(
        Uri.parse('$baseUrl/$apiVersion/models?pageSize=1000${page == null ? '' : '&pageToken=${Uri.encodeQueryComponent(page)}'}'),
        _headers(key),
        timeout,
      );
      for (final m in (j['models'] as List? ?? const <Object?>[])) {
        if (m is! Map || m['name'] is! String) continue;
        final id = (m['name'] as String).replaceFirst('models/', '');
        final methods = m['supportedGenerationMethods'];
        if (methods is List && !methods.contains('generateContent')) continue;
        if (!id.startsWith('gemini') || _notChat.any(id.contains)) continue;
        out.add(LlmModel(id, label: m['displayName'] as String?));
      }
      page = j['nextPageToken'] as String?;
      if (page == null || page.isEmpty) break;
    }
    return out;
  }
}
