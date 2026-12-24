/// Tools the app adds to the assistant beside the package's own: the
/// definition the model sees, the rules for the system prompt, and the
/// function that runs it in the app.
library;

class AssistantExtraTool {
  const AssistantExtraTool({
    required this.name,
    required this.description,
    required this.run,
    this.properties = const <String, Object?>{},
    this.required = const <String>[],
    this.reversible = true,
    this.promptRules = '',
    this.actionLabel,
  });

  final String name;
  final String description;
  final Map<String, Object?> properties;
  final List<String> required;

  /// Runs as soon as its input arrives (true), or waits for the end of the
  /// message like tap and type_text (false).
  final bool reversible;

  /// A paragraph appended to the system prompt (when to use the tool).
  final String promptRules;

  /// The transcript line after it ran; the result text when null.
  final String? actionLabel;

  /// Runs the tool; the returned text goes back to the model as the result.
  final Future<String> Function(Map<String, Object?> input) run;

  /// The tool's definition in the request, like the package's own tools.
  Map<String, Object?> get definition => <String, Object?>{
        'name': name,
        'description': description,
        // Not strict: the API allows at most 20 strict tools in one request and the package's own
        // tools use most of that; the loop validates every input before it runs anything.
        'eager_input_streaming': true,
        'input_schema': <String, Object?>{
          'type': 'object',
          'properties': properties,
          'required': required,
          'additionalProperties': false,
        },
      };
}
