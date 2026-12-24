import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/perf_governor.dart';
import 'package:orion_vision/core/hand_tunables.dart';
class _Hints extends PerfHintsPort {
  @override
  Future<Map<String, dynamic>> configure({required bool adpf, required bool sustained}) async => {};
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const hands = MethodChannel('orion/hands/control');
  const shell = MethodChannel('orion/shell');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  test('effective step three disables segmentation', () async {
    final segments = <Object?>[];
    messenger.setMockMethodCallHandler(hands, (call) async {
      if (call.method == 'configure') segments.add((call.arguments as Map)['segment']);
      return <String, Object>{};
    });
    messenger.setMockMethodCallHandler(shell, (_) async => 60.0);
    final t = HandTunables()..occlusion = true..occlusionSegment = true;
    final p = PerfGovernor(t, hints: _Hints());
    addTearDown(() { p.dispose(); messenger.setMockMethodCallHandler(hands, null); messenger.setMockMethodCallHandler(shell, null); });
    for (final step in [2, 3, 2]) { p.step = step; await p.apply(); }
    expect(segments, [true, false, true]);
  });
}
