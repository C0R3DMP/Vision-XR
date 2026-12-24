import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_assistant/orion_assistant.dart';

/// Every provider adapter against a local HTTP server that replays the
/// response shapes each provider documents (read 2026-11-23): a plain and a
/// streamed reply, one and several tool calls, the errors 401, 429 and 5xx,
/// a stream that ends early and one whose connection drops; then the whole
/// assistant loop (a tool call, its result with a picture, the closing
/// reply) on each provider, checking what goes over the wire.

class Recorded {
  Recorded(this.method, this.uri, this.headers, this.body);
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String body;
  Map<String, Object?> get json => (jsonDecode(body) as Map).cast<String, Object?>();
}

/// One scripted answer.
class Reply {
  Reply.sse(this.chunks, {this.hardCut = false})
      : status = 200,
        body = null;
  Reply.json(this.status, Object json)
      : chunks = null,
        hardCut = false,
        body = jsonEncode(json);

  final int status;
  final List<String>? chunks;
  final String? body;

  /// The connection is dropped in the middle of the stream.
  final bool hardCut;

  Future<void> send(HttpRequest req) async {
    final res = req.response;
    if (hardCut) {
      // Written by hand on the raw socket, so the chunked body can stop in
      // the middle without its terminating chunk.
      final socket = await res.detachSocket(writeHeaders: false);
      socket.write('HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ntransfer-encoding: chunked\r\n\r\n');
      for (final c in chunks!) {
        final bytes = utf8.encode(c);
        socket.write('${bytes.length.toRadixString(16)}\r\n');
        socket.add(bytes);
        socket.write('\r\n');
      }
      await socket.flush();
      socket.destroy();
      return;
    }
    res.statusCode = status;
    if (chunks != null) {
      res.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
      res.bufferOutput = false;
      for (final c in chunks!) {
        res.add(utf8.encode(c));
        await res.flush();
      }
    } else {
      res.headers.contentType = ContentType.json;
      res.add(utf8.encode(body!));
    }
    await res.close();
  }
}

/// A local stand-in for a provider: each request gets the next reply.
class MockProvider {
  late HttpServer _server;
  final List<Recorded> requests = <Recorded>[];
  final List<Reply> replies = <Reply>[];

  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      final headers = <String, String>{};
      req.headers.forEach((name, values) => headers[name] = values.join(','));
      requests.add(Recorded(req.method, req.uri, headers, body));
      final r = replies.isEmpty ? Reply.json(500, <String, Object?>{'error': 'no reply scripted'}) : replies.removeAt(0);
      await r.send(req);
    });
  }

  Future<void> close() => _server.close(force: true);
}

class Call {
  const Call(this.id, this.name, this.args);
  final String id;
  final String name;
  final Map<String, Object?> args;
}

/// What a provider streams and answers, in its own format.
abstract class Fixture {
  /// A reply in [pieces] of text, ending the turn.
  List<String> text(List<String> pieces);

  /// A reply with [calls] (a little text before them when [say] is given).
  List<String> tools(List<Call> calls, {String say = ''});

  /// The start of a reply, then nothing more.
  List<String> cut();

  /// The provider's error body for [status].
  Reply error(int status);
}

String _sse(String? event, Object data, {String nl = '\n'}) => '${event == null ? '' : 'event: $event$nl'}data: ${jsonEncode(data)}$nl$nl';

// Claude ----------------------------------------------------------------------

class AnthropicFixture extends Fixture {
  String _ev(String type, Map<String, Object?> data) => _sse(type, <String, Object?>{'type': type, ...data});

  String _start() => _ev('message_start', <String, Object?>{
        'message': <String, Object?>{
          'id': 'msg_1',
          'type': 'message',
          'role': 'assistant',
          'model': 'claude-sonnet-5-5',
          'content': <Object?>[],
          'usage': <String, Object?>{'input_tokens': 1200, 'cache_read_input_tokens': 800, 'output_tokens': 1},
        },
      });

  List<String> _end(String stop) => <String>[
        _ev('message_delta', <String, Object?>{
          'delta': <String, Object?>{'stop_reason': stop, 'stop_sequence': null},
          'usage': <String, Object?>{'output_tokens': 40},
        }),
        _ev('message_stop', <String, Object?>{}),
      ];

  @override
  List<String> text(List<String> pieces) => <String>[
        _start(),
        _ev('content_block_start', <String, Object?>{'index': 0, 'content_block': <String, Object?>{'type': 'text', 'text': ''}}),
        for (final p in pieces) _ev('content_block_delta', <String, Object?>{'index': 0, 'delta': <String, Object?>{'type': 'text_delta', 'text': p}}),
        _ev('content_block_stop', <String, Object?>{'index': 0}),
        ..._end('end_turn'),
      ];

  @override
  List<String> tools(List<Call> calls, {String say = ''}) {
    final out = <String>[_start()];
    var i = 0;
    if (say.isNotEmpty) {
      out
        ..add(_ev('content_block_start', <String, Object?>{'index': i, 'content_block': <String, Object?>{'type': 'text', 'text': ''}}))
        ..add(_ev('content_block_delta', <String, Object?>{'index': i, 'delta': <String, Object?>{'type': 'text_delta', 'text': say}}))
        ..add(_ev('content_block_stop', <String, Object?>{'index': i}));
      i++;
    }
    for (final c in calls) {
      final json = jsonEncode(c.args);
      final half = json.length ~/ 2;
      out
        ..add(_ev('content_block_start', <String, Object?>{
          'index': i,
          'content_block': <String, Object?>{'type': 'tool_use', 'id': c.id, 'name': c.name, 'input': <String, Object?>{}},
        }))
        ..add(_ev('content_block_delta', <String, Object?>{'index': i, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': json.substring(0, half)}}))
        ..add(_ev('content_block_delta', <String, Object?>{'index': i, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': json.substring(half)}}))
        ..add(_ev('content_block_stop', <String, Object?>{'index': i}));
      i++;
    }
    return out..addAll(_end('tool_use'));
  }

  @override
  List<String> cut() => <String>[
        _start(),
        _ev('content_block_start', <String, Object?>{'index': 0, 'content_block': <String, Object?>{'type': 'text', 'text': ''}}),
        _ev('content_block_delta', <String, Object?>{'index': 0, 'delta': <String, Object?>{'type': 'text_delta', 'text': 'Open'}}),
      ];

  @override
  Reply error(int status) {
    final (type, message) = switch (status) {
      401 => ('authentication_error', 'invalid x-api-key'),
      429 => ('rate_limit_error', 'Number of request tokens has exceeded your per-minute rate limit'),
      529 => ('overloaded_error', 'Overloaded'),
      _ => ('api_error', 'Internal server error'),
    };
    return Reply.json(status, <String, Object?>{
      'type': 'error',
      'error': <String, Object?>{'type': type, 'message': message},
      'request_id': 'req_1',
    });
  }
}

// OpenAI Responses -------------------------------------------------------------

class ResponsesFixture extends Fixture {
  String _ev(String type, Map<String, Object?> data) => _sse(type, <String, Object?>{'type': type, ...data});

  final Map<String, Object?> reasoning = <String, Object?>{
    'type': 'reasoning',
    'id': 'rs_1',
    'summary': <Object?>[],
    'encrypted_content': 'gAAAA-encrypted',
  };

  String _created() => _ev('response.created', <String, Object?>{
        'response': <String, Object?>{'id': 'resp_1', 'object': 'response', 'status': 'in_progress', 'model': 'gpt-6.1-terra', 'output': <Object?>[]},
      });

  String _completed(List<Map<String, Object?>> output, {String status = 'completed'}) => _ev('response.completed', <String, Object?>{
        'response': <String, Object?>{
          'id': 'resp_1',
          'object': 'response',
          'status': status,
          'model': 'gpt-6.1-terra',
          'output': output,
          'usage': <String, Object?>{
            'input_tokens': 1300,
            'input_tokens_details': <String, Object?>{'cached_tokens': 1024},
            'output_tokens': 60,
            'output_tokens_details': <String, Object?>{'reasoning_tokens': 20},
            'total_tokens': 1360,
          },
        },
      });

  Map<String, Object?> _message(String text) => <String, Object?>{
        'type': 'message',
        'id': 'msg_1',
        'status': 'completed',
        'role': 'assistant',
        'content': <Object?>[
          <String, Object?>{'type': 'output_text', 'text': text, 'annotations': <Object?>[]},
        ],
      };

  @override
  List<String> text(List<String> pieces) {
    final m = _message(pieces.join());
    return <String>[
      _created(),
      _ev('response.output_item.added', <String, Object?>{'output_index': 0, 'item': reasoning}),
      _ev('response.output_item.done', <String, Object?>{'output_index': 0, 'item': reasoning}),
      _ev('response.output_item.added', <String, Object?>{
        'output_index': 1,
        'item': <String, Object?>{'type': 'message', 'id': 'msg_1', 'status': 'in_progress', 'role': 'assistant', 'content': <Object?>[]},
      }),
      for (final p in pieces)
        _ev('response.output_text.delta', <String, Object?>{'item_id': 'msg_1', 'output_index': 1, 'content_index': 0, 'delta': p}),
      _ev('response.output_item.done', <String, Object?>{'output_index': 1, 'item': m}),
      _completed(<Map<String, Object?>>[reasoning, m]),
    ];
  }

  @override
  List<String> tools(List<Call> calls, {String say = ''}) {
    final out = <String>[
      _created(),
      _ev('response.output_item.added', <String, Object?>{'output_index': 0, 'item': reasoning}),
      _ev('response.output_item.done', <String, Object?>{'output_index': 0, 'item': reasoning}),
    ];
    final output = <Map<String, Object?>>[reasoning];
    var i = 1;
    if (say.isNotEmpty) {
      final m = _message(say);
      out
        ..add(_ev('response.output_text.delta', <String, Object?>{'item_id': 'msg_1', 'output_index': i, 'content_index': 0, 'delta': say}))
        ..add(_ev('response.output_item.done', <String, Object?>{'output_index': i, 'item': m}));
      output.add(m);
      i++;
    }
    for (final c in calls) {
      final args = jsonEncode(c.args);
      final half = args.length ~/ 2;
      final item = <String, Object?>{'type': 'function_call', 'id': 'fc_${c.id}', 'call_id': c.id, 'name': c.name, 'arguments': args, 'status': 'completed'};
      out
        ..add(_ev('response.output_item.added', <String, Object?>{
          'output_index': i,
          'item': <String, Object?>{...item, 'arguments': '', 'status': 'in_progress'},
        }))
        ..add(_ev('response.function_call_arguments.delta', <String, Object?>{'item_id': 'fc_${c.id}', 'output_index': i, 'delta': args.substring(0, half)}))
        ..add(_ev('response.function_call_arguments.delta', <String, Object?>{'item_id': 'fc_${c.id}', 'output_index': i, 'delta': args.substring(half)}))
        ..add(_ev('response.function_call_arguments.done', <String, Object?>{'item_id': 'fc_${c.id}', 'output_index': i, 'arguments': args}))
        ..add(_ev('response.output_item.done', <String, Object?>{'output_index': i, 'item': item}));
      output.add(item);
      i++;
    }
    return out..add(_completed(output));
  }

  @override
  List<String> cut() => <String>[
        _created(),
        _ev('response.output_text.delta', <String, Object?>{'item_id': 'msg_1', 'output_index': 0, 'content_index': 0, 'delta': 'Open'}),
      ];

  @override
  Reply error(int status) => Reply.json(status, <String, Object?>{
        'error': switch (status) {
          401 => <String, Object?>{'message': 'Incorrect API key provided: sk-...abcd.', 'type': 'invalid_request_error', 'param': null, 'code': 'invalid_api_key'},
          429 => <String, Object?>{'message': 'Rate limit reached for requests', 'type': 'requests', 'param': null, 'code': 'rate_limit_exceeded'},
          503 => <String, Object?>{'message': 'The engine is currently overloaded, please try again later', 'type': 'server_error', 'param': null, 'code': null},
          _ => <String, Object?>{'message': 'The server had an error while processing your request.', 'type': 'server_error', 'param': null, 'code': null},
        },
      });
}

// Gemini ------------------------------------------------------------------------

class GeminiFixture extends Fixture {
  // Gemini's stream ends its lines with CR LF.
  String _chunk(Map<String, Object?> data) => _sse(null, data, nl: '\r\n');

  Map<String, Object?> _candidate(List<Map<String, Object?>> parts, {String? finish}) => <String, Object?>{
        'candidates': <Object?>[
          <String, Object?>{
            'content': <String, Object?>{'parts': parts, 'role': 'model'},
            'finishReason': ?finish,
            'index': 0,
          },
        ],
        if (finish != null)
          'usageMetadata': <String, Object?>{'promptTokenCount': 1500, 'cachedContentTokenCount': 1000, 'candidatesTokenCount': 30, 'thoughtsTokenCount': 12},
        'modelVersion': 'gemini-3.8-flash',
        'responseId': 'resp_g1',
      };

  @override
  List<String> text(List<String> pieces) => <String>[
        for (var i = 0; i < pieces.length; i++)
          _chunk(_candidate(<Map<String, Object?>>[
            <String, Object?>{'text': pieces[i]},
          ], finish: i == pieces.length - 1 ? 'STOP' : null)),
      ];

  @override
  List<String> tools(List<Call> calls, {String say = ''}) => <String>[
        if (say.isNotEmpty)
          _chunk(_candidate(<Map<String, Object?>>[
            <String, Object?>{'text': say},
          ])),
        _chunk(_candidate(<Map<String, Object?>>[
          for (var i = 0; i < calls.length; i++)
            <String, Object?>{
              'functionCall': <String, Object?>{'id': calls[i].id, 'name': calls[i].name, 'args': calls[i].args},
              // The first call of a step carries the thought signature.
              if (i == 0) 'thoughtSignature': 'c2lnbmF0dXJl',
            },
        ], finish: 'STOP')),
      ];

  @override
  List<String> cut() => <String>[
        _chunk(_candidate(<Map<String, Object?>>[
          <String, Object?>{'text': 'Open'},
        ])),
      ];

  @override
  Reply error(int status) => Reply.json(status == 401 ? 400 : status, <String, Object?>{
        'error': switch (status) {
          401 => <String, Object?>{
              'code': 400,
              'message': 'API key not valid. Please pass a valid API key.',
              'status': 'INVALID_ARGUMENT',
              'details': <Object?>[
                <String, Object?>{'@type': 'type.googleapis.com/google.rpc.ErrorInfo', 'reason': 'API_KEY_INVALID', 'domain': 'googleapis.com'},
              ],
            },
          429 => <String, Object?>{'code': 429, 'message': 'Resource has been exhausted (e.g. check quota).', 'status': 'RESOURCE_EXHAUSTED'},
          503 => <String, Object?>{'code': 503, 'message': 'The model is overloaded. Please try again later.', 'status': 'UNAVAILABLE'},
          _ => <String, Object?>{'code': 500, 'message': 'An internal error has occurred.', 'status': 'INTERNAL'},
        },
      });
}

// The OpenAI-compatible providers (Chat Completions) ---------------------------

class ChatFixture extends Fixture {
  ChatFixture({this.reasoningContent, this.reasoningDetails, this.mistralErrors = false});

  /// DeepSeek's thinking, streamed as `reasoning_content`.
  final String? reasoningContent;

  /// OpenRouter's `reasoning_details` pieces.
  final List<Map<String, Object?>>? reasoningDetails;

  /// Mistral's own error body (`message` at the top).
  final bool mistralErrors;

  String _chunk(Map<String, Object?> delta, {String? finish}) => _sse(null, <String, Object?>{
        'id': 'chatcmpl-1',
        'object': 'chat.completion.chunk',
        'created': 1763900000,
        'model': 'm',
        'choices': <Object?>[
          <String, Object?>{'index': 0, 'delta': delta, 'finish_reason': finish},
        ],
      });

  List<String> _thinking() => <String>[
        if (reasoningContent != null) _chunk(<String, Object?>{'role': 'assistant', 'content': '', 'reasoning_content': reasoningContent}),
        for (final d in reasoningDetails ?? const <Map<String, Object?>>[])
          _chunk(<String, Object?>{
            'role': 'assistant',
            'content': '',
            'reasoning_details': <Object?>[d],
          }),
      ];

  static const String _done = 'data: [DONE]\n\n';

  @override
  List<String> text(List<String> pieces) => <String>[
        ..._thinking(),
        for (final p in pieces) _chunk(<String, Object?>{'role': 'assistant', 'content': p}),
        _chunk(<String, Object?>{}, finish: 'stop'),
        _done,
      ];

  @override
  List<String> tools(List<Call> calls, {String say = ''}) {
    final out = <String>[..._thinking()];
    if (say.isNotEmpty) out.add(_chunk(<String, Object?>{'role': 'assistant', 'content': say}));
    for (var i = 0; i < calls.length; i++) {
      final args = jsonEncode(calls[i].args);
      final half = args.length ~/ 2;
      out
        ..add(_chunk(<String, Object?>{
          'tool_calls': <Object?>[
            <String, Object?>{
              'index': i,
              'id': calls[i].id,
              'type': 'function',
              'function': <String, Object?>{'name': calls[i].name, 'arguments': args.substring(0, half)},
            },
          ],
        }))
        ..add(_chunk(<String, Object?>{
          'tool_calls': <Object?>[
            <String, Object?>{
              'index': i,
              'function': <String, Object?>{'arguments': args.substring(half)},
            },
          ],
        }));
    }
    return out
      ..add(_chunk(<String, Object?>{}, finish: 'tool_calls'))
      ..add(_done);
  }

  @override
  List<String> cut() => <String>[
        _chunk(<String, Object?>{'role': 'assistant', 'content': 'Open'}),
      ];

  @override
  Reply error(int status) {
    if (mistralErrors) {
      return Reply.json(status, <String, Object?>{
        'object': 'error',
        'message': switch (status) {
          401 => 'Unauthorized',
          429 => 'Requests rate limit exceeded',
          _ => 'Service unavailable.',
        },
        'type': status == 429 ? 'rate_limited' : (status == 401 ? 'invalid_request_error' : 'internal_server_error'),
        'code': '$status',
      });
    }
    return Reply.json(status, <String, Object?>{
      'error': switch (status) {
        401 => <String, Object?>{'message': 'Invalid API Key', 'type': 'invalid_request_error', 'code': 'invalid_api_key'},
        429 => <String, Object?>{'message': 'Rate limit reached for model in organization on requests per minute', 'type': 'requests', 'code': 'rate_limit_exceeded'},
        503 => <String, Object?>{'message': 'Service Unavailable', 'type': 'service_unavailable_error', 'code': 'server_is_overloaded'},
        _ => <String, Object?>{'message': 'Internal Server Error', 'type': 'internal_server_error', 'code': 'internal_error'},
      },
    });
  }
}

/// One provider under test: how to make its client against the mock, the
/// path its requests go to, its model and its fixture.
class Case {
  Case(this.provider, {required this.urlSuffix, required this.path, required this.model, required this.fixture, this.keyHeader = 'authorization'});

  final LlmProvider provider;

  /// Appended to the mock's address to make the provider's base URL.
  final String urlSuffix;
  final String path;
  final String model;
  final Fixture fixture;

  /// The header that must carry the key.
  final String keyHeader;

  String get name => provider.id;

  LlmClient client(MockProvider mock, {String key = 'test-key'}) => provider.client(keyProvider: () async => key, baseUrl: '${mock.url}$urlSuffix');
}

final List<Case> cases = <Case>[
  Case(LlmProvider.anthropic, urlSuffix: '', path: '/v1/messages', model: 'claude-sonnet-5-5', fixture: AnthropicFixture(), keyHeader: 'x-api-key'),
  Case(LlmProvider.openAi, urlSuffix: '/v1', path: '/v1/responses', model: 'gpt-6.1-terra', fixture: ResponsesFixture()),
  Case(LlmProvider.gemini, urlSuffix: '', path: '/v1beta/models/gemini-3.8-flash:streamGenerateContent', model: 'gemini-3.8-flash', fixture: GeminiFixture(), keyHeader: 'x-goog-api-key'),
  Case(
    LlmProvider.openRouter,
    urlSuffix: '/api/v1',
    path: '/api/v1/chat/completions',
    model: 'anthropic/claude-sonnet-5.5',
    fixture: ChatFixture(reasoningDetails: <Map<String, Object?>>[
      <String, Object?>{'type': 'reasoning.text', 'text': 'He wants ', 'index': 0, 'format': 'anthropic-claude-v1'},
      <String, Object?>{'type': 'reasoning.text', 'text': 'YouTube.', 'signature': 'sig1', 'index': 0, 'format': 'anthropic-claude-v1'},
    ]),
  ),
  Case(LlmProvider.groq, urlSuffix: '/openai/v1', path: '/openai/v1/chat/completions', model: 'openai/gpt-oss-120b', fixture: ChatFixture()),
  Case(LlmProvider.deepSeek, urlSuffix: '', path: '/chat/completions', model: 'deepseek-flash', fixture: ChatFixture(reasoningContent: 'He asked for YouTube; open it.')),
  Case(LlmProvider.xai, urlSuffix: '/v1', path: '/v1/chat/completions', model: 'grok-4.7', fixture: ChatFixture()),
  Case(LlmProvider.mistral, urlSuffix: '/v1', path: '/v1/chat/completions', model: 'mistral-large-latest', fixture: ChatFixture(mistralErrors: true)),
  Case(LlmProvider.custom, urlSuffix: '/v1', path: '/v1/chat/completions', model: 'my-model', fixture: ChatFixture()),
];

LlmRequest request(String model, {List<Map<String, Object?>> tools = const <Map<String, Object?>>[]}) => LlmRequest(
      model: model,
      system: 'You are Orion.',
      messages: const <Map<String, Object?>>[
        <String, Object?>{
          'role': 'user',
          'content': <Map<String, Object?>>[
            <String, Object?>{'type': 'text', 'text': 'Open YouTube.'},
          ],
        },
      ],
      tools: tools,
    );

final Uint8List tinyJpeg = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9]);

void main() {
  late MockProvider mock;

  setUp(() async {
    mock = MockProvider();
    await mock.start();
  });

  tearDown(() => mock.close());

  for (final c in cases) {
    group(c.name, () {
      test('a plain reply: one piece of text, the turn ends', () async {
        mock.replies.add(Reply.sse(c.fixture.text(<String>['Opening YouTube.'])));
        final events = await c.client(mock).stream(request(c.model)).toList();
        final done = events.whereType<MessageDoneEvent>().single;
        expect(done.stopReason, StopReason.endTurn);
        expect(done.content.where((b) => b['type'] == 'text').map((b) => b['text']).join(), 'Opening YouTube.');
        expect(events.whereType<ApiErrorEvent>(), isEmpty);
        // The key went to its own provider's path, in its own header.
        final r = mock.requests.single;
        expect(r.uri.path, c.path);
        expect(r.headers[c.keyHeader], c.keyHeader == 'authorization' ? 'Bearer test-key' : 'test-key');
        expect(r.uri.query, isNot(contains('test-key')), reason: 'the key never goes in the address');
      });

      test('a streamed reply: the pieces arrive in order and join up', () async {
        mock.replies.add(Reply.sse(c.fixture.text(<String>['Open', 'ing You', 'Tube.'])));
        final events = await c.client(mock).stream(request(c.model)).toList();
        expect(events.whereType<TextDeltaEvent>().map((e) => e.text).toList(), <String>['Open', 'ing You', 'Tube.']);
        expect(events.first, isA<MessageStartEvent>());
        final done = events.whereType<MessageDoneEvent>().single;
        expect(done.content.where((b) => b['type'] == 'text').map((b) => b['text']).join(), 'Opening YouTube.');
      });

      test('one tool call: parsed input, the turn asks for tools', () async {
        mock.replies.add(Reply.sse(c.fixture.tools(const <Call>[
          Call('call_a1', 'open_app', <String, Object?>{'name': 'youtube', 'layout': 'wide_video', 'query': ''}),
        ])));
        final events = await c.client(mock).stream(request(c.model, tools: allTools())).toList();
        final blocks = events.whereType<BlockDoneEvent>().map((e) => e.block).where((b) => b['type'] == 'tool_use').toList();
        expect(blocks, hasLength(1));
        expect(blocks.single['id'], 'call_a1');
        expect(blocks.single['name'], 'open_app');
        expect(blocks.single['input'], <String, Object?>{'name': 'youtube', 'layout': 'wide_video', 'query': ''});
        final done = events.whereType<MessageDoneEvent>().single;
        expect(done.stopReason, StopReason.toolUse);
        expect(done.content.where((b) => b['type'] == 'tool_use'), hasLength(1));
      });

      test('several tool calls in one reply, in order, with text before them', () async {
        mock.replies.add(Reply.sse(c.fixture.tools(const <Call>[
          Call('call_b1', 'open_app', <String, Object?>{'name': 'youtube', 'layout': 'wide_video', 'query': 'lo-fi'}),
          Call('call_b2', 'say', <String, Object?>{'text': 'Opening YouTube.'}),
        ], say: 'Sure.')));
        final events = await c.client(mock).stream(request(c.model, tools: allTools())).toList();
        final done = events.whereType<MessageDoneEvent>().single;
        final calls = done.content.where((b) => b['type'] == 'tool_use').toList();
        expect(calls.map((b) => b['id']), <String>['call_b1', 'call_b2']);
        expect(calls.map((b) => b['name']), <String>['open_app', 'say']);
        expect(calls[1]['input'], <String, Object?>{'text': 'Opening YouTube.'});
        expect(done.content.where((b) => b['type'] == 'text').map((b) => b['text']).join(), 'Sure.');
        expect(done.stopReason, StopReason.toolUse);
        // Each call was handed over as soon as it was complete.
        expect(events.whereType<BlockDoneEvent>().where((e) => e.block['type'] == 'tool_use'), hasLength(2));
      });

      for (final (status, type) in <(int, String)>[
        (401, LlmError.authentication),
        (429, LlmError.rateLimit),
        (500, LlmError.server),
        (c.name == 'anthropic' ? 529 : 503, LlmError.overloaded),
      ]) {
        test('error $status reads as $type, with a plain line for the wearer', () async {
          mock.replies.add(c.fixture.error(status));
          final events = await c.client(mock).stream(request(c.model)).toList();
          final e = events.whereType<ApiErrorEvent>().single;
          expect(e.type, type);
          expect(LlmError.friendly(e.type), isNot(contains('test-key')));
          expect(events.whereType<MessageDoneEvent>(), isEmpty);
          expect(mock.requests, hasLength(1), reason: 'an error is not sent again');
        });
      }

      test('a stream that ends early is a cut reply, not a finished one', () async {
        mock.replies.add(Reply.sse(c.fixture.cut()));
        final events = await c.client(mock).stream(request(c.model)).toList();
        expect(events.whereType<MessageDoneEvent>(), isEmpty);
        expect(events.whereType<ApiErrorEvent>().single.type, LlmError.cut);
      });

      test('a dropped connection is a cut reply', () async {
        mock.replies.add(Reply.sse(c.fixture.cut(), hardCut: true));
        final events = await c.client(mock).stream(request(c.model)).toList();
        expect(events.whereType<MessageDoneEvent>(), isEmpty);
        expect(events.whereType<ApiErrorEvent>().single.type, LlmError.cut);
      });

      test('no key: no request goes out', () async {
        final events = await c.client(mock, key: '').stream(request(c.model)).toList();
        expect(events.whereType<ApiErrorEvent>().single.type, LlmError.noKey);
        expect(mock.requests, isEmpty);
      });

      test('the whole loop: a tool call, its result with a picture, the closing reply', () async {
        mock.replies
          ..add(Reply.sse(c.fixture.tools(const <Call>[
            Call('call_c1', 'open_app', <String, Object?>{'name': 'youtube', 'layout': 'wide_video', 'query': ''}),
            Call('call_c2', 'say', <String, Object?>{'text': 'Opening YouTube.'}),
          ])))
          ..add(Reply.sse(c.fixture.text(<String>['Done.'])));
        final wm = FakeWindowManager(shotProvider: (_) => tinyJpeg)..seed('notes', 'Notes');
        final tts = FakeTextToSpeech();
        final a = OrionAssistant(
          windows: wm,
          keyProvider: () async => 'test-key',
          tts: tts,
          client: c.client(mock),
          model: () => c.model,
        );
        final rec = await a.handleCommand('open youtube please');
        expect(rec.error, isNull);
        expect(wm.calls, contains('open youtube wide_video'));
        expect(tts.spoken.single, contains('Opening YouTube.'));
        expect(mock.requests, hasLength(2));
        final first = mock.requests[0].json;
        final second = mock.requests[1].json;
        checkFirstRequest(c, first);
        checkSecondRequest(c, second);
        a.dispose();
      });
    });
  }

  test('OpenRouter: the reasoning pieces are merged by index for the echo', () {
    final all = <Map<String, Object?>>[];
    OpenAiClient.mergeDetail(all, <String, Object?>{'type': 'reasoning.text', 'text': 'a', 'index': 0});
    OpenAiClient.mergeDetail(all, <String, Object?>{'type': 'reasoning.text', 'text': 'b', 'signature': 's', 'index': 0});
    OpenAiClient.mergeDetail(all, <String, Object?>{'type': 'reasoning.encrypted', 'data': 'x', 'index': 1});
    expect(all, <Map<String, Object?>>[
      <String, Object?>{'type': 'reasoning.text', 'text': 'ab', 'index': 0, 'signature': 's'},
      <String, Object?>{'type': 'reasoning.encrypted', 'data': 'x', 'index': 1},
    ]);
  });

  test('a custom address must be https', () {
    expect(LlmProvider.baseUrlProblem('https://example.com/v1'), isNull);
    expect(LlmProvider.baseUrlProblem('http://192.168.1.2:11434/v1'), isNotNull);
    expect(LlmProvider.baseUrlProblem(''), isNotNull);
    expect(LlmProvider.cleanBaseUrl(' https://example.com/v1/chat/completions/ '), 'https://example.com/v1');
  });

  test('the model list: each provider\'s own shape, the chat models only, the suggested ones first', () async {
    mock.replies.add(Reply.json(200, <String, Object?>{
      'data': <Object?>[
        <String, Object?>{'id': 'anthropic/claude-haiku-5.5', 'supported_parameters': <String>['tools']},
        <String, Object?>{'id': 'anthropic/claude-sonnet-5.5:batch', 'supported_parameters': <String>['tools']},
        <String, Object?>{'id': 'some/model-without-tools', 'supported_parameters': <String>['max_tokens']},
        <String, Object?>{'id': 'anthropic/claude-sonnet-5.5', 'supported_parameters': <String>['tools']},
      ],
    }));
    final c = cases.firstWhere((c) => c.name == 'openrouter');
    final models = await c.client(mock).listModels();
    expect(LlmProvider.openRouter.order(models).map((m) => m.id), <String>['anthropic/claude-sonnet-5.5', 'anthropic/claude-haiku-5.5']);
    expect(mock.requests.single.uri.path, '/api/v1/models');

    mock.replies.add(Reply.json(200, <String, Object?>{
      'models': <Object?>[
        <String, Object?>{'name': 'models/gemini-3.8-flash', 'displayName': 'Gemini 3.8 Flash', 'supportedGenerationMethods': <String>['generateContent']},
        <String, Object?>{'name': 'models/gemini-3.8-flash-tts', 'supportedGenerationMethods': <String>['generateContent']},
        <String, Object?>{'name': 'models/gemini-embedding-2', 'supportedGenerationMethods': <String>['embedContent']},
      ],
    }));
    final g = cases.firstWhere((c) => c.name == 'gemini');
    expect((await g.client(mock).listModels()).map((m) => m.id), <String>['gemini-3.8-flash']);
    expect(mock.requests.last.headers['x-goog-api-key'], 'test-key');

    mock.replies.add(Reply.json(200, <String, Object?>{
      'object': 'list',
      'data': <Object?>[
        <String, Object?>{'id': 'gpt-6.1-terra', 'object': 'model', 'owned_by': 'openai'},
        <String, Object?>{'id': 'gpt-realtime-2', 'object': 'model', 'owned_by': 'openai'},
        <String, Object?>{'id': 'text-embedding-4', 'object': 'model', 'owned_by': 'openai'},
      ],
    }));
    final o = cases.firstWhere((c) => c.name == 'openai');
    expect((await o.client(mock).listModels()).map((m) => m.id), <String>['gpt-6.1-terra']);
  });

  test('a wrong key on the model list is a wrong key', () async {
    mock.replies.add(AnthropicFixture().error(401));
    final c = cases.first;
    await expectLater(c.client(mock).listModels(), throwsA(isA<LlmException>().having((e) => e.type, 'type', LlmError.authentication)));
  });

  test('the key check: a tiny real request, ok or the reason in plain words', () async {
    final c = cases.firstWhere((c) => c.name == 'openai');
    mock.replies.add(Reply.sse(c.fixture.text(<String>['OK'])));
    expect((await checkLlmKey(c.client(mock), c.model)).state, KeyState.ok);
    mock.replies.add(c.fixture.error(401));
    expect((await checkLlmKey(c.client(mock), c.model)).state, KeyState.wrongKey);
    mock.replies.add(Reply.json(429, <String, Object?>{
      'error': <String, Object?>{'message': 'You exceeded your current quota, please check your plan and billing details.', 'type': 'insufficient_quota', 'code': 'insufficient_quota'},
    }));
    final noCredit = await checkLlmKey(c.client(mock), c.model);
    expect(noCredit.state, KeyState.noCredit);
    expect(noCredit.keyMayBeRight, isTrue);
    expect((await checkLlmKey(c.client(mock), '')).state, KeyState.noModel);
  });
}

/// The first request of the loop, in the provider's own format: the
/// system prompt, the tools, the command with the focused window's picture.
void checkFirstRequest(Case c, Map<String, Object?> j) {
  expect(j['model'] ?? c.model, c.model);
  final text = jsonEncode(j);
  expect(text, contains('open youtube please'));
  expect(text, contains('open_app'));
  final pictureSent = text.contains(base64Encode(tinyJpeg));
  expect(pictureSent, c.provider.id != 'groq', reason: 'pictures go to the providers that can see them');
  switch (c.provider.protocol) {
    case LlmProtocol.anthropic:
      expect((j['system'] as List).single['text'], contains('Orion'));
      expect(j['tools'], isNotEmpty);
    case LlmProtocol.openAiResponses:
      expect(j['instructions'], contains('Orion'));
      expect(j['store'], isFalse, reason: 'OpenAI keeps no copy of the conversation');
      expect((j['tools'] as List).first, containsPair('type', 'function'));
      expect((j['tools'] as List).first, contains('parameters'));
      expect(j['reasoning'], <String, Object?>{'effort': 'low'});
    case LlmProtocol.gemini:
      expect(((j['systemInstruction'] as Map)['parts'] as List).single['text'], contains('Orion'));
      final decl = (((j['tools'] as List).single as Map)['functionDeclarations'] as List).first as Map;
      expect((decl['parameters'] as Map)['type'], 'OBJECT');
      expect((decl['parameters'] as Map).containsKey('additionalProperties'), isFalse);
    case LlmProtocol.openAiChat:
      final messages = (j['messages'] as List).cast<Map>();
      expect(messages.first['role'], 'system');
      expect(((j['tools'] as List).first as Map)['type'], 'function');
      expect(j['stream'], isTrue);
  }
}

/// The second request: the model's own turn sent back as it came, then the
/// tool results (with the fresh picture) in the provider's own format.
void checkSecondRequest(Case c, Map<String, Object?> j) {
  final picture = base64Encode(tinyJpeg);
  switch (c.provider.protocol) {
    case LlmProtocol.anthropic:
      final messages = (j['messages'] as List).cast<Map>();
      final results = (messages.last['content'] as List).cast<Map>();
      expect(results.map((r) => r['type']).toSet(), <String>{'tool_result'});
      expect(results.map((r) => r['tool_use_id']), <String>['call_c1', 'call_c2']);
      expect(jsonEncode(results.last), contains(picture));
    case LlmProtocol.openAiResponses:
      final input = (j['input'] as List).cast<Map>();
      // The reasoning item and the calls go back exactly as they came.
      expect(input.where((i) => i['type'] == 'reasoning').single['encrypted_content'], 'gAAAA-encrypted');
      expect(input.where((i) => i['type'] == 'function_call').map((i) => i['call_id']), <String>['call_c1', 'call_c2']);
      final outputs = input.where((i) => i['type'] == 'function_call_output').toList();
      expect(outputs.map((o) => o['call_id']), <String>['call_c1', 'call_c2']);
      expect(jsonEncode(outputs.last['output']), contains('input_image'));
      expect(jsonEncode(outputs.last['output']), contains(picture));
    case LlmProtocol.gemini:
      final contents = (j['contents'] as List).cast<Map>();
      final model = contents[contents.length - 2];
      expect(model['role'], 'model');
      expect(((model['parts'] as List).first as Map)['thoughtSignature'], 'c2lnbmF0dXJl', reason: 'the signature goes back');
      final responses = ((contents.last['parts'] as List).cast<Map>()).where((p) => p['functionResponse'] != null).map((p) => p['functionResponse'] as Map).toList();
      expect(responses.map((r) => r['id']), <String>['call_c1', 'call_c2']);
      expect(responses.map((r) => r['name']), <String>['open_app', 'say']);
      final withPicture = responses.last;
      final part = ((withPicture['parts'] as List).single as Map)['inlineData'] as Map;
      expect(part['data'], picture);
      expect((withPicture['response'] as Map)['picture'], <String, Object?>{r'$ref': part['displayName']});
    case LlmProtocol.openAiChat:
      final messages = (j['messages'] as List).cast<Map>();
      final assistant = messages.lastWhere((m) => m['role'] == 'assistant');
      expect((assistant['tool_calls'] as List).map((t) => (t as Map)['id']), <String>['call_c1', 'call_c2']);
      final tools = messages.where((m) => m['role'] == 'tool').toList();
      expect(tools.map((t) => t['tool_call_id']), <String>['call_c1', 'call_c2']);
      switch (c.provider.id) {
        case 'deepseek':
          expect(assistant['reasoning_content'], 'He asked for YouTube; open it.', reason: 'DeepSeek needs its thinking back in a tool loop');
        case 'openrouter':
          expect(assistant['reasoning_details'], <Map<String, Object?>>[
            <String, Object?>{'type': 'reasoning.text', 'text': 'He wants YouTube.', 'index': 0, 'format': 'anthropic-claude-v1', 'signature': 'sig1'},
          ]);
        default:
          expect(assistant.containsKey('reasoning_content'), isFalse);
          expect(assistant.containsKey('reasoning_details'), isFalse);
      }
      if (c.provider.id == 'mistral') {
        // No user message right after a tool message: the picture rides in it.
        expect(messages.last['role'], 'tool');
        final parts = (messages.last['content'] as List).cast<Map>();
        expect(parts.map((p) => p['type']), contains('image_url'));
        expect(parts.firstWhere((p) => p['type'] == 'image_url')['image_url'], startsWith('data:image/jpeg;base64,'));
      } else if (c.provider.id == 'groq') {
        expect(jsonEncode(messages), isNot(contains(picture)));
        expect(messages.last['role'], anyOf('tool', 'user'));
      } else {
        expect(messages.last['role'], 'user');
        final parts = (messages.last['content'] as List).cast<Map>();
        final image = parts.firstWhere((p) => p['type'] == 'image_url');
        expect((image['image_url'] as Map)['url'], 'data:image/jpeg;base64,$picture');
      }
  }
}
