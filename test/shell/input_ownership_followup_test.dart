import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const method = MethodChannel('orion/web');
  const events = EventChannel('orion/web/events');

  testWidgets('nested regions send one web touch per actual pointer event', (tester) async {
    final touches = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(method, (call) async {
      if (call.method == 'create') return {'textureId': 7};
      if (call.method == 'touch') {
        touches.add(Map<Object?, Object?>.from(call.arguments as Map));
      }
      return null;
    });
    final hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0.0, 0.0));
    final registry = RegionRegistry();
    final interaction = WindowInteraction(
      windows: wm,
      hub: hub,
      scene: () => throw StateError('No scene needed for content-only input'),
    );
    try {
      await wm.open(const WindowSpec(id: 'page', title: 'Page', kind: WindowKind.web));
      const inner = ValueKey('inner-content');
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: WindowRegionScope(
              windowId: 'page',
              registry: registry,
              record: false,
              handler: interaction,
              child: WindowRegion(
                kind: WindowRegionKind.content,
                child: SizedBox(
                  width: 200,
                  height: 200,
                  child: Center(
                    child: WindowRegion(
                      kind: WindowRegionKind.content,
                      child: const SizedBox(
                        key: inner,
                        width: 100,
                        height: 100,
                        child: ColoredBox(color: Colors.blue),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final start = tester.getTopLeft(find.byKey(inner)) + const Offset(20, 20);
      final gesture = await tester.startGesture(start);
      await tester.pump();
      await gesture.moveBy(const Offset(20, 10));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(touches.map((t) => t['action']), ['down', 'move', 'up']);
      expect(touches[1]['x'] as num, closeTo(0.4, 0.0001));
      expect(touches[1]['y'] as num, closeTo(0.3, 0.0001));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await wm.close('page');
      wm.dispose();
      hub.dispose();
      messenger.setMockMethodCallHandler(method, null);
    }
  });

  test('late Escape completion cannot clear a newly focused web field', () async {
    final generations = <String, int>{};
    final escape = Completer<String>();
    final keyEntered = Completer<void>();
    MockStreamHandlerEventSink? sink;
    messenger.setMockStreamHandler(events, MockStreamHandler.inline(onListen: (_, s) => sink = s));
    messenger.setMockMethodCallHandler(method, (call) async {
      final a = call.arguments as Map;
      if (call.method == 'create') {
        final id = a['id'] as String;
        generations[id] = a['generation'] as int;
        return {'textureId': generations.length};
      }
      if (call.method == 'key') {
        expect(a['id'], 'a');
        expect(a['key'], 'escape');
        keyEntered.complete();
        return escape.future;
      }
      return null;
    });
    final hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0.0, 0.0))..start();
    Future<void> turn() => Future<void>.delayed(Duration.zero);
    Future<void> focus(String id) async {
      wm.focus(id);
      expect(sink, isNotNull);
      sink!.success({'id': id, 'generation': generations[id], 'event': 'focus', 'kind': 'text'});
      await turn();
      expect(hub.focusedText.value?.windowId, id);
    }
    try {
      for (final id in ['a', 'b']) {
        await wm.open(WindowSpec(id: id, title: id, kind: WindowKind.web));
      }
      sink!.success({'id':'a', 'generation':generations['a'], 'event':'focus', 'kind':'text'});
      await turn();
      expect(hub.focusedText.value, isNull);
      await focus('a');
      final dismiss = hub.keyboard.dismiss();
      await keyEntered.future.timeout(const Duration(seconds: 5));
      await focus('b');
      escape.complete('ok');
      await dismiss;
      expect(hub.focusedText.value?.windowId, 'b');
    } finally {
      if (!escape.isCompleted) escape.complete('ok');
      await wm.close('a');
      await wm.close('b');
      wm.dispose();
      hub.dispose();
      await turn();
      messenger.setMockStreamHandler(events, null);
      messenger.setMockMethodCallHandler(method, null);
    }
  });
}
