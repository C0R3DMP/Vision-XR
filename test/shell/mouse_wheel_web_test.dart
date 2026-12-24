import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

void main() {
  testWidgets('wheel uses live web generic motion exactly once, never a swipe', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const web = MethodChannel('orion/web');
    const shizuku = MethodChannel('orion/shizuku');
    final calls = <MethodCall>[];
    final nativeCalls = <MethodCall>[];
    messenger.setMockMethodCallHandler(web, (call) async {
      calls.add(call);
      if (call.method == 'create') return {'textureId': 7};
      if (call.method == 'mouseWheel') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(shizuku, (call) async {
      nativeCalls.add(call);
      if (call.method == 'createWindow') return {'textureId': 8};
      return null;
    });
    final hub = InputHub();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0.0, 0.0));
    final registry = RegionRegistry();
    final interaction = WindowInteraction(windows: wm, hub: hub,
      scene: () => throw StateError('No scene needed for wheel input'));
    try {
      await wm.open(const WindowSpec(id: 'page', title: 'Page', kind: WindowKind.web));
      const inner = ValueKey('wheel-target');
      Future<void> display(String id) async {
        await tester.pumpWidget(MaterialApp(home: Center(
          child: WindowRegionScope(windowId: id, registry: registry, record: false,
            handler: interaction,
            child: WindowRegion(kind: WindowRegionKind.content,
              child: SizedBox(width: 200, height: 200, child: Center(
                child: WindowRegion(kind: WindowRegionKind.content,
                  child: const SizedBox(key: inner, width: 100, height: 100,
                    child: ColoredBox(color: Colors.blue)))))),
          ),
        )));
      }
      await display('page');
      final pos = tester.getTopLeft(find.byKey(inner)) + const Offset(25, 75);
      void wheel() {
        GestureBinding.instance.handlePointerEvent(PointerScrollEvent(
          kind: PointerDeviceKind.mouse, device: 7, position: pos,
          scrollDelta: const Offset(-20, 40)));
      }
      wheel();
      wheel();
      wheel();
      await tester.pump();
      final events = calls.where((c) => c.method == 'mouseWheel').toList();
      expect(events.length, 3, reason: 'one per wheel event, not nested duplicate');
      final first = events.first.arguments as Map;
      expect(first['id'], 'page');
      expect(first['generation'], isA<int>());
      expect(first['x'] as num, closeTo(0.25, 0.0001));
      expect(first['y'] as num, closeTo(0.75, 0.0001));
      expect(first['dx'], -20.0);
      expect(first['dy'], 40.0);
      expect(calls.where((c) => c.method == 'swipe' || c.method == 'touch'), isEmpty);
      await wm.close('page');
      wheel();
      await tester.pump();
      expect(calls.where((c) => c.method == 'mouseWheel').length, 3,
        reason: 'stale frame cannot deliver wheel to closed window');

      // Explicitly no swipe fallback for an external native window.
      await wm.open(const WindowSpec(id: 'native', title: 'Native', kind: WindowKind.native));
      await display('native');
      wheel();
      await tester.pump();
      expect(nativeCalls.where((c) => c.method == 'input'), isEmpty);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      wm.dispose();
      hub.dispose();
      messenger.setMockMethodCallHandler(web, null);
      messenger.setMockMethodCallHandler(shizuku, null);
    }
  });
}
