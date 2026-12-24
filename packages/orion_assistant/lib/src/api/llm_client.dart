import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'llm_types.dart';

export 'llm_types.dart';

/// A language model provider behind one interface: a streamed request with
/// tools, the model list, and the cache warm-up where the provider has one.
///
/// A client sends the key only to its own [baseUrl]. It keeps nothing: no
/// log, no file, no copy of the conversation.
abstract class LlmClient {
  LlmClient({required this.keyProvider, required this.baseUrl, http.Client? client}) : httpClient = client ?? http.Client();

  /// Reads the key when a request is built. Null or empty: no key.
  final Future<String?> Function() keyProvider;

  /// The provider's address, without a trailing slash.
  final String baseUrl;

  final http.Client httpClient;

  /// Streams one request. Every failure is an [ApiErrorEvent] with one of
  /// [LlmError]'s types (never an exception); a reply that ends early is
  /// [LlmError.cut]. Cancelling the subscription closes the connection.
  Stream<ApiEvent> stream(LlmRequest request, {Duration timeout = const Duration(seconds: 90)});

  /// The models this key can use for chat, best first where the provider
  /// says nothing about order. Throws [LlmException].
  Future<List<LlmModel>> listModels({Duration timeout = const Duration(seconds: 20)});

  /// Whether the provider has a web search of its own that works beside
  /// client tools ([LlmRequest.webSearch]).
  bool get webSearch => false;

  /// Refreshes the provider's prompt cache for [request]'s prefix without a
  /// reply, where the provider caches on request. Null elsewhere.
  Future<Map<String, Object?>?> warm(LlmRequest request, {Duration timeout = const Duration(seconds: 30)}) async => null;

  void close() => httpClient.close();

  // Shared by the clients ---------------------------------------------------

  /// The key, trimmed, or null.
  Future<String?> readKey() async {
    final k = (await keyProvider())?.trim();
    return k == null || k.isEmpty ? null : k;
  }

  /// POSTs [body] as JSON and returns the streamed response, or an error
  /// event when nothing came back.
  Future<(http.StreamedResponse?, ApiErrorEvent?)> postJson(
    Uri url,
    Map<String, String> headers,
    Map<String, Object?> body,
    Duration timeout,
  ) async {
    final req = http.Request('POST', url)
      ..headers.addAll(<String, String>{'content-type': 'application/json', ...headers})
      ..body = jsonEncode(body);
    try {
      return (await httpClient.send(req).timeout(timeout), null);
    } on TimeoutException {
      return (null, const ApiErrorEvent(LlmError.timeout, 'The request timed out'));
    } catch (e) {
      // The error's own text can carry the address: only its kind is kept.
      return (null, ApiErrorEvent(LlmError.connection, 'No connection (${e.runtimeType})'));
    }
  }

  /// GETs [url] and decodes the JSON answer. Throws [LlmException].
  Future<Map<String, Object?>> getJson(Uri url, Map<String, String> headers, Duration timeout) async {
    http.Response res;
    try {
      res = await httpClient.get(url, headers: headers).timeout(timeout);
    } on TimeoutException {
      throw LlmException(LlmError.timeout, 'The request timed out');
    } catch (e) {
      throw LlmException(LlmError.connection, 'No connection (${e.runtimeType})');
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final e = errorFromBody(res.statusCode, utf8.decode(res.bodyBytes, allowMalformed: true));
      throw LlmException(e.type, e.message, status: res.statusCode);
    }
    try {
      final j = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      if (j is Map) return j.cast<String, Object?>();
      // Some compatible servers answer a bare list.
      return <String, Object?>{'data': j};
    } catch (_) {
      throw LlmException(LlmError.badResponse, 'The answer was not JSON', status: res.statusCode);
    }
  }

  /// The provider's error body as one event. Each client knows its own
  /// body shape; this is the common fallback.
  ApiErrorEvent errorFromBody(int status, String body) => ApiErrorEvent(LlmError.fromStatus(status), cutText(body), status: status);

  /// The server-sent events of [res]: each event's name (when it has one)
  /// and its data. Comment lines are skipped. A stall longer than [timeout]
  /// ends the stream with a [TimeoutException].
  static Stream<(String?, String)> sse(http.StreamedResponse res, Duration timeout) async* {
    String? name;
    final data = StringBuffer();
    var hasData = false;
    final lines = res.stream.transform(utf8.decoder).transform(const LineSplitter()).timeout(timeout);
    await for (final line in lines) {
      if (line.isEmpty) {
        if (hasData) yield (name, data.toString());
        name = null;
        data.clear();
        hasData = false;
        continue;
      }
      if (line.startsWith(':')) continue;
      if (line.startsWith('event:')) {
        name = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        if (hasData) data.write('\n');
        final v = line.substring(5);
        data.write(v.startsWith(' ') ? v.substring(1) : v);
        hasData = true;
      }
    }
    // A last event without its closing blank line.
    if (hasData) yield (name, data.toString());
  }

  /// At most 300 characters of a provider's message.
  static String cutText(String s) {
    final t = s.trim();
    return t.length > 300 ? '${t.substring(0, 300)}...' : t;
  }

  /// The media type of an image by its first bytes (JPEG unless it is PNG,
  /// WebP or GIF).
  static String imageType(String base64Data) {
    if (base64Data.startsWith('iVBOR')) return 'image/png';
    if (base64Data.startsWith('UklGR')) return 'image/webp';
    if (base64Data.startsWith('R0lGOD')) return 'image/gif';
    return 'image/jpeg';
  }
}

/// What a client learned about a model from the provider's refusals: a
/// request field it does not take is left out from then on. Kept in memory
/// for the run.
class ModelQuirks {
  final Map<String, Set<String>> _dropped = <String, Set<String>>{};

  bool has(String model, String quirk) => _dropped[model]?.contains(quirk) ?? false;

  /// True when [quirk] was not known yet for [model].
  bool add(String model, String quirk) => (_dropped[model] ??= <String>{}).add(quirk);
}
