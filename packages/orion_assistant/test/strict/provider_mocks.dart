import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// Strict local stand-ins for the language model providers the app talks to
/// without a key here (OpenAI Responses, Gemini, and the Chat Completions
/// providers). Each one checks a request the way its provider documents it
/// (path, method, auth, headers, body fields, role order, the linking of tool
/// results to tool calls, the provider's own rules) and refuses a request
/// the provider would refuse, with the provider's error body. A request that
/// passes is answered by a scripted model ([steps]) in the provider's own
/// streaming format.
///
/// Sources, read 2026-11-24: OpenAI developers.openai.com (Responses create,
/// function calling, reasoning, conversation state, error codes, models);
/// Gemini aistudio.google.com/docs (generateContent, thought signatures,
/// thinking, api errors, models); openrouter.ai/docs (chat completion,
/// streaming, errors, reasoning tokens, models); console.groq.com/docs
/// (openai compatibility, api reference, reasoning, tool use, errors, rate
/// limits, models, deprecations); api-docs.deepseek.com (create chat
/// completion, thinking mode, models and pricing, error codes); docs.x.ai
/// (models, reasoning, debugging); docs.mistral.ai (chat endpoint, function
/// calling, vision, models). Error texts that those pages do not spell out
/// are the providers' observed replies and are marked "observed".

/// One turn of the scripted model: plain text, or tool calls (with a little
/// text before them when [text] is not empty).
class Step {
  const Step.say(this.text) : calls = const <(String, Map<String, Object?>)>[];
  const Step.call(this.calls, {this.text = ''});
  final String text;
  final List<(String, Map<String, Object?>)> calls;
}

/// A failure the next request meets, in the provider's own words.
/// [midStream] is a reply that starts and then fails: OpenAI's
/// `response.failed`, Gemini's MALFORMED_FUNCTION_CALL ending, OpenRouter's
/// error chunk, DeepSeek's insufficient_system_resource ending, and a
/// connection that ends early elsewhere.
enum Fault { invalid, rateLimit, server, overloaded, midStream }

class Out {
  Out.json(this.status, Object json, {this.headers = const <String, String>{}})
      : body = jsonEncode(json),
        chunks = null;
  Out.sse(this.chunks)
      : status = 200,
        body = null,
        headers = const <String, String>{};
  final int status;
  final String? body;
  final List<String>? chunks;
  final Map<String, String> headers;

  Future<void> send(HttpResponse res) async {
    res.statusCode = status;
    headers.forEach(res.headers.set);
    if (chunks != null) {
      res.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
      res.bufferOutput = false;
      for (final c in chunks!) {
        res.add(utf8.encode(c));
        await res.flush();
      }
    } else {
      res.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
      res.add(utf8.encode(body!));
    }
    await res.close();
  }
}

/// A refused request: what goes back, and the reason for the test's record.
class Refused implements Exception {
  Refused(this.out, this.reason);
  final Out out;
  final String reason;
}

Map<String, Object?>? decodeMap(String raw) {
  try {
    final j = jsonDecode(raw);
    return j is Map ? j.cast<String, Object?>() : null;
  } catch (_) {
    return null;
  }
}

List<Map<String, Object?>> mapsOf(Object? v) => v is List
    ? <Map<String, Object?>>[
        for (final e in v)
          if (e is Map) e.cast<String, Object?>(),
      ]
    : <Map<String, Object?>>[];

final Random _rnd = Random(7);
const String _alnum = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
String rid(int n) => List<String>.generate(n, (_) => _alnum[_rnd.nextInt(_alnum.length)]).join();
final RegExp toolName = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');

/// The text of [s] in three pieces, as a stream sends it.
List<String> pieces(String s) {
  if (s.length < 6) return <String>[s];
  final a = s.length ~/ 3, b = 2 * s.length ~/ 3;
  return <String>[s.substring(0, a), s.substring(a, b), s.substring(b)];
}

abstract class StrictMock {
  StrictMock(this.models);

  /// The one key the mock accepts.
  static const String goodKey = 'good-key-for-the-mock-1234567890';

  final Set<String> models;
  final List<Step> steps = <Step>[];
  final List<Fault> faults = <Fault>[];

  /// Every request that passed, as JSON.
  final List<Map<String, Object?>> accepted = <Map<String, Object?>>[];

  /// Why each refused request was refused.
  final List<String> refused = <String>[];

  /// `METHOD path?query` of every request.
  final List<String> seen = <String>[];

  /// The model of the last request that named one in its address.
  String lastModel = '';

  late HttpServer _server;
  String get origin => 'http://127.0.0.1:${_server.port}';

  /// The address the client is given.
  String get baseUrl;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((req) async {
      final raw = await utf8.decoder.bind(req).join();
      seen.add('${req.method} ${req.uri}');
      Out out;
      try {
        out = respond(req, raw);
      } on Refused catch (r) {
        refused.add(r.reason);
        out = r.out;
      }
      await out.send(req.response);
    });
  }

  Future<void> close() => _server.close(force: true);

  Step nextStep() => steps.isEmpty ? const Step.say('OK') : steps.removeAt(0);

  Out respond(HttpRequest req, String raw);
}

// OpenAI Responses -------------------------------------------------------------

class ResponsesMock extends StrictMock {
  ResponsesMock() : super(<String>{'gpt-6.2-astra', 'gpt-6.2-sol', 'gpt-6.1-terra', 'gpt-6-luna'});

  @override
  String get baseUrl => '$origin/v1';

  /// Encrypted reasoning the mock gave out, by item id.
  final Map<String, String> _reasoning = <String, String>{};

  /// The reasoning item each output item came with (store false: it must
  /// come back with it).
  final Map<String, String> _pairedWith = <String, String>{};

  Out _e(int status, String message, {String type = 'invalid_request_error', String? param, String? code, Map<String, String> headers = const <String, String>{}}) =>
      Out.json(status, <String, Object?>{
        'error': <String, Object?>{'message': message, 'type': type, 'param': param, 'code': code},
      }, headers: headers);

  Never _bad(String message, {String? param, String? code}) => throw Refused(_e(400, message, param: param, code: code), message);

  static const Set<String> _topLevel = <String>{
    'model', 'input', 'instructions', 'tools', 'tool_choice', 'max_output_tokens', 'reasoning', 'include', 'store', 'stream',
    'parallel_tool_calls', 'prompt_cache_key', 'prompt_cache_retention', 'temperature', 'top_p', 'text', 'truncation', 'metadata',
    'previous_response_id', 'user', 'safety_identifier', 'service_tier', 'background', 'conversation', 'max_tool_calls',
    'stream_options', 'prompt', 'top_logprobs', 'context_management',
  };
  static const Set<String> _includable = <String>{
    'file_search_call.results', 'web_search_call.results', 'web_search_call.action.sources', 'message.input_image.image_url',
    'computer_call_output.output.image_url', 'code_interpreter_call.outputs', 'reasoning.encrypted_content', 'message.output_text.logprobs',
  };
  static const Set<String> _efforts = <String>{'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'};

  bool _authOk(HttpRequest req) => req.headers.value('authorization') == 'Bearer ${StrictMock.goodKey}';

  Out _authError(HttpRequest req) {
    final h = req.headers.value('authorization');
    if (h == null || !h.startsWith('Bearer ') || h.length <= 7) {
      return _e(401,
          "You didn't provide an API key. You need to provide your API key in an Authorization header using Bearer auth (i.e. Authorization: Bearer YOUR_KEY).");
    }
    final k = h.substring(7);
    // As the real service answered a fake key on 2026-11-24.
    final shown = k.length > 12 ? '${k.substring(0, 8)}${'*' * (k.length - 12)}${k.substring(k.length - 4)}' : k;
    return _e(401, 'Incorrect API key provided: $shown. You can find your API key at https://platform.openai.com/account/api-keys.', code: 'invalid_api_key');
  }

  @override
  Out respond(HttpRequest req, String raw) {
    final path = req.uri.path;
    if (req.method == 'GET' && path == '/v1/models') {
      if (!_authOk(req)) return _authError(req);
      return Out.json(200, <String, Object?>{
        'object': 'list',
        'data': <Object?>[
          for (final m in <String>[...models, 'gpt-image-2', 'gpt-realtime-2', 'text-embedding-3-large', 'omni-moderation-latest'])
            <String, Object?>{'id': m, 'object': 'model', 'created': 1763856000, 'owned_by': 'openai', 'shutdown_date': null},
        ],
      });
    }
    if (req.method != 'POST' || path != '/v1/responses') return _e(404, 'Invalid URL (${req.method} $path)');
    if (!_authOk(req)) return _authError(req);
    final j = decodeMap(raw);
    if (j == null) {
      return _e(400, "We could not parse the JSON body of your request. (HINT: This likely means you aren't using your HTTP library correctly. The OpenAI API expects a JSON payload, but what was sent was not valid JSON.)");
    }
    for (final k in j.keys) {
      if (!_topLevel.contains(k)) _bad("Unknown parameter: '$k'.", param: k, code: 'unknown_parameter');
    }
    final model = j['model'];
    if (model is! String) _bad("Missing required parameter: 'model'.", param: 'model', code: 'missing_required_parameter');
    if (!models.contains(model)) {
      throw Refused(_e(400, "The requested model '$model' does not exist.", param: 'model', code: 'model_not_found'), 'model');
    }
    if (faults.isNotEmpty) return _fault(faults.removeAt(0), j, model);
    _validate(j, model);
    accepted.add(j);
    return Out.sse(_stream(nextStep(), j, model));
  }

  Out _failed(Map<String, Object?> req, String model) {
    final full = _stream(const Step.say('Opening the browser.'), req, model);
    final failed = <String, Object?>{
      'type': 'response.failed',
      'response': <String, Object?>{
        'id': 'resp_${rid(40)}',
        'object': 'response',
        'status': 'failed',
        'error': <String, Object?>{'code': 'server_error', 'message': 'The model failed to generate a response.'},
        'incomplete_details': null,
        'model': model,
        'output': const <Object?>[],
        'usage': null,
      },
      'sequence_number': 5,
    };
    return Out.sse(<String>[...full.take(5), 'event: response.failed\ndata: ${jsonEncode(failed)}\n\n']);
  }

  Out _fault(Fault f, Map<String, Object?> req, String model) => switch (f) {
        Fault.midStream => _failed(req, model),
        // (A refusal that names the pictures is answered by the client with
        // a second try without them; this one names nothing it can drop.)
        Fault.invalid => _e(400,
            "Invalid 'input[0].content[0].text': string too long. Expected a string with maximum length 10485760, but got a string with length 10485761 instead.",
            param: 'input[0].content[0].text', code: 'string_above_max_length'),
        Fault.rateLimit => _e(429, 'Rate limit reached for requests', type: 'requests', code: 'rate_limit_exceeded', headers: const <String, String>{'retry-after': '2'}),
        Fault.server => _e(500, 'The server had an error while processing your request. Sorry about that!', type: 'server_error'),
        Fault.overloaded => _e(503, 'Model temporarily overloaded', type: 'service_unavailable_error', code: 'server_is_overloaded'),
      };

  void _validate(Map<String, Object?> j, String model) {
    final max = j['max_output_tokens'];
    if (max != null && (max is! int || max < 16)) {
      _bad("Invalid 'max_output_tokens': integer below minimum value. Expected a value >= 16, but got $max instead.",
          param: 'max_output_tokens', code: 'integer_below_min_value');
    }
    final reasoning = j['reasoning'];
    if (reasoning != null) {
      if (reasoning is! Map) _bad("Invalid type for 'reasoning': expected an object, but got ${reasoning.runtimeType} instead.", param: 'reasoning');
      final effort = reasoning['effort'];
      if (effort != null && !_efforts.contains(effort)) {
        _bad("Invalid value: '$effort'. Supported values are: 'none', 'minimal', 'low', 'medium', 'high', 'xhigh', and 'max'.",
            param: 'reasoning.effort', code: 'invalid_value');
      }
      if (effort == 'none' && model == 'gpt-6.2-astra') {
        _bad("Unsupported value: 'reasoning.effort' does not support 'none' with this model.", param: 'reasoning.effort', code: 'unsupported_value');
      }
    }
    final include = j['include'];
    if (include != null) {
      if (include is! List) _bad("Invalid type for 'include': expected an array of strings.", param: 'include');
      for (var i = 0; i < include.length; i++) {
        if (!_includable.contains(include[i])) _bad("Invalid value: '${include[i]}'.", param: 'include[$i]', code: 'invalid_value');
      }
    }
    if (j['stream'] != null && j['stream'] is! bool) _bad("Invalid type for 'stream': expected a boolean.", param: 'stream');
    final choice = j['tool_choice'];
    if (choice is String && !const <String>{'auto', 'none', 'required'}.contains(choice)) {
      _bad("Invalid value: '$choice'. Supported values are: 'none', 'auto', and 'required'.", param: 'tool_choice', code: 'invalid_value');
    }
    final tools = j['tools'];
    if (tools != null) {
      if (tools is! List) _bad("Invalid type for 'tools': expected an array.", param: 'tools');
      for (var i = 0; i < tools.length; i++) {
        final t = tools[i];
        if (t is! Map) _bad("Invalid type for 'tools[$i]': expected an object.", param: 'tools[$i]');
        if (t['type'] != 'function') continue;
        for (final k in t.keys) {
          if (!const <String>{'type', 'name', 'description', 'parameters', 'strict'}.contains(k)) {
            _bad("Unknown parameter: 'tools[$i].$k'.", param: 'tools[$i].$k', code: 'unknown_parameter');
          }
        }
        final name = t['name'];
        if (name is! String) _bad("Missing required parameter: 'tools[$i].name'.", param: 'tools[$i].name', code: 'missing_required_parameter');
        if (!toolName.hasMatch(name)) {
          _bad("Invalid 'tools[$i].name': string does not match pattern. Expected a string that matches the pattern '^[a-zA-Z0-9_-]+\$'.",
              param: 'tools[$i].name', code: 'invalid_value');
        }
        if (t['strict'] == true) {
          final problem = _strictProblem(t['parameters'], '()');
          if (problem != null) _bad("Invalid schema for function '$name': $problem", param: 'tools[$i].parameters', code: 'invalid_function_parameters');
        }
      }
    }
    final input = j['input'];
    if (input is String) return;
    if (input is! List) _bad("Missing required parameter: 'input'.", param: 'input', code: 'missing_required_parameter');
    final store = j['store'] != false ? true : false;
    final seenIds = <String>{};
    final calls = <String>{};
    final answered = <String>{};
    for (var i = 0; i < input.length; i++) {
      final item = input[i];
      if (item is! Map) _bad("Invalid type for 'input[$i]': expected an object.", param: 'input[$i]');
      final type = item['type'] ?? (item.containsKey('role') ? 'message' : null);
      final id = item['id'];
      if (id is String && _pairedWith.containsKey(id) && !seenIds.contains(_pairedWith[id])) {
        _bad("Item '$id' of type '$type' was provided without its required 'reasoning' item: '${_pairedWith[id]}'.", param: 'input');
      }
      switch (type) {
        case 'message':
          _message(item.cast<String, Object?>(), i);
        case 'reasoning':
          if (id is! String) _bad("Missing required parameter: 'input[$i].id'.", param: 'input[$i].id', code: 'missing_required_parameter');
          if (item['summary'] is! List) _bad("Missing required parameter: 'input[$i].summary'.", param: 'input[$i].summary', code: 'missing_required_parameter');
          final enc = item['encrypted_content'];
          if (!store && enc == null) {
            _bad("Item with id '$id' not found. Items are not persisted when `store` is set to false. Try again with `store` set to true, or remove this item from your input.",
                param: 'input');
          }
          if (enc != null && _reasoning[id] != enc) _bad('The encrypted content for item $id could not be verified.', param: 'input');
        case 'function_call':
          for (final f in const <String>['call_id', 'name', 'arguments']) {
            if (item[f] is! String) _bad("Missing required parameter: 'input[$i].$f'.", param: 'input[$i].$f', code: 'missing_required_parameter');
          }
          calls.add(item['call_id'] as String);
        case 'function_call_output':
          final cid = item['call_id'];
          if (cid is! String) _bad("Missing required parameter: 'input[$i].call_id'.", param: 'input[$i].call_id', code: 'missing_required_parameter');
          if (!calls.contains(cid)) _bad('No tool call found for function call output with call_id $cid.', param: 'input');
          answered.add(cid);
          final output = item['output'];
          if (output is List) {
            for (var k = 0; k < output.length; k++) {
              _part(output[k], 'user', 'input[$i].output[$k]');
            }
          } else if (output is! String) {
            _bad("Invalid type for 'input[$i].output': expected one of a string or array of objects.", param: 'input[$i].output');
          }
        case 'item_reference':
          if (!store) {
            _bad("Item with id '$id' not found. Items are not persisted when `store` is set to false. Try again with `store` set to true, or remove this item from your input.",
                param: 'input');
          }
        default:
          _bad("Invalid value: '$type'.", param: 'input[$i].type', code: 'invalid_value');
      }
      if (id is String) seenIds.add(id);
    }
    for (final c in calls) {
      if (!answered.contains(c)) _bad('No tool output found for function call $c.', param: 'input');
    }
  }

  void _message(Map<String, Object?> m, int i) {
    final role = m['role'];
    if (!const <String>{'user', 'assistant', 'system', 'developer'}.contains(role)) {
      _bad("Invalid value: '$role'. Supported values are: 'assistant', 'system', 'developer', and 'user'.", param: 'input[$i].role', code: 'invalid_value');
    }
    final content = m['content'];
    if (content is String) return;
    if (content is! List) _bad("Missing required parameter: 'input[$i].content'.", param: 'input[$i].content', code: 'missing_required_parameter');
    for (var k = 0; k < content.length; k++) {
      _part(content[k], role as String, 'input[$i].content[$k]');
    }
  }

  void _part(Object? p, String role, String at) {
    if (p is! Map) _bad("Invalid type for '$at': expected an object.", param: at);
    final type = p['type'];
    final allowed = role == 'assistant' ? const <String>{'output_text', 'refusal'} : const <String>{'input_text', 'input_image', 'input_file'};
    if (!allowed.contains(type)) {
      _bad("Invalid value: '$type'. Supported values are: ${allowed.map((a) => "'$a'").join(', ')}.", param: '$at.type', code: 'invalid_value');
    }
    if ((type == 'input_text' || type == 'output_text') && p['text'] is! String) {
      _bad("Missing required parameter: '$at.text'.", param: '$at.text', code: 'missing_required_parameter');
    }
    if (type == 'input_image') {
      final url = p['image_url'];
      if (url == null && p['file_id'] == null) _bad("Missing required parameter: '$at.image_url'.", param: '$at.image_url', code: 'missing_required_parameter');
      if (url is String && !url.startsWith('https://') && !RegExp(r'^data:image/(png|jpeg|webp|gif);base64,').hasMatch(url)) {
        _bad("Invalid '$at.image_url'. Expected a base64-encoded data URL with an image MIME type (e.g. 'data:image/png;base64,aW1nIGJ5dGVzIGhlcmU=').",
            param: '$at.image_url', code: 'invalid_value');
      }
      final detail = p['detail'];
      if (detail != null && !const <String>{'low', 'high', 'auto', 'original'}.contains(detail)) {
        _bad("Invalid value: '$detail'.", param: '$at.detail', code: 'invalid_value');
      }
    }
  }

  /// Strict mode's schema rules, or null when [s] meets them.
  static String? _strictProblem(Object? s, String ctx) {
    if (s is! Map) return null;
    if (s['type'] == 'object') {
      if (s['additionalProperties'] != false) return "In context=$ctx, 'additionalProperties' is required to be supplied and to be false.";
      final props = s['properties'];
      final req = s['required'];
      if (props is Map) {
        for (final k in props.keys) {
          if (req is! List || !req.contains(k)) {
            return "In context=$ctx, 'required' is required to be supplied and to be an array including every key in properties. Missing '$k'.";
          }
          final inner = _strictProblem(props[k], "('properties', '$k')");
          if (inner != null) return inner;
        }
      }
    }
    if (s['items'] != null) return _strictProblem(s['items'], "('items')");
    return null;
  }

  List<String> _stream(Step step, Map<String, Object?> req, String model) {
    var seq = 0;
    final respId = 'resp_${rid(40)}';
    String ev(String type, Map<String, Object?> data) =>
        'event: $type\ndata: ${jsonEncode(<String, Object?>{'type': type, ...data, 'sequence_number': seq++})}\n\n';
    Map<String, Object?> resp(String status, List<Object?> output, {Map<String, Object?>? usage}) => <String, Object?>{
          'id': respId,
          'object': 'response',
          'created_at': 1763942400,
          'status': status,
          'background': false,
          'error': null,
          'incomplete_details': null,
          'instructions': req['instructions'],
          'max_output_tokens': req['max_output_tokens'],
          'model': model,
          'output': output,
          'parallel_tool_calls': true,
          'previous_response_id': null,
          'reasoning': <String, Object?>{'effort': (req['reasoning'] as Map?)?['effort'], 'summary': null},
          'store': req['store'] ?? true,
          'tool_choice': req['tool_choice'] ?? 'auto',
          'tools': req['tools'] ?? const <Object?>[],
          'truncation': 'disabled',
          'usage': usage,
          'metadata': const <String, Object?>{},
        };
    final out = <String>[
      ev('response.created', <String, Object?>{'response': resp('in_progress', const <Object?>[])}),
      ev('response.in_progress', <String, Object?>{'response': resp('in_progress', const <Object?>[])}),
    ];
    final rsId = 'rs_${rid(40)}';
    final reasoning = <String, Object?>{'id': rsId, 'type': 'reasoning', 'summary': const <Object?>[], 'encrypted_content': 'gAAAAAB${rid(120)}'};
    _reasoning[rsId] = reasoning['encrypted_content'] as String;
    out
      ..add(ev('response.output_item.added', <String, Object?>{
        'output_index': 0,
        'item': <String, Object?>{'id': rsId, 'type': 'reasoning', 'summary': const <Object?>[]},
      }))
      ..add(ev('response.output_item.done', <String, Object?>{'output_index': 0, 'item': reasoning}));
    final output = <Map<String, Object?>>[reasoning];
    if (step.text.isNotEmpty) {
      final msgId = 'msg_${rid(40)}';
      _pairedWith[msgId] = rsId;
      final i = output.length;
      final part = <String, Object?>{'type': 'output_text', 'annotations': const <Object?>[], 'logprobs': const <Object?>[], 'text': ''};
      out
        ..add(ev('response.output_item.added', <String, Object?>{
          'output_index': i,
          'item': <String, Object?>{'id': msgId, 'type': 'message', 'status': 'in_progress', 'content': const <Object?>[], 'role': 'assistant'},
        }))
        ..add(ev('response.content_part.added', <String, Object?>{'item_id': msgId, 'output_index': i, 'content_index': 0, 'part': part}));
      for (final p in pieces(step.text)) {
        out.add(ev('response.output_text.delta', <String, Object?>{
          'item_id': msgId,
          'output_index': i,
          'content_index': 0,
          'delta': p,
          'logprobs': const <Object?>[],
        }));
      }
      final done = <String, Object?>{...part, 'text': step.text};
      final msg = <String, Object?>{
        'id': msgId,
        'type': 'message',
        'status': 'completed',
        'content': <Object?>[done],
        'role': 'assistant',
      };
      out
        ..add(ev('response.output_text.done', <String, Object?>{
          'item_id': msgId,
          'output_index': i,
          'content_index': 0,
          'text': step.text,
          'logprobs': const <Object?>[],
        }))
        ..add(ev('response.content_part.done', <String, Object?>{'item_id': msgId, 'output_index': i, 'content_index': 0, 'part': done}))
        ..add(ev('response.output_item.done', <String, Object?>{'output_index': i, 'item': msg}));
      output.add(msg);
    }
    for (final (name, args) in step.calls) {
      final fcId = 'fc_${rid(40)}';
      final callId = 'call_${rid(24)}';
      _pairedWith[fcId] = rsId;
      final i = output.length;
      final a = jsonEncode(args);
      final item = <String, Object?>{'id': fcId, 'type': 'function_call', 'status': 'completed', 'arguments': a, 'call_id': callId, 'name': name};
      out.add(ev('response.output_item.added', <String, Object?>{
        'output_index': i,
        'item': <String, Object?>{...item, 'status': 'in_progress', 'arguments': ''},
      }));
      for (final p in pieces(a)) {
        out.add(ev('response.function_call_arguments.delta', <String, Object?>{'item_id': fcId, 'output_index': i, 'delta': p}));
      }
      out
        ..add(ev('response.function_call_arguments.done', <String, Object?>{'item_id': fcId, 'output_index': i, 'arguments': a}))
        ..add(ev('response.output_item.done', <String, Object?>{'output_index': i, 'item': item}));
      output.add(item);
    }
    out.add(ev('response.completed', <String, Object?>{
      'response': resp('completed', output, usage: <String, Object?>{
        'input_tokens': 2310,
        'input_tokens_details': <String, Object?>{'cached_tokens': 2048},
        'output_tokens': 74,
        'output_tokens_details': <String, Object?>{'reasoning_tokens': 30},
        'total_tokens': 2384,
      }),
    }));
    return out;
  }
}

// Gemini -------------------------------------------------------------------------

class GeminiMock extends StrictMock {
  GeminiMock() : super(_levels.keys.toSet());

  @override
  String get baseUrl => origin;

  /// Thinking levels each model takes (the thinking guide's table).
  static const Map<String, Set<String>> _levels = <String, Set<String>>{
    'gemini-3.8-flash': <String>{'low', 'medium', 'high'},
    'gemini-4-hydrogen': <String>{'low', 'medium', 'high', 'xhigh'},
    'gemini-4-carbon': <String>{'low', 'medium', 'high'},
    'gemini-3.5-flash-lite': <String>{'minimal', 'low', 'medium', 'high'},
  };

  /// The signature the mock put on each function call, by call id.
  final Map<String, String> _signatures = <String, String>{};

  Out _e(int status, String gstatus, String message, {List<Object?>? details, Map<String, String> headers = const <String, String>{}}) =>
      Out.json(status, <String, Object?>{
        'error': <String, Object?>{'code': status, 'message': message, 'status': gstatus, 'details': ?details},
      }, headers: headers);

  Never _bad(String message) => throw Refused(
        _e(400, 'INVALID_ARGUMENT', message, details: <Object?>[
          <String, Object?>{
            '@type': 'type.googleapis.com/google.rpc.BadRequest',
            'fieldViolations': <Object?>[
              <String, Object?>{'description': message},
            ],
          },
        ]),
        message,
      );

  Out? _authError(HttpRequest req) {
    final key = req.headers.value('x-goog-api-key') ?? req.uri.queryParameters['key'];
    if (key == null || key.isEmpty) {
      return _e(403, 'PERMISSION_DENIED',
          "Method doesn't allow unregistered callers (callers without established identity). Please use API Key or other form of API consumer identity to call this API.");
    }
    if (key == StrictMock.goodKey) return null;
    const message = 'API key not valid. Please pass a valid API key.';
    return _e(400, 'INVALID_ARGUMENT', message, details: <Object?>[
      <String, Object?>{
        '@type': 'type.googleapis.com/google.rpc.ErrorInfo',
        'reason': 'API_KEY_INVALID',
        'domain': 'googleapis.com',
        'metadata': <String, Object?>{'service': 'generativelanguage.googleapis.com'},
      },
      <String, Object?>{'@type': 'type.googleapis.com/google.rpc.LocalizedMessage', 'locale': 'en-US', 'message': message},
    ]);
  }

  static final RegExp _route = RegExp(r'^/v1beta/models/([^/:]+):(streamGenerateContent|generateContent)$');

  @override
  Out respond(HttpRequest req, String raw) {
    final path = req.uri.path;
    if (req.method == 'GET' && path == '/v1beta/models') {
      final a = _authError(req);
      if (a != null) return a;
      return Out.json(200, <String, Object?>{
        'models': <Object?>[
          for (final m in <String>[...models, 'gemini-3.8-flash-tts', 'gemini-embedding-2'])
            <String, Object?>{
              'name': 'models/$m',
              'version': '001',
              'displayName': m,
              'inputTokenLimit': 1048576,
              'outputTokenLimit': 65536,
              'supportedGenerationMethods': m.contains('embedding') ? <String>['embedContent'] : <String>['generateContent', 'countTokens'],
              'thinking': !m.contains('embedding'),
            },
        ],
      });
    }
    final route = _route.firstMatch(path);
    if (req.method != 'POST' || route == null) return _e(404, 'NOT_FOUND', 'Requested entity was not found.');
    final a = _authError(req);
    if (a != null) return a;
    final model = lastModel = route.group(1)!;
    if (!models.contains(model)) {
      throw Refused(
        _e(404, 'NOT_FOUND',
            'models/$model is not found for API version v1beta, or is not supported for generateContent. Call ListModels to see the list of available models and their supported methods.'),
        'model',
      );
    }
    final streaming = route.group(2) == 'streamGenerateContent';
    if (streaming && req.uri.queryParameters['alt'] != 'sse') {
      throw Refused(_e(400, 'INVALID_ARGUMENT', 'The mock answers the stream as server-sent events only (alt=sse).'), 'alt');
    }
    final j = decodeMap(raw);
    if (j == null) _bad('Invalid JSON payload received. Unexpected token.');
    if (faults.isNotEmpty) return _fault(faults.removeAt(0), model);
    _validate(j, model);
    accepted.add(j);
    return Out.sse(_stream(nextStep(), model));
  }

  Out _fault(Fault f, String model) => switch (f) {
        // A documented ending that leaves nothing to use.
        Fault.midStream => Out.sse(<String>[
            _stream(const Step.say('Opening the browser.'), model).first,
            'data: ${jsonEncode(<String, Object?>{
              'candidates': <Object?>[
                <String, Object?>{
                  'content': <String, Object?>{'parts': <Object?>[], 'role': 'model'},
                  'finishReason': 'MALFORMED_FUNCTION_CALL',
                  'index': 0,
                },
              ],
              'usageMetadata': <String, Object?>{'promptTokenCount': 2210, 'totalTokenCount': 2210},
              'modelVersion': model,
              'responseId': rid(22),
            })}\r\n\r\n',
          ]),
        Fault.invalid => _e(400, 'INVALID_ARGUMENT', '* GenerateContentRequest.contents[0].parts[1].inline_data.mime_type: Unsupported MIME type: image/heic\n'),
        Fault.rateLimit => _e(429, 'RESOURCE_EXHAUSTED', "You've exceeded the rate limit. Please retry in 7s.", details: <Object?>[
            <String, Object?>{'@type': 'type.googleapis.com/google.rpc.RetryInfo', 'retryDelay': '7s'},
          ]),
        Fault.server => _e(500, 'INTERNAL', 'An internal error has occurred. Please retry or report in https://developers.generativeai.google/guide/troubleshooting'),
        Fault.overloaded => _e(503, 'UNAVAILABLE', 'The model is overloaded. Please try again later.'),
      };

  static const Set<String> _top = <String>{'contents', 'systemInstruction', 'tools', 'toolConfig', 'generationConfig', 'safetySettings', 'cachedContent'};
  static const Set<String> _gen = <String>{
    'maxOutputTokens', 'temperature', 'topP', 'topK', 'candidateCount', 'stopSequences', 'thinkingConfig', 'responseMimeType', 'responseSchema',
    'responseJsonSchema', 'seed', 'presencePenalty', 'frequencyPenalty', 'responseLogprobs', 'logprobs', 'mediaResolution', 'responseModalities',
  };
  static const Set<String> _partKeys = <String>{
    'text', 'inlineData', 'fileData', 'functionCall', 'functionResponse', 'executableCode', 'codeExecutionResult', 'thought', 'thoughtSignature',
    'videoMetadata', 'partMetadata',
  };
  static const Set<String> _schemaKeys = <String>{
    'type', 'format', 'title', 'description', 'nullable', 'enum', 'maxItems', 'minItems', 'properties', 'required', 'minProperties',
    'maxProperties', 'minLength', 'maxLength', 'pattern', 'example', 'anyOf', 'propertyOrdering', 'default', 'items', 'minimum', 'maximum',
  };
  static const Set<String> _types = <String>{'STRING', 'NUMBER', 'INTEGER', 'BOOLEAN', 'ARRAY', 'OBJECT', 'NULL'};

  void _unknown(Map<Object?, Object?> m, Set<String> allowed, String at) {
    for (final k in m.keys) {
      if (!allowed.contains(k)) _bad('Invalid JSON payload received. Unknown name "$k"${at.isEmpty ? '' : " at '$at'"}: Cannot find field.');
    }
  }

  void _schema(Object? s, String at) {
    if (s is! Map) return;
    _unknown(s, _schemaKeys, at);
    final t = s['type'];
    if (t is String && !_types.contains(t.toUpperCase())) _bad('Invalid value at \'$at.type\' (type.googleapis.com/google.ai.generativelanguage.v1beta.Type), "$t"');
    final props = s['properties'];
    if (props is Map) {
      for (final e in props.entries) {
        _schema(e.value, '$at.properties[${e.key}].value');
      }
    }
    _schema(s['items'], '$at.items');
  }

  void _validate(Map<String, Object?> j, String model) {
    _unknown(j, _top, '');
    final gen = j['generationConfig'];
    if (gen is Map) {
      _unknown(gen, _gen, 'generation_config');
      final tc = gen['thinkingConfig'];
      if (tc is Map) {
        _unknown(tc, const <String>{'thinkingBudget', 'thinkingLevel', 'includeThoughts'}, 'generation_config.thinking_config');
        // The guide: both together is a 400 (its wording is not given).
        if (tc['thinkingBudget'] != null && tc['thinkingLevel'] != null) _bad('Only one of thinking_budget and thinking_level can be set.');
        final level = tc['thinkingLevel'];
        if (level is String && !_levels[model]!.contains(level.toLowerCase())) _bad('Thinking level $level is not supported for this model.');
      }
      final max = gen['maxOutputTokens'];
      if (max != null && (max is! int || max < 1)) _bad('* GenerateContentRequest.generation_config.max_output_tokens: must be positive\n');
    }
    final sys = j['systemInstruction'];
    if (sys != null) {
      if (sys is! Map) _bad('Invalid JSON payload received. Expected an object for system_instruction.');
      _unknown(sys, const <String>{'parts', 'role'}, 'system_instruction');
      for (final p in mapsOf(sys['parts'])) {
        if (p['text'] is! String) _bad('* GenerateContentRequest.system_instruction: Currently, text only.\n');
      }
    }
    final tools = mapsOf(j['tools']);
    for (var t = 0; t < tools.length; t++) {
      final decls = mapsOf(tools[t]['functionDeclarations']);
      for (var d = 0; d < decls.length; d++) {
        final at = 'tools[$t].function_declarations[$d]';
        _unknown(decls[d], const <String>{'name', 'description', 'parameters', 'parametersJsonSchema', 'response', 'responseJsonSchema', 'behavior'}, at);
        final name = decls[d]['name'];
        if (name is! String || !RegExp(r'^[a-zA-Z_][a-zA-Z0-9_.:-]{0,127}$').hasMatch(name)) {
          _bad('* GenerateContentRequest.$at.name: Invalid function name. Must start with a letter or an underscore. Must be alphameric (a-z, A-Z, 0-9), underscores (_), dots (.), colons (:), or dashes (-), with a maximum length of 128.\n');
        }
        _schema(decls[d]['parameters'], '$at.parameters');
      }
    }
    final contents = j['contents'];
    if (contents is! List || contents.isEmpty) _bad('* GenerateContentRequest.contents: contents is not specified\n');
    // The current turn starts after the last user content that is not only
    // function responses: its function calls must keep their signatures.
    var turnStart = 0;
    for (var i = 0; i < contents.length; i++) {
      final c = contents[i];
      if (c is! Map) _bad('Invalid JSON payload received. Expected an object for contents[$i].');
      _unknown(c, const <String>{'role', 'parts'}, 'contents[$i]');
      final role = c['role'] ?? 'user';
      if (role != 'user' && role != 'model') _bad('Please use a valid role: user, model.');
      final parts = c['parts'];
      if (parts is! List || parts.isEmpty) _bad('* GenerateContentRequest.contents[$i].parts: contents.parts must not be empty.\n');
      for (var k = 0; k < parts.length; k++) {
        final p = parts[k];
        if (p is! Map) _bad('Invalid JSON payload received. Expected an object for contents[$i].parts[$k].');
        _unknown(p, _partKeys, 'contents[$i].parts[$k]');
        final data = p.keys.where((key) => const <String>{'text', 'inlineData', 'fileData', 'functionCall', 'functionResponse'}.contains(key)).length;
        if (data != 1) _bad('* GenerateContentRequest.contents[$i].parts[$k].data: required oneof field \'data\' must have one initialized field\n');
        final inline = p['inlineData'];
        if (inline is Map) {
          _unknown(inline, const <String>{'mimeType', 'data', 'displayName'}, 'contents[$i].parts[$k].inline_data');
          if (!RegExp(r'^image/(png|jpeg|webp|heic|heif)$').hasMatch('${inline['mimeType']}')) {
            _bad('* GenerateContentRequest.contents[$i].parts[$k].inline_data.mime_type: Unsupported MIME type: ${inline['mimeType']}\n');
          }
        }
        final fr = p['functionResponse'];
        if (fr is Map) {
          _unknown(fr, const <String>{'id', 'name', 'response', 'parts', 'willContinue', 'scheduling'}, 'contents[$i].parts[$k].function_response');
          if (fr['response'] is! Map) _bad('* GenerateContentRequest.contents[$i].parts[$k].function_response.response: required field is not set\n');
          for (final m in mapsOf(fr['parts'])) {
            _unknown(m, const <String>{'inlineData', 'fileData'}, 'contents[$i].parts[$k].function_response.parts');
            final d = m['inlineData'];
            if (d is Map) _unknown(d, const <String>{'mimeType', 'data', 'displayName'}, 'contents[$i].parts[$k].function_response.parts.inline_data');
          }
        }
        final fc = p['functionCall'];
        if (fc is Map) _unknown(fc, const <String>{'id', 'name', 'args'}, 'contents[$i].parts[$k].function_call');
      }
      final list = mapsOf(parts);
      if (role == 'user' && list.any((p) => p['functionResponse'] == null)) turnStart = i + 1;
    }
    for (var i = 0; i < contents.length; i++) {
      final c = (contents[i] as Map).cast<String, Object?>();
      final parts = mapsOf(c['parts']);
      final calls = parts.where((p) => p['functionCall'] != null).toList();
      final responses = parts.where((p) => p['functionResponse'] != null).toList();
      if (responses.isNotEmpty) {
        final prev = i == 0 ? null : (contents[i - 1] as Map).cast<String, Object?>();
        final prevCalls = prev == null ? const <Map<String, Object?>>[] : mapsOf(prev['parts']).where((p) => p['functionCall'] != null).toList();
        if (prev == null || prev['role'] != 'model' || prevCalls.isEmpty) {
          _bad('Please ensure that function response turn comes immediately after a function call turn.');
        }
        if (responses.length != prevCalls.length) {
          _bad('Please ensure that the number of function response parts is equal to the number of function call parts of the function call turn.');
        }
        final ids = prevCalls.map((p) => (p['functionCall'] as Map)['id']).toSet();
        for (final r in responses) {
          final fr = r['functionResponse'] as Map;
          if (fr['id'] != null && !ids.contains(fr['id'])) _bad('Function response id ${fr['id']} does not match any function call of the function call turn.');
          final call = prevCalls.where((p) => (p['functionCall'] as Map)['id'] == fr['id']).firstOrNull;
          if (call != null && (call['functionCall'] as Map)['name'] != fr['name']) {
            _bad('Function response name ${fr['name']} does not match the function call name ${(call['functionCall'] as Map)['name']}.');
          }
        }
      }
      if (calls.isEmpty) continue;
      if (c['role'] != 'model') _bad('Please use a valid role: user, model.');
      final prev = i == 0 ? null : (contents[i - 1] as Map).cast<String, Object?>();
      if (prev == null || prev['role'] != 'user') {
        _bad('Please ensure that function call turn comes immediately after a user turn or after a function response turn.');
      }
      if (i >= turnStart) {
        final first = calls.first;
        final fc = first['functionCall'] as Map;
        final expected = _signatures[fc['id']];
        if (first['thoughtSignature'] == null || (expected != null && first['thoughtSignature'] != expected)) {
          _bad('Function call `${fc['name']}` in the `$i.` content block is missing a `thought_signature`.');
        }
      }
    }
  }

  List<String> _stream(Step step, String model) {
    final id = rid(22);
    String chunk(List<Map<String, Object?>> parts, {String? finish, bool last = false}) {
      final data = <String, Object?>{
        'candidates': <Object?>[
          <String, Object?>{
            'content': <String, Object?>{'parts': parts, 'role': 'model'},
            'finishReason': ?finish,
            'index': 0,
          },
        ],
        'usageMetadata': last
            ? <String, Object?>{
                'promptTokenCount': 2210,
                'candidatesTokenCount': 41,
                'totalTokenCount': 2301,
                'cachedContentTokenCount': 1900,
                'promptTokensDetails': <Object?>[
                  <String, Object?>{'modality': 'TEXT', 'tokenCount': 1952},
                  <String, Object?>{'modality': 'IMAGE', 'tokenCount': 258},
                ],
                'thoughtsTokenCount': 50,
              }
            : <String, Object?>{'promptTokenCount': 2210, 'totalTokenCount': 2210},
        'modelVersion': model,
        'responseId': id,
      };
      return 'data: ${jsonEncode(data)}\r\n\r\n';
    }

    final out = <String>[];
    if (step.calls.isEmpty) {
      final ps = pieces(step.text);
      for (var i = 0; i < ps.length; i++) {
        final isLast = i == ps.length - 1;
        out.add(chunk(<Map<String, Object?>>[
          <String, Object?>{'text': ps[i]},
          // The signature of a reply without calls: on its last part, in a
          // part of its own with empty text when streamed.
          if (isLast) <String, Object?>{'text': '', 'thoughtSignature': base64Encode(utf8.encode('sig-${rid(16)}'))},
        ], finish: isLast ? 'STOP' : null, last: isLast));
      }
      return out;
    }
    if (step.text.isNotEmpty) {
      out.add(chunk(<Map<String, Object?>>[
        <String, Object?>{'text': step.text},
      ]));
    }
    final parts = <Map<String, Object?>>[];
    for (var i = 0; i < step.calls.length; i++) {
      final (name, args) = step.calls[i];
      final callId = rid(8).toLowerCase();
      final part = <String, Object?>{
        'functionCall': <String, Object?>{'name': name, 'args': args, 'id': callId},
      };
      if (i == 0) {
        final sig = base64Encode(utf8.encode('sig-${rid(24)}'));
        _signatures[callId] = sig;
        part['thoughtSignature'] = sig;
      }
      parts.add(part);
    }
    out.add(chunk(parts, finish: 'STOP', last: true));
    return out;
  }
}

// Chat Completions (OpenRouter, Groq, DeepSeek, xAI, Mistral) ------------------

enum Chat { openRouter, groq, deepSeek, xai, mistral }

class ChatMock extends StrictMock {
  ChatMock(this.dialect)
      : super(switch (dialect) {
          Chat.openRouter => <String>{'anthropic/claude-sonnet-5.5', 'openai/gpt-6.1-terra', 'google/gemini-3.8-flash', 'anthropic/claude-haiku-5.5'},
          Chat.groq => <String>{'openai/gpt-oss-120b', 'openai/gpt-oss-20b', 'qwen/qwen3.8-27b'},
          Chat.deepSeek => <String>{'deepseek-flash', 'deepseek-v4-pro'},
          Chat.xai => <String>{'grok-4.7', 'grok-4.6', 'grok-4.5'},
          Chat.mistral => <String>{'mistral-large-latest', 'mistral-medium-latest', 'mistral-small-latest'},
        });

  final Chat dialect;

  String get _prefix => switch (dialect) {
        Chat.openRouter => '/api/v1',
        Chat.groq => '/openai/v1',
        Chat.deepSeek => '',
        Chat.xai || Chat.mistral => '/v1',
      };

  @override
  String get baseUrl => '$origin$_prefix';

  /// Reasoning the mock gave out with each tool call id, for the echo rules.
  final Map<String, Object?> _reasoningByCall = <String, Object?>{};

  Out _e(int status, String message, {String type = 'invalid_request_error', Object? code, Map<String, String> headers = const <String, String>{}}) =>
      switch (dialect) {
        Chat.openRouter => Out.json(status, <String, Object?>{
            'error': <String, Object?>{'code': status, 'message': message, 'metadata': const <String, Object?>{}},
          }, headers: headers),
        // Observed: xAI's body is {code, error} with the message as a string.
        Chat.xai => Out.json(status, <String, Object?>{'code': code ?? type, 'error': message}, headers: headers),
        Chat.mistral => Out.json(status, <String, Object?>{'object': 'error', 'message': message, 'type': type, 'param': null, 'code': code}, headers: headers),
        Chat.groq => Out.json(status, <String, Object?>{
            'error': <String, Object?>{'message': message, 'type': type, 'code': ?code},
          }, headers: headers),
        Chat.deepSeek => Out.json(status, <String, Object?>{
            'error': <String, Object?>{'message': message, 'type': type, 'param': null, 'code': code ?? 'invalid_request_error'},
          }, headers: headers),
      };

  Never _bad(String message, {int status = 400, String type = 'invalid_request_error', Object? code}) =>
      throw Refused(_e(status, message, type: type, code: code), message);

  Out? _authError(HttpRequest req) {
    final h = req.headers.value('authorization');
    if (h == 'Bearer ${StrictMock.goodKey}') return null;
    final missing = h == null || !h.startsWith('Bearer ') || h.length <= 7;
    final k = missing ? '' : h.substring(7);
    final tail = k.length > 4 ? k.substring(k.length - 4) : k;
    // The bodies below are what each real service answered a fake key on
    // 2026-11-24 (test/live_endpoints_test.dart).
    return switch (dialect) {
      // (A key without OpenRouter's own prefix reads as no key at all.)
      Chat.openRouter => _e(401, missing || !k.startsWith('sk-or-') ? 'Missing Authentication header' : 'User not found.'),
      Chat.groq => _e(401, 'Invalid API Key', code: 'invalid_api_key'),
      Chat.deepSeek => _e(401, 'Authentication Fails, Your api key: ****$tail is invalid (request_id: ${rid(8).toLowerCase()})', type: 'authentication_error'),
      // xAI answers a wrong key with a 400.
      Chat.xai => _e(400, 'Incorrect API key provided. You can obtain an API key from https://console.x.ai.', code: 'invalid-argument'),
      Chat.mistral => Out.json(401, <String, Object?>{'detail': 'Invalid API Key'}),
    };
  }

  Out _unknownModel(String m) => switch (dialect) {
        // The errors page's example for a pre-stream error.
        Chat.openRouter => _e(400, '$m is not a valid model ID'),
        Chat.groq => _e(404, 'The model `$m` does not exist or you do not have access to it.', code: 'model_not_found'),
        Chat.deepSeek => _e(400, 'Model Not Exist'),
        Chat.xai => _e(404, 'The model $m does not exist or your team does not have access to it.', code: 'Some requested entity was not found'),
        Chat.mistral => _e(400, 'Invalid model: $m', type: 'invalid_model', code: '1500'),
      };

  Out _fault(Fault f, String model, Map<String, Object?> req) {
    const retry = <String, String>{'retry-after': '2'};
    return switch (f) {
      Fault.midStream => _broken(model, req),
      Fault.invalid => _e(dialect == Chat.mistral ? 422 : 400, "'messages.1' : value must be a string", code: dialect == Chat.mistral ? '3051' : null),
      Fault.rateLimit => switch (dialect) {
          Chat.groq => _e(429,
              'Rate limit reached for model `openai/gpt-oss-120b` in organization `org_mock` service tier `on_demand` on requests per minute (RPM): Limit 30, Used 30, Requested 1. Please try again in 2s.',
              type: 'requests', code: 'rate_limit_exceeded', headers: retry),
          Chat.mistral => _e(429, 'Requests rate limit exceeded', type: 'rate_limited', code: '1300', headers: retry),
          _ => _e(429, 'Rate limit exceeded', type: 'rate_limit_error', code: dialect == Chat.xai ? 'Too many requests' : null, headers: retry),
        },
      Fault.server => _e(dialect == Chat.openRouter ? 502 : 500, dialect == Chat.openRouter ? 'Provider returned error' : 'Internal server error', type: 'internal_server_error'),
      Fault.overloaded => _e(503, dialect == Chat.openRouter ? 'Provider is temporarily overloaded' : 'Service is too busy. Please try again later.', type: 'service_unavailable_error',
          headers: retry),
    };
  }

  Set<String> get _topLevel => switch (dialect) {
        // Mistral forbids extra fields (422 extra_forbidden).
        Chat.mistral => const <String>{
            'model', 'messages', 'temperature', 'top_p', 'max_tokens', 'stream', 'stop', 'random_seed', 'response_format', 'tools', 'tool_choice',
            'presence_penalty', 'frequency_penalty', 'n', 'prediction', 'parallel_tool_calls', 'prompt_mode', 'safe_prompt', 'reasoning_effort',
          },
        _ => const <String>{
            'model', 'messages', 'temperature', 'top_p', 'max_tokens', 'max_completion_tokens', 'stream', 'stream_options', 'stop', 'seed', 'tools',
            'tool_choice', 'parallel_tool_calls', 'response_format', 'reasoning_effort', 'reasoning', 'thinking', 'user', 'n', 'service_tier',
            'presence_penalty', 'frequency_penalty', 'include_reasoning', 'reasoning_format', 'logprobs', 'top_logprobs', 'logit_bias', 'metadata', 'store',
          },
      };

  bool _sees(String model) => switch (dialect) {
        Chat.groq => model == 'qwen/qwen3.8-27b',
        Chat.deepSeek => model == 'deepseek-flash',
        _ => true,
      };

  @override
  Out respond(HttpRequest req, String raw) {
    final path = req.uri.path;
    if (req.method == 'GET' && path == '$_prefix/models') {
      final a = _authError(req);
      if (a != null) return a;
      return Out.json(200, <String, Object?>{
        'object': 'list',
        'data': <Object?>[
          for (final m in models)
            <String, Object?>{
              'id': m,
              'object': 'model',
              'created': 1763856000,
              'owned_by': 'mock',
              if (dialect == Chat.openRouter) 'supported_parameters': <String>['tools', 'tool_choice', 'reasoning', 'max_completion_tokens'],
              if (dialect == Chat.mistral) 'capabilities': <String, Object?>{'completion_chat': true, 'function_calling': true, 'vision': true},
            },
          if (dialect == Chat.groq) <String, Object?>{'id': 'whisper-large-v3', 'object': 'model', 'created': 1763856000, 'owned_by': 'OpenAI'},
          if (dialect == Chat.mistral)
            <String, Object?>{
              'id': 'mistral-embed',
              'object': 'model',
              'capabilities': <String, Object?>{'completion_chat': false, 'function_calling': false},
            },
        ],
      });
    }
    if (req.method != 'POST' || path != '$_prefix/chat/completions') return _e(404, 'Not Found', code: 'not_found');
    final a = _authError(req);
    if (a != null) return a;
    final j = decodeMap(raw);
    if (j == null) _bad('We could not parse the JSON body of your request.');
    if (dialect == Chat.mistral) {
      for (final k in j.keys) {
        if (!_topLevel.contains(k)) _bad('Extra inputs are not permitted: body.$k', status: 422, code: 'extra_forbidden');
      }
    } else if (dialect == Chat.groq) {
      for (final k in const <String>['logprobs', 'logit_bias', 'top_logprobs']) {
        if (j.containsKey(k)) _bad('`$k` is not supported');
      }
    }
    final model = j['model'];
    if (model is! String) _bad('model is required');
    if (!models.contains(model)) throw Refused(_unknownModel(model), 'model');
    if (faults.isNotEmpty) return _fault(faults.removeAt(0), model, j);
    _validate(j, model);
    accepted.add(j);
    return Out.sse(_stream(nextStep(), model, j));
  }

  Out _broken(String model, Map<String, Object?> req) {
    final full = _stream(const Step.say('Opening the browser for you now.'), model, req);
    final start = full.where((c) => c.startsWith('data: {')).take(2).toList();
    final last = (jsonDecode(start.last.substring(6)) as Map).cast<String, Object?>();
    return switch (dialect) {
      // The streaming page's mid-stream error: HTTP 200, the error beside the
      // choices, finish_reason "error", and the stream ends.
      Chat.openRouter => Out.sse(<String>[
          ': OPENROUTER PROCESSING\n\n',
          ...start,
          'data: ${jsonEncode(<String, Object?>{
            ...last,
            'provider': 'Anthropic',
            'error': <String, Object?>{'code': 502, 'message': 'Provider disconnected unexpectedly'},
            'choices': <Object?>[
              <String, Object?>{'index': 0, 'delta': <String, Object?>{'content': ''}, 'finish_reason': 'error'},
            ],
          })}\n\n',
        ]),
      // DeepSeek's finish reason for a reply stopped for want of capacity.
      Chat.deepSeek => Out.sse(<String>[
          ...start,
          'data: ${jsonEncode(<String, Object?>{
            ...last,
            'choices': <Object?>[
              <String, Object?>{'index': 0, 'delta': <String, Object?>{'content': ''}, 'finish_reason': 'insufficient_system_resource', 'logprobs': null},
            ],
          })}\n\n',
          'data: [DONE]\n\n',
        ]),
      // A connection that ends before the reply does.
      _ => Out.sse(start),
    };
  }

  void _validate(Map<String, Object?> j, String model) {
    if (j['n'] != null && j['n'] != 1) _bad("'n' : number must be at most 1");
    final effort = j['reasoning_effort'];
    if (effort != null) {
      final ok = switch (dialect) {
        Chat.groq => model.startsWith('openai/gpt-oss') ? const <String>{'low', 'medium', 'high'} : const <String>{'none', 'default', 'low', 'medium', 'high'},
        Chat.deepSeek => const <String>{'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'},
        _ => const <String>{'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'},
      };
      if (!ok.contains(effort)) _bad('`reasoning_effort` must be one of ${ok.join(', ')}');
    }
    final r = j['reasoning'];
    if (r is Map && r['effort'] != null && r['max_tokens'] != null) _bad('Only one of "reasoning.effort" and "reasoning.max_tokens" can be specified');
    final tools = mapsOf(j['tools']);
    for (var i = 0; i < tools.length; i++) {
      final f = tools[i]['function'];
      if (tools[i]['type'] != 'function' || f is! Map) _bad("'tools.$i.type' : value is not one of the allowed values ['function']");
      if (f['name'] is! String || !toolName.hasMatch(f['name'] as String)) _bad("'tools.$i.function.name' : string does not match pattern");
    }
    final choice = j['tool_choice'];
    if (choice is String) {
      final ok = dialect == Chat.mistral ? const <String>{'auto', 'none', 'any', 'required'} : const <String>{'auto', 'none', 'required'};
      if (!ok.contains(choice)) _bad("'tool_choice' : value is not one of the allowed values");
    }
    final messages = j['messages'];
    if (messages is! List || messages.isEmpty) _bad("'messages' : minimum number of items is 1");
    final thinking = dialect == Chat.deepSeek && (j['thinking'] as Map?)?['type'] != 'disabled';
    var open = <String>{};
    String? prevRole;
    for (var i = 0; i < messages.length; i++) {
      final m = messages[i];
      if (m is! Map) _bad("'messages.$i' : value must be an object");
      final role = m['role'];
      final roles = dialect == Chat.mistral ? const <String>{'system', 'user', 'assistant', 'tool'} : const <String>{'system', 'developer', 'user', 'assistant', 'tool'};
      if (!roles.contains(role)) _bad("'messages.$i.role' : value is not one of the allowed values");
      if (dialect == Chat.groq && m.containsKey('name')) _bad("'messages.$i.name' : property 'name' is unsupported");
      if (role != 'tool' && open.isNotEmpty) {
        _bad("An assistant message with 'tool_calls' must be followed by tool messages responding to each 'tool_call_id'. The following tool_call_ids did not have response messages: ${open.join(', ')}");
      }
      switch (role) {
        case 'system' || 'developer':
          if (m['content'] is! String && m['content'] is! List) _bad("'messages.$i.content' : value must be a string");
        case 'user':
          if (dialect == Chat.mistral && prevRole == 'tool') _bad("Unexpected role 'user' after role 'tool'", code: '3230');
          _content(m['content'], i, model, allowParts: true);
        case 'assistant':
          final calls = mapsOf(m['tool_calls']);
          final content = m['content'];
          if (calls.isEmpty && (content == null || (content is String && content.isEmpty))) {
            _bad("'messages.$i' : for 'role:assistant' the following must be satisfied[('messages.$i.content' : value must be a string) OR ('messages.$i.tool_calls' : value must be an array)]");
          }
          for (var k = 0; k < calls.length; k++) {
            final c = calls[k];
            final id = c['id'];
            final f = c['function'];
            if (id is! String || f is! Map || f['name'] is! String || f['arguments'] is! String) {
              _bad("'messages.$i.tool_calls.$k' : id, type and function {name, arguments} are required");
            }
            if (dialect == Chat.mistral && !RegExp(r'^[a-zA-Z0-9]{9}$').hasMatch(id)) {
              _bad('Tool call id was $id but must be a-z, A-Z, 0-9, with a length of 9.', status: 422, code: '3280');
            }
          }
          open = <String>{for (final c in calls) c['id'] as String};
          final source = calls.isEmpty ? null : _reasoningByCall[calls.first['id']];
          if (thinking && tools.isNotEmpty && m['reasoning_content'] is! String) {
            _bad('Missing `reasoning_content` field in the assistant message at message index $i. For more information, please refer to https://api-docs.deepseek.com/guides/thinking_mode#tool-calls');
          }
          if (dialect == Chat.deepSeek && source is String && m['reasoning_content'] is String && m['reasoning_content'] != source) {
            _bad('The `reasoning_content` of the assistant message at message index $i does not match the model output.');
          }
          if (dialect == Chat.openRouter && source is List && jsonEncode(m['reasoning_details']) != jsonEncode(source)) {
            // Anthropic's own refusal, passed on by OpenRouter.
            _bad('Provider returned error: messages.${i - 1}.content.0.type: Expected `thinking` or `redacted_thinking`, but found `tool_use`. When `thinking` is enabled, a final `assistant` message must start with a thinking block.');
          }
        case 'tool':
          final id = m['tool_call_id'];
          if (id is! String) _bad("'messages.$i.tool_call_id' : property 'tool_call_id' is missing");
          if (!open.contains(id)) _bad("Invalid parameter: messages with role 'tool' must be a response to a preceeding message with 'tool_calls'.");
          open.remove(id);
          final c = m['content'];
          if (c is List) {
            if (dialect != Chat.mistral && dialect != Chat.openRouter) _bad("'messages.$i.content' : value must be a string");
            _content(c, i, model, allowParts: true);
          } else if (c is! String) {
            _bad("'messages.$i.content' : value must be a string");
          }
      }
      prevRole = role as String;
    }
    if (open.isNotEmpty) {
      _bad("An assistant message with 'tool_calls' must be followed by tool messages responding to each 'tool_call_id'. The following tool_call_ids did not have response messages: ${open.join(', ')}");
    }
  }

  void _content(Object? content, int i, String model, {required bool allowParts}) {
    if (content is String) return;
    if (content is! List || !allowParts) _bad("'messages.$i.content' : value must be a string");
    for (var k = 0; k < content.length; k++) {
      final p = content[k];
      if (p is! Map) _bad("'messages.$i.content.$k' : value must be an object");
      switch (p['type']) {
        case 'text':
          if (p['text'] is! String) _bad("'messages.$i.content.$k.text' : value must be a string");
        case 'image_url':
          if (!_sees(model)) {
            // Groq's text models (observed); DeepSeek's text-only model.
            _bad("'messages.$i.content' : value must be a string");
          }
          final u = p['image_url'];
          final url = u is Map ? u['url'] : (dialect == Chat.mistral ? u : null);
          if (url is! String) _bad("'messages.$i.content.$k.image_url' : value must be an object with a url");
          if (!url.startsWith('https://') && !RegExp(r'^data:image/(png|jpeg|webp|gif);base64,').hasMatch(url)) {
            _bad("'messages.$i.content.$k.image_url.url' : invalid image data");
          }
          if (dialect == Chat.xai && !RegExp(r'^data:image/(png|jpeg);').hasMatch(url) && !url.startsWith('https://')) {
            _bad('Unsupported image format: only JPG/JPEG and PNG are supported.');
          }
        default:
          _bad("'messages.$i.content.$k.type' : value is not one of the allowed values ['text', 'image_url']");
      }
    }
  }

  String _callId() => switch (dialect) {
        Chat.mistral => rid(9),
        Chat.deepSeek => 'call_00_${rid(24)}',
        Chat.openRouter => 'toolu_vrtx_${rid(24)}',
        Chat.groq => 'fc_${rid(8).toLowerCase()}-${rid(4).toLowerCase()}-${rid(12).toLowerCase()}',
        Chat.xai => 'call_${_rnd.nextInt(1 << 30)}${_rnd.nextInt(1 << 30)}',
      };

  List<String> _stream(Step step, String model, Map<String, Object?> req) {
    final id = switch (dialect) {
      Chat.openRouter => 'gen-1763942400-${rid(20)}',
      Chat.mistral => rid(32).toLowerCase(),
      _ => 'chatcmpl-${rid(24)}',
    };
    Map<String, Object?> chunk(Map<String, Object?> delta, {String? finish}) => <String, Object?>{
          'id': id,
          'object': 'chat.completion.chunk',
          'created': 1763942400,
          'model': model,
          if (dialect == Chat.openRouter) 'provider': 'Anthropic',
          if (dialect != Chat.openRouter && dialect != Chat.mistral) 'system_fingerprint': 'fp_${rid(10).toLowerCase()}',
          'choices': <Object?>[
            <String, Object?>{
              'index': 0,
              'delta': delta,
              'finish_reason': finish,
              if (dialect == Chat.openRouter) 'native_finish_reason': finish,
              if (dialect != Chat.mistral) 'logprobs': null,
            },
          ],
        };
    String data(Map<String, Object?> c) => 'data: ${jsonEncode(c)}\n\n';
    final out = <String>[
      if (dialect == Chat.openRouter) ': OPENROUTER PROCESSING\n\n',
      if (dialect == Chat.deepSeek) ': keep-alive\n\n',
      data(chunk(<String, Object?>{'role': 'assistant', 'content': ''})),
    ];
    Object? reasoning;
    if (dialect == Chat.deepSeek) {
      const thought = 'The wearer wants a search; open the browser with the words.';
      reasoning = thought;
      for (final p in pieces(thought)) {
        out.add(data(chunk(<String, Object?>{'content': null, 'reasoning_content': p})));
      }
    } else if (dialect == Chat.openRouter) {
      final details = <Map<String, Object?>>[
        <String, Object?>{'type': 'reasoning.text', 'text': 'Open the browser ', 'format': 'anthropic-claude-v1', 'index': 0},
        <String, Object?>{'type': 'reasoning.text', 'text': 'with the search.', 'signature': 'sig_${rid(40)}', 'format': 'anthropic-claude-v1', 'index': 0},
      ];
      reasoning = <Map<String, Object?>>[
        <String, Object?>{
          'type': 'reasoning.text',
          'text': 'Open the browser with the search.',
          'format': 'anthropic-claude-v1',
          'index': 0,
          'signature': details[1]['signature'],
        },
      ];
      for (final d in details) {
        out.add(data(chunk(<String, Object?>{
          'content': '',
          'reasoning': d['text'],
          'reasoning_details': <Object?>[d],
        })));
      }
    }
    for (final p in step.text.isEmpty ? const <String>[] : pieces(step.text)) {
      out.add(data(chunk(<String, Object?>{'content': p})));
    }
    for (var i = 0; i < step.calls.length; i++) {
      final (name, args) = step.calls[i];
      final callId = _callId();
      if (reasoning != null) _reasoningByCall[callId] = reasoning;
      final a = jsonEncode(args);
      if (dialect == Chat.mistral) {
        // Mistral sends each call whole.
        out.add(data(chunk(<String, Object?>{
          'tool_calls': <Object?>[
            <String, Object?>{'id': callId, 'type': 'function', 'function': <String, Object?>{'name': name, 'arguments': a}, 'index': i},
          ],
        })));
        continue;
      }
      out.add(data(chunk(<String, Object?>{
        'tool_calls': <Object?>[
          <String, Object?>{'index': i, 'id': callId, 'type': 'function', 'function': <String, Object?>{'name': name, 'arguments': ''}},
        ],
      })));
      for (final p in pieces(a)) {
        out.add(data(chunk(<String, Object?>{
          'tool_calls': <Object?>[
            <String, Object?>{'index': i, 'function': <String, Object?>{'arguments': p}},
          ],
        })));
      }
    }
    final finish = step.calls.isEmpty ? 'stop' : 'tool_calls';
    final usage = <String, Object?>{
      'prompt_tokens': 2210,
      'completion_tokens': 64,
      'total_tokens': 2274,
      if (dialect == Chat.deepSeek) ...<String, Object?>{
        'prompt_cache_hit_tokens': 1920,
        'prompt_cache_miss_tokens': 290,
        'prompt_tokens_details': <String, Object?>{'cached_tokens': 1920},
        'completion_tokens_details': <String, Object?>{'reasoning_tokens': 14},
      },
      if (dialect == Chat.openRouter) ...<String, Object?>{
        'cost': 0.00071,
        'prompt_tokens_details': <String, Object?>{'cached_tokens': 1900},
      },
    };
    switch (dialect) {
      case Chat.openRouter:
        out
          ..add(data(chunk(const <String, Object?>{}, finish: finish)))
          ..add(data(<String, Object?>{
            ...chunk(<String, Object?>{'content': '', 'role': 'assistant'}, finish: finish),
            'usage': usage,
          }));
      case Chat.groq:
        out.add(data(<String, Object?>{
          ...chunk(const <String, Object?>{}, finish: finish),
          'x_groq': <String, Object?>{'id': 'req_${rid(26).toLowerCase()}', 'usage': usage},
        }));
      case Chat.deepSeek || Chat.xai || Chat.mistral:
        out.add(data(<String, Object?>{...chunk(const <String, Object?>{}, finish: finish), 'usage': usage}));
    }
    out.add('data: [DONE]\n\n');
    return out;
  }
}
