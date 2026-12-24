import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

Future<void> _turn() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('renderer loss retires exact lifetime and permits a fresh open', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const method = MethodChannel('orion/web');
    const stream = EventChannel('orion/web/events');
    MockStreamHandlerEventSink? sink;
    final generations = <int>[];
    int destroys = 0;
    messenger.setMockStreamHandler(stream, MockStreamHandler.inline(onListen: (_, s) => sink = s));
    messenger.setMockMethodCallHandler(method, (c) async {
      if (c.method == 'create') {
        generations.add((c.arguments as Map)['generation'] as int);
        return {'textureId': generations.length};
      }
      if (c.method == 'destroy') destroys++;
      return null;
    });
    final hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0.0, 0.0))..start();
    const spec = WindowSpec(id: 'page', title: 'Page', kind: WindowKind.web);
    try {
      await wm.open(spec);
      await _turn();
      final first = generations.single;
      expect(sink, isNotNull);
      sink!.success({'id':'page', 'generation':first, 'event':'focus', 'kind':'text'});
      await _turn();
      expect(hub.focusedText.value?.windowId, 'page');
      sink!.success({'id':'page', 'generation':first, 'event':'rendererGone'});
      await _turn();
      expect(wm.byId('page'), isNull);
      expect(hub.focusedText.value, isNull);
      final replacement = await wm.open(spec);
      expect(replacement.ready, isTrue);
      expect(replacement.textureId, 2);
      sink!.success({'id':'page', 'generation':first, 'event':'rendererGone'});
      await _turn();
      expect(wm.byId('page')?.textureId, 2, reason: 'stale native renderer cannot close replacement');
      expect(destroys, 1);
      await wm.close('page');
    } finally {
      wm.dispose();
      hub.dispose();
      messenger.setMockStreamHandler(stream, null);
      messenger.setMockMethodCallHandler(method, null);
    }
  });
}
