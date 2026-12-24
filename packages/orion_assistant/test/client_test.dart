import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orion_assistant/orion_assistant.dart';

/// The client must hand back every block exactly as the API will expect it
/// echoed: thinking with its signature, server tool use with its input,
/// the web search result block, text with citations.
void main() {
  test('echo fidelity of thinking, server tools, search results and citations', () async {
    final b = StringBuffer();
    void ev(String type, Map<String, Object?> data) {
      b.write('event: $type\ndata: ${jsonEncode(<String, Object?>{'type': type, ...data})}\n\n');
    }

    ev('message_start', <String, Object?>{
      'message': <String, Object?>{
        'id': 'msg_x',
        'model': 'claude-sonnet-5-5',
        'usage': <String, Object?>{'input_tokens': 2000, 'cache_creation_input_tokens': 1500, 'cache_read_input_tokens': 0, 'output_tokens': 1},
      },
    });
    ev('content_block_start', <String, Object?>{'index': 0, 'content_block': <String, Object?>{'type': 'thinking', 'thinking': ''}});
    ev('content_block_delta', <String, Object?>{'index': 0, 'delta': <String, Object?>{'type': 'thinking_delta', 'thinking': 'look at the heart'}});
    ev('content_block_delta', <String, Object?>{'index': 0, 'delta': <String, Object?>{'type': 'signature_delta', 'signature': 'sig'}});
    ev('content_block_delta', <String, Object?>{'index': 0, 'delta': <String, Object?>{'type': 'signature_delta', 'signature': 'nature'}});
    ev('content_block_stop', <String, Object?>{'index': 0});
    ev('content_block_start', <String, Object?>{
      'index': 1,
      'content_block': <String, Object?>{'type': 'server_tool_use', 'id': 'srvtoolu_1', 'name': 'web_search', 'input': <String, Object?>{}},
    });
    ev('content_block_delta', <String, Object?>{'index': 1, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': '{"query": "amm'}});
    ev('content_block_delta', <String, Object?>{'index': 1, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': 'an weather"}'}});
    ev('content_block_stop', <String, Object?>{'index': 1});
    final searchResult = <String, Object?>{
      'type': 'web_search_tool_result',
      'tool_use_id': 'srvtoolu_1',
      'content': <Object?>[
        <String, Object?>{'type': 'web_search_result', 'url': 'https://example.com/w', 'title': 'Weather', 'encrypted_content': 'abc', 'page_age': null},
      ],
    };
    ev('content_block_start', <String, Object?>{'index': 2, 'content_block': searchResult});
    ev('content_block_stop', <String, Object?>{'index': 2});
    ev('content_block_start', <String, Object?>{'index': 3, 'content_block': <String, Object?>{'type': 'text', 'text': ''}});
    ev('content_block_delta', <String, Object?>{'index': 3, 'delta': <String, Object?>{'type': 'text_delta', 'text': 'It is 18 degrees.'}});
    final cit = <String, Object?>{'type': 'web_search_result_location', 'url': 'https://example.com/w', 'title': 'Weather', 'encrypted_index': 'idx', 'cited_text': '18'};
    ev('content_block_delta', <String, Object?>{'index': 3, 'delta': <String, Object?>{'type': 'citations_delta', 'citation': cit}});
    ev('content_block_stop', <String, Object?>{'index': 3});
    ev('message_delta', <String, Object?>{'delta': <String, Object?>{'stop_reason': 'end_turn'}, 'usage': <String, Object?>{'output_tokens': 90, 'cache_read_input_tokens': 0}});
    ev('message_stop', <String, Object?>{});

    final client = AnthropicClient(
      keyProvider: () async => 'k',
      client: MockClient.streaming((req, body) async {
        expect(req.headers['anthropic-version'], '2026-10-21');
        expect(req.headers['anthropic-beta'], 'server-side-fallback-2026-07-01');
        expect(req.headers['x-api-key'], 'k');
        return http.StreamedResponse(Stream<List<int>>.value(utf8.encode(b.toString())), 200);
      }),
    );
    final events = await client.stream(const LlmRequest(model: 'claude-sonnet-5-5', system: '', messages: <Map<String, Object?>>[], maxTokens: 10)).toList();
    final done = events.whereType<MessageDoneEvent>().single;
    expect(done.stopReason, 'end_turn');
    expect(done.content, <Map<String, Object?>>[
      <String, Object?>{'type': 'thinking', 'thinking': 'look at the heart', 'signature': 'signature'},
      <String, Object?>{'type': 'server_tool_use', 'id': 'srvtoolu_1', 'name': 'web_search', 'input': <String, Object?>{'query': 'amman weather'}},
      searchResult,
      <String, Object?>{'type': 'text', 'text': 'It is 18 degrees.', 'citations': <Object?>[cit]},
    ]);
    expect(done.usage.inputTokens, 2000);
    expect(done.usage.cacheCreationInputTokens, 1500);
    expect(done.usage.outputTokens, 90);
    expect(done.usage.costUsd('claude-sonnet-5-5'), closeTo((2000 * 2 + 1500 * 2.5 + 90 * 10) / 1e6, 1e-9));
    expect(events.whereType<ThinkingDeltaEvent>().single.text, 'look at the heart');
  });

  test('invalid tool JSON is flagged, not parsed as empty input', () async {
    final b = StringBuffer();
    void ev(String type, Map<String, Object?> data) {
      b.write('event: $type\ndata: ${jsonEncode(<String, Object?>{'type': type, ...data})}\n\n');
    }

    ev('message_start', <String, Object?>{'message': <String, Object?>{'id': 'm', 'model': 'x', 'usage': <String, Object?>{}}});
    ev('content_block_start', <String, Object?>{'index': 0, 'content_block': <String, Object?>{'type': 'tool_use', 'id': 't', 'name': 'tap', 'input': <String, Object?>{}}});
    ev('content_block_delta', <String, Object?>{'index': 0, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': '{"id": "a", "x": 0.'}});
    ev('content_block_stop', <String, Object?>{'index': 0});
    ev('message_delta', <String, Object?>{'delta': <String, Object?>{'stop_reason': 'max_tokens'}, 'usage': <String, Object?>{'output_tokens': 5}});
    ev('message_stop', <String, Object?>{});
    final client = AnthropicClient(
      keyProvider: () async => 'k',
      client: MockClient.streaming((req, body) async => http.StreamedResponse(Stream<List<int>>.value(utf8.encode(b.toString())), 200)),
    );
    final events = await client.stream(const LlmRequest(model: 'claude-sonnet-5-5', system: '', messages: <Map<String, Object?>>[])).toList();
    final block = events.whereType<BlockDoneEvent>().single.block;
    expect(block['_invalid_json'], '{"id": "a", "x": 0.');
    expect(block['input'], <String, Object?>{});
    // The echoed content never carries the client-only marker.
    final done = events.whereType<MessageDoneEvent>().single;
    expect(done.content.single.containsKey('_invalid_json'), isFalse);
    expect(done.stopReason, 'max_tokens');
  });
}
