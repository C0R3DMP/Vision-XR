import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:orion_assistant/orion_assistant.dart';

/// Each provider's real address, called with an obviously fake key (no real
/// key is needed): the setup screen's key check and one chat request with the
/// assistant's tools must both come back as that provider's own "wrong key"
/// answer, never a 404, a wrong path or an answer the client cannot read, and
/// the wearer must see the "key rejected" line. This proves the address, the
/// path and the auth header of every provider against the real service.
///
/// It calls the real services, so it is off unless the run sets
/// ORION_LIVE_ENDPOINTS=1.
const String fakeKey = 'test-not-a-real-key-000';

/// Passes requests through and keeps each answer's status and body.
class Recording extends http.BaseClient {
  final http.Client _inner = http.Client();
  final List<(String, int, String)> answers = <(String, int, String)>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final res = await _inner.send(request);
    final bytes = await res.stream.toBytes();
    answers.add(('${request.method} ${request.url.replace(query: '')}', res.statusCode, utf8.decode(bytes, allowMalformed: true)));
    return http.StreamedResponse(Stream<List<int>>.value(bytes), res.statusCode,
        headers: res.headers, request: request, reasonPhrase: res.reasonPhrase);
  }

  @override
  void close() => _inner.close();
}

void main() {
  final on = Platform.environment['ORION_LIVE_ENDPOINTS'] == '1';
  for (final p in LlmProvider.all.where((p) => !p.isCustom)) {
    test('live ${p.id}: a fake key is refused as a wrong key by the real service', () async {
      if (!on) {
        markTestSkipped('set ORION_LIVE_ENDPOINTS=1 to call the real services');
        return;
      }
      final rec = Recording();
      final check = await checkLlmKey(p.client(keyProvider: () async => fakeKey, httpClient: rec), p.defaultModel);
      final events = await p
          .client(keyProvider: () async => fakeKey, httpClient: rec)
          .stream(LlmRequest(
            model: p.defaultModel,
            system: 'You are Orion.',
            messages: const <Map<String, Object?>>[
              <String, Object?>{
                'role': 'user',
                'content': <Map<String, Object?>>[
                  <String, Object?>{'type': 'text', 'text': 'open the browser and search machine learning'},
                ],
              },
            ],
            tools: allTools(),
          ))
          .toList();
      for (final (url, status, body) in rec.answers) {
        final oneLine = body.replaceAll(RegExp(r'\s+'), ' ').trim();
        // ignore: avoid_print
        print('LIVE ${p.id}: $url -> $status ${oneLine.length > 260 ? '${oneLine.substring(0, 260)}...' : oneLine}');
      }
      expect(rec.answers, hasLength(2), reason: 'one key check and one chat request, nothing sent again');
      for (final (url, status, _) in rec.answers) {
        expect(status, isNot(404), reason: '$url: the path exists');
        expect(status, anyOf(400, 401, 403), reason: '$url: an auth refusal');
      }
      expect(check.state, KeyState.wrongKey, reason: check.message);
      expect(check.message, 'This key was rejected. Check that it is copied in full.');
      final error = events.whereType<ApiErrorEvent>().single;
      expect(error.type, LlmError.authentication, reason: error.message);
      expect(LlmError.friendly(error.type), 'The API key was rejected. Check it in Settings.');
      rec.close();
    }, timeout: const Timeout(Duration(minutes: 1)));
  }
}
