import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/native_compositor.dart';
import 'package:orion_vision/app/perf_governor.dart';
import 'package:orion_vision/core/hand_tunables.dart';

class _Hints extends PerfHintsPort {
  @override
  Future<Map<String, dynamic>> configure({
    required bool adpf,
    required bool sustained,
  }) async => {};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const hands = MethodChannel('orion/hands/control');
  const shell = MethodChannel('orion/shell');
  const native = MethodChannel('test/thermal_occlusion');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('step 2 -> 3 -> 2 sends both masks off/on without changing cadence', () async {
    final handCalls = <Map<Object?, Object?>>[];
    final nativeCalls = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(hands, (call) async {
      if (call.method == 'configure') {
        handCalls.add(Map<Object?, Object?>.of(call.arguments as Map));
      }
      return <String, Object>{};
    });
    messenger.setMockMethodCallHandler(shell, (call) async => 60.0);
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'handMask') {
        nativeCalls.add(Map<Object?, Object?>.of(call.arguments as Map));
      }
      return null;
    });
    final t = HandTunables()
      ..occlusion = true
      ..occlusionSegment = true
      ..ncOcclusion = true
      ..handsMaxHz = 20;
    final p = PerfGovernor(t, hints: _Hints());
    final nc = NativeCompositorClient(channel: native)
      ..active = true
      ..nativeCamera = true
      ..stats = {'hand_mask': 'on'}; // intentionally stale during shutdown
    addTearDown(() {
      p.dispose();
      nc.dispose();
      native.setMethodCallHandler(null);
      for (final ch in [hands, shell, native]) {
        messenger.setMockMethodCallHandler(ch, null);
      }
    });

    for (final step in [2, 3, 2]) {
      p.step = step;
      await p.apply();
      await nc.handMask(p.nativeOcclusionConfig());
      // Repeated builds at an unchanged step should not resend the mask.
      await nc.handMask(p.nativeOcclusionConfig());
      expect(p.nativeOwnsPointer(nativeCamera: true, maskRunning: nc.handsInFront), step < 3);
      expect(p.nativeOwnsPointer(nativeCamera: true, maskRunning: false), isFalse);
      expect(p.nativeOwnsPointer(nativeCamera: false, maskRunning: true), isFalse);
      expect(p.handsMaxHz, 20);
    }
    expect(handCalls.map((c) => c['segment']), [true, false, true]);
    expect(handCalls.map((c) => c['maxHz']), [20, 20, 20]);
    expect(nativeCalls.map((c) => c['enabled']), [true, false, true]);
    expect(t.occlusion, isTrue);
    expect(t.occlusionSegment, isTrue);
    expect(t.ncOcclusion, isTrue);

    t.ncOcclusion = false;
    await p.apply();
    await nc.handMask(p.nativeOcclusionConfig());
    expect(nativeCalls.last['enabled'], isFalse);
    expect(p.nativeOwnsPointer(nativeCamera: true, maskRunning: true), isFalse);
    expect(handCalls.length, 3); // native preference doesn't rebuild landmarks
    t.occlusion = false;
    await p.apply();
    await nc.handMask(p.nativeOcclusionConfig());
    expect(handCalls.last['segment'], isFalse);
    expect(nativeCalls.last['enabled'], isFalse);
    expect(p.nativeOwnsPointer(nativeCamera: true, maskRunning: true), isFalse);
  });
}
