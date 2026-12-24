import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

Future<void> turn() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  test(
    'web: stale generation events do not affect reopened window or keyboard',
    () async {
      const method = MethodChannel('orion/web');
      const stream = EventChannel('orion/web/events');
      MockStreamHandlerEventSink? sink;
      final generations = <int>[];
      messenger.setMockStreamHandler(
        stream,
        MockStreamHandler.inline(
          onListen: (_, s) {
            sink = s;
          },
        ),
      );
      messenger.setMockMethodCallHandler(method, (c) async {
        if (c.method == 'create') {
          generations.add((c.arguments as Map)['generation'] as int);
          return {'textureId': generations.length};
        }
        return null;
      });
      final hub = InputHub();
      final wm = WindowManagerImpl(input: hub, currentGaze: () => (0.0, 0.0))
        ..start();
      final spec = WindowSpec(id: 'same', title: 'Same', kind: WindowKind.web);
      await wm.open(spec);
      await wm.close('same');
      await wm.open(spec);
      expect(generations[0], isNot(generations[1]));
      expect(sink, isNotNull);
      sink!.success({
        'id': 'same',
        'generation': generations[0],
        'event': 'finished',
        'title': 'old',
      });
      sink!.success({
        'id': 'same',
        'generation': generations[0],
        'event': 'focus',
        'kind': 'text',
        'value': 'stale',
      });
      await turn();
      expect(wm.byId('same')!.pageTitle, isNull);
      expect(hub.focusedText.value, isNull);
      sink!.success({
        'id': 'same',
        'generation': generations[1],
        'event': 'finished',
        'title': 'new',
      });
      await turn();
      expect(wm.byId('same')!.pageTitle, 'new');
      await wm.close('same');
      wm.dispose();
      messenger.setMockStreamHandler(stream, null);
      messenger.setMockMethodCallHandler(method, null);
    },
  );

  test(
    'web: failed create + native unknown_window does not poison retry',
    () async {
      const channel = MethodChannel('orion/web');
      var creates = 0;
      messenger.setMockMethodCallHandler(channel, (m) async {
        if (m.method == 'create') {
          creates++;
          if (creates == 1) {
            throw PlatformException(code: 'web', message: 'constructor failed');
          }
          return {'textureId': 22};
        }
        if (m.method == 'destroy' && creates == 1) {
          throw PlatformException(code: 'unknown_window');
        }
        return null;
      });
      final wm = WindowManagerImpl(
        input: InputHub(),
        currentGaze: () => (0.0, 0.0),
      );
      const spec = WindowSpec(id: 'same', title: 'Same', kind: WindowKind.web);
      expect((await wm.open(spec)).ready, isFalse);
      await wm.close('same');
      expect((await wm.open(spec)).textureId, 22);
      expect(creates, 2);
      await wm.close('same');
      wm.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    },
  );
  test('widget: reentrant close on open notification does not throw', () async {
    final wm = WindowManagerImpl(
      input: InputHub(),
      currentGaze: () => (0.0, 0.0),
    );
    const spec = WindowSpec(id: 'same', title: 'Same', kind: WindowKind.widget);
    var closeIssued = false;
    wm.addListener(() {
      if (!closeIssued && wm.byId(spec.id) != null) {
        closeIssued = true;
        unawaited(wm.close(spec.id));
      }
    });
    final result = await wm.open(spec);
    expect(result.id, 'same');
    expect(wm.byId('same'), isNull);
    wm.dispose();
    await expectLater(wm.open(spec), throwsStateError);
  });
  test(
    'web: disposing during pending create cannot publish and destroys resource',
    () async {
      const channel = MethodChannel('orion/web');
      final c = Completer<Map<String, Object?>>();
      final destroyed = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (m) async {
        if (m.method == 'create') return c.future;
        if (m.method == 'destroy' && !destroyed.isCompleted) {
          destroyed.complete();
        }
        return null;
      });
      final wm = WindowManagerImpl(
        input: InputHub(),
        currentGaze: () => (0.0, 0.0),
      );
      final opening = wm.open(
        const WindowSpec(id: 'same', title: 'Same', kind: WindowKind.web),
      );
      await turn();
      wm.dispose();
      c.complete({'textureId': 11});
      final result = await opening;
      expect(result.ready, isFalse);
      await destroyed.future;
      await turn();
      messenger.setMockMethodCallHandler(channel, null);
    },
  );
  for (final kind in [WindowKind.web, WindowKind.native]) {
    test(
      '$kind: close + reopen serializes the old resource, never applies old texture',
      () async {
        final channel = MethodChannel(
          kind == WindowKind.web ? 'orion/web' : 'orion/shizuku',
        );
        final createName = kind == WindowKind.web ? 'create' : 'createWindow';
        final destroyName = kind == WindowKind.web
            ? 'destroy'
            : 'destroyWindow';
        final calls = <String>[];
        final creates = <Completer<Map<String, Object?>>>[];
        final destroys = <Completer<void>>[];
        messenger.setMockMethodCallHandler(channel, (c) async {
          if (c.method == createName) {
            calls.add('create');
            final f = Completer<Map<String, Object?>>();
            creates.add(f);
            return f.future;
          }
          if (c.method == destroyName) {
            calls.add('destroy');
            final f = Completer<void>();
            destroys.add(f);
            await f.future;
            return null;
          }
          return null;
        });
        final wm = WindowManagerImpl(
          input: InputHub(),
          currentGaze: () => (0.0, 0.0),
        );
        final spec = WindowSpec(id: 'same', title: 'Same', kind: kind);
        final a = wm.open(spec);
        await turn();
        final closing = wm.close('same');
        expect(wm.byId('same'), isNull);
        final b = wm.open(spec);
        await turn();
        final initial = List<String>.of(calls);
        creates.first.complete({'textureId': 11});
        await turn();
        final afterOld = wm.byId('same')?.textureId;
        final during = List<String>.of(calls);
        expect(destroys, isNotEmpty);
        destroys.first.complete();
        await closing;
        await turn();
        expect(creates.length, 2);
        creates[1].complete({'textureId': 22});
        final newState = await b;
        await a;
        expect(initial, [
          'create',
        ], reason: 'physical destroy/create must wait for old create');
        expect(during, ['create', 'destroy']);
        expect(
          afterOld,
          isNull,
          reason: 'old result must not publish into reopened window',
        );
        expect(calls, ['create', 'destroy', 'create']);
        expect(newState.textureId, 22);
        expect(wm.byId('same')!.textureId, 22);
        final finalClose = wm.close('same');
        await turn();
        destroys.last.complete();
        await finalClose;
        wm.dispose();
        messenger.setMockMethodCallHandler(channel, null);
      },
    );
    test(
      '$kind: closing during create completes without a stale result exception',
      () async {
        final channel = MethodChannel(
          kind == WindowKind.web ? 'orion/web' : 'orion/shizuku',
        );
        final createName = kind == WindowKind.web ? 'create' : 'createWindow';
        final c = Completer<Map<String, Object?>>();
        messenger.setMockMethodCallHandler(
          channel,
          (m) async => m.method == createName ? c.future : null,
        );
        final wm = WindowManagerImpl(
          input: InputHub(),
          currentGaze: () => (0.0, 0.0),
        );
        Object? error;
        final a = wm
            .open(WindowSpec(id: 'same', title: 'Same', kind: kind))
            .then<void>(
              (_) {},
              onError: (Object e, StackTrace s) {
                error = e;
              },
            );
        await turn();
        final closing = wm.close('same');
        c.complete({'textureId': 11});
        await Future.wait([a, closing]);
        expect(error, isNull);
        expect(wm.byId('same'), isNull);
        wm.dispose();
        messenger.setMockMethodCallHandler(channel, null);
      },
    );
  }
}
