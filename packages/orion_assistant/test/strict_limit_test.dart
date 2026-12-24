import 'package:orion_assistant/orion_assistant.dart';
import 'package:flutter_test/flutter_test.dart';

/// The API rejects a request with more than 20 strict tools ("Too many strict tools"); every assistant turn
/// failed on the phone once the browser tools were added as strict extras.
void main() {
  test('a request with many extra tools stays within 20 strict tools', () {
    final extra = <AssistantExtraTool>[
      for (var i = 0; i < 12; i++)
        AssistantExtraTool(
          name: 'extra_$i',
          description: 'x',
          properties: const <String, Object?>{},
          required: const <String>[],
          reversible: true,
          promptRules: '',
          run: (_) async => 'ok',
        ),
    ];
    final tools = allTools(extra: extra);
    expect(tools.where((t) => t['strict'] == true).length, lessThanOrEqualTo(20));
    expect(tools.where((t) => (t['name'] as String?)?.startsWith('extra_') ?? false).every((t) => t['strict'] != true), isTrue);
  });
}
