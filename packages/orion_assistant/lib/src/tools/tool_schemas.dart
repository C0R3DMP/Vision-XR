/// Tool definitions the assistant sends with every request, in the neutral
/// form every provider's client understands: `name`, `description` and
/// `input_schema` (JSON Schema, every property required).
///
/// Two more keys are Claude's and are left out for the other providers:
/// `strict` (schema-valid input guaranteed when the API validates) and
/// `eager_input_streaming` (the input streams while it is generated, so the
/// first action can start before the message ends). Whatever the provider,
/// the loop validates the parsed input before running anything.
library;

import 'extra_tools.dart';

Map<String, Object?> _tool(String name, String description, Map<String, Object?> props, List<String> required) =>
    <String, Object?>{
      'name': name,
      'description': description,
      'strict': true,
      'eager_input_streaming': true,
      'input_schema': <String, Object?>{
        'type': 'object',
        'properties': props,
        'required': required,
        'additionalProperties': false,
      },
    };

const Map<String, Object?> _id = <String, Object?>{'type': 'string', 'description': 'Window id from the window list.'};
const Map<String, Object?> _frac = <String, Object?>{
  'type': 'number',
  'description': 'Fraction 0..1 of the window content, 0,0 is the top left corner of the screenshot.',
};

/// Tools that change nothing the wearer cannot undo with one gesture. They
/// run as soon as their input arrives, before the message ends.
const Set<String> reversibleTools = <String>{
  'open_app',
  'focus_window',
  'move_window',
  'resize_window',
  'scroll',
  'say',
  'remember',
  'look',
};

/// The window shapes open_app takes.
const List<String> windowLayouts = <String>['wide_video', 'vertical_shorts', 'standard'];

/// The layout to open with, from the name the model gave and the layout it
/// chose: a name that says shorts is the vertical feed whatever was chosen,
/// YouTube and video are the big screen unless Shorts were asked for, and a
/// missing layout is standard.
String resolveLayout(String name, String? layout, {String? appId}) {
  final n = name.toLowerCase();
  if (n.contains('short') || appId == 'shorts') return 'vertical_shorts';
  final video = appId == 'youtube' || appId == 'video' || n.contains('youtube') || n.contains('you tube');
  if (video && layout != 'vertical_shorts') return 'wide_video';
  return windowLayouts.contains(layout) ? layout! : 'standard';
}

/// Tools held until the message ends without a refusal or a cut-off.
const Set<String> heldTools = <String>{'tap', 'drag', 'type_text', 'key', 'close_window'};

final List<Map<String, Object?>> clientTools = <Map<String, Object?>>[
  _tool(
    'open_app',
    'Open an app by name (instagram, youtube, shorts, x, docs, notes) or any URL in a new floating window, '
        'or focus it if it is already open. Returns the window id. The layout shapes the window: '
        'wide_video is the big 16:9 screen (YouTube home, search and any video, the video fills it when it plays), '
        'vertical_shorts is the vertical feed (YouTube Shorts), standard is the app as it is.',
    <String, Object?>{
      'name': <String, Object?>{'type': 'string', 'description': 'App name from the catalog, or a full URL.'},
      'layout': <String, Object?>{
        'type': 'string',
        'enum': windowLayouts,
        'description': 'wide_video for YouTube and every video request, vertical_shorts only for YouTube Shorts, standard otherwise.',
      },
      'query': <String, Object?>{
        'type': 'string',
        'description': 'A search to open with (YouTube: the results page for these words, ready to pick a video); '
            'an empty string for none.',
      },
    },
    // Every property is required (an empty query means none): strict tool
    // use is safest without optional properties.
    <String>['name', 'layout', 'query'],
  ),
  _tool('close_window', 'Close a window.', <String, Object?>{'id': _id}, <String>['id']),
  _tool('focus_window', 'Bring a window to the front and focus it.', <String, Object?>{'id': _id}, <String>['id']),
  _tool(
    'move_window',
    'Move a window in the room.',
    <String, Object?>{
      'id': _id,
      'to': <String, Object?>{
        'type': 'string',
        'enum': <String>['left', 'right', 'up', 'down', 'closer', 'farther', 'center', 'front', 'pin', 'leave', 'follow'],
        'description': 'Direction, or center (in front of the wearer) or front (in front of the current gaze). '
            'pin: keep the window in the view of the wearer as they turn ("pin it to my view"); '
            'leave: leave it at its place in the room ("leave it here"); follow: it travels with them as they walk.',
      },
      'amount': <String, Object?>{
        'type': 'number',
        'description': 'Steps of about 20 degrees or 0.3 m. 1 is one step.',
      },
    },
    <String>['id', 'to', 'amount'],
  ),
  _tool(
    'resize_window',
    'Scale a window.',
    <String, Object?>{
      'id': _id,
      'scale': <String, Object?>{'type': 'number', 'description': 'Multiplier on the current width, 0.5 to 2.'},
    },
    <String>['id', 'scale'],
  ),
  _tool(
    'tap',
    'Tap inside a window at a point of its screenshot.',
    <String, Object?>{'id': _id, 'x': _frac, 'y': _frac},
    <String>['id', 'x', 'y'],
  ),
  _tool(
    'drag',
    'Drag inside a window from one point of its screenshot to another (swipe).',
    <String, Object?>{
      'id': _id,
      'from_x': _frac,
      'from_y': _frac,
      'to_x': _frac,
      'to_y': _frac,
    },
    <String>['id', 'from_x', 'from_y', 'to_x', 'to_y'],
  ),
  _tool(
    'scroll',
    'Scroll the content of a window. Use down to see what is below (next reel, next post).',
    <String, Object?>{
      'id': _id,
      'direction': <String, Object?>{
        'type': 'string',
        'enum': <String>['up', 'down', 'left', 'right'],
      },
      'amount': <String, Object?>{
        'type': 'number',
        'description': 'Fraction of the window height or width, 0.1 to 1. One reel or short is 1.',
      },
    },
    <String>['id', 'direction', 'amount'],
  ),
  _tool(
    'type_text',
    'Type text into the focused field of a window. Tap the field first if it is not focused. '
        'Never type a password.',
    <String, Object?>{
      'id': _id,
      'text': <String, Object?>{'type': 'string'},
    },
    <String>['id', 'text'],
  ),
  _tool(
    'key',
    'Press a key in a window.',
    <String, Object?>{
      'id': _id,
      'name': <String, Object?>{
        'type': 'string',
        'enum': <String>['back', 'home', 'enter', 'tab', 'escape', 'up', 'down', 'left', 'right', 'playPause'],
      },
    },
    <String>['id', 'name'],
  ),
  _tool(
    'say',
    'Speak to the wearer. Short, one or two sentences. Use it to answer, to confirm what you did, '
        'or to ask before anything that sends a message or spends money. Each sentence starts with one '
        'subtle tone tag in square brackets, for example "[warm] Done." Numbers as words. The wearer\'s language.',
    <String, Object?>{
      'text': <String, Object?>{
        'type': 'string',
        'description': 'One or two short sentences, each starting with one tone tag like [calm] or [slightly amused].',
      },
    },
    <String>['text'],
  ),
  _tool(
    'look',
    'Get a fresh screenshot of a window, or the camera view of the room (id "camera").',
    <String, Object?>{'id': _id},
    <String>['id'],
  ),
  _tool(
    'remember',
    'Save a short note about the wearer or a preference for later sessions.',
    <String, Object?>{
      'note': <String, Object?>{'type': 'string'},
    },
    <String>['note'],
  ),
];

/// The client tools of one request, in a stable order (they are part of
/// the cached prefix where the provider caches): the package's own, then
/// the app's [extra] tools. A provider's own web search is added by its
/// client, not here.
List<Map<String, Object?>> allTools({List<AssistantExtraTool> extra = const <AssistantExtraTool>[]}) => <Map<String, Object?>>[
      ...clientTools,
      for (final t in extra) t.definition,
    ];

/// Validates a tool input against its schema the way the loop needs it:
/// every required key present with the right primitive type and enum value.
/// Returns null when valid, or a message for the model.
String? validateToolInput(String name, Object? input, {List<AssistantExtraTool> extra = const <AssistantExtraTool>[]}) {
  final def = clientTools.where((t) => t['name'] == name).firstOrNull ??
      extra.where((t) => t.name == name).map((t) => t.definition).firstOrNull;
  if (def == null) return 'unknown tool $name';
  if (input is! Map) return 'input must be an object';
  final schema = def['input_schema'] as Map<String, Object?>;
  final props = schema['properties'] as Map<String, Object?>;
  final required = schema['required'] as List<String>;
  for (final r in required) {
    if (!input.containsKey(r)) return 'missing $r';
  }
  for (final e in input.entries) {
    final p = props[e.key] as Map<String, Object?>?;
    if (p == null) return 'unknown field ${e.key}';
    final t = p['type'];
    final v = e.value;
    if (t == 'string' && v is! String) return '${e.key} must be a string';
    if (t == 'number' && v is! num) return '${e.key} must be a number';
    final en = p['enum'] as List<String>?;
    if (en != null && !en.contains(v)) return '${e.key} must be one of ${en.join(', ')}';
    if (p == _frac && v is num && (v < 0 || v > 1)) return '${e.key} must be between 0 and 1';
  }
  return null;
}
