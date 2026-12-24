import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

class _Host implements KeyboardHost {
  int shows = 0, hides = 0;
  @override
  void showKeyboard(TextTarget target) => shows++;
  @override
  void hideKeyboard() => hides++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const method = MethodChannel('orion/web');
  const stream = EventChannel('orion/web/events');

  test('window switches clear the old keyboard; background focus cannot steal it', () async {
    MockStreamHandlerEventSink? sink;
    final generations = <String, int>{};
    final typed = <String>[];
    messenger.setMockStreamHandler(stream,
        MockStreamHandler.inline(onListen: (_, s) => sink = s));
    messenger.setMockMethodCallHandler(method, (c) async {
      final args = c.arguments as Map?;
      if (c.method == 'create') {
        generations[args!['id'] as String] = args['generation'] as int;
        return {'textureId': generations.length};
      }
      if (c.method == 'type') {
        typed.add(args!['id'] as String);
        return 'ok';
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockStreamHandler(stream, null);
      messenger.setMockMethodCallHandler(method, null);
    });
    final hub = InputHub();
    final host = _Host();
    hub.keyboardHost = host;
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0.0, 0.0))..start();
    addTearDown(() {
      wm.dispose();
      hub.dispose();
    });
    await wm.open(const WindowSpec(id: 'a', title: 'A', kind: WindowKind.web));
    Future<void> field(String id) async {
      sink!.success({
        'id': id, 'generation': generations[id], 'event': 'focus',
        'kind': 'text', 'secure': false,
      });
      await Future<void>.delayed(Duration.zero);
    }
    await field('a');
    expect(hub.focusedText.value?.windowId, 'a');
    await hub.keyboard.typeText('first');
    expect(typed, ['a']);
    wm.focus('a');
    expect(hub.focusedText.value?.windowId, 'a', reason: 'same window retains keyboard');
    await wm.open(const WindowSpec(id: 'b', title: 'B', kind: WindowKind.web));
    expect(hub.focusedText.value, isNull);
    expect(host.hides, 1);
    await field('a');
    expect(hub.focusedText.value, isNull, reason: 'late background field cannot reopen keyboard');
    await hub.keyboard.typeText('not sent');
    expect(typed, ['a']);
    await field('b');
    expect(hub.focusedText.value?.windowId, 'b');
    await field('a');
    expect(hub.focusedText.value?.windowId, 'b');
    await hub.keyboard.typeText('second');
    expect(typed, ['a', 'b']);
    wm.focus('a');
    expect(hub.focusedText.value, isNull);
    expect(host.hides, 2);
    await field('a'); // re-selecting the same DOM field announces it again
    expect(hub.focusedText.value?.windowId, 'a');
    expect(host.shows, 3);
    await wm.close('a');
    await wm.close('b');
  });
}
