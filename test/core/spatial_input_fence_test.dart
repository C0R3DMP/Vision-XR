import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/geometry_transaction.dart';
import 'package:orion_vision/core/spatial_input_fence.dart';

class Probe {
  int? now = 10000000000;
  GeometryTag? scene;
  final tx = GeometryTransaction();
  late final fence = SpatialInputFence(transaction: tx, nowNs: () => now, sceneTag: () => scene);

  Probe() {
    tx.attachOwner(1, 1, 1);
  }

  GeometryTag present({int ordinal = 1}) {
    final tag = tx.propose(GeometryMode.natural, now!)!;
    expect(tx.acknowledgePrepared(tag, now!), isTrue);
    expect(tx.presented((
      tag: tag, latchOrdinal: ordinal, captureNs: now!, uiPoseNs: now!,
      swapSucceeded: true, poseValid: true, cameraVisible: true, worldUiVisible: true,
    ), now!), isTrue);
    scene = tag;
    return tag;
  }

  void drain(SpatialInputLease lease) {
    expect(fence.acknowledgeFlutterDrain(lease), isTrue);
    expect(fence.acknowledgeWebDrain(lease), isTrue);
    expect(fence.acknowledgeExternalDrain(lease), isTrue);
  }

  void open(SpatialInputLease lease, GeometryTag tag) {
    expect(fence.acknowledgeWebThaw(lease, tag), isTrue);
    expect(fence.acknowledgeExternalThaw(lease, tag), isTrue);
    expect(fence.openExact(lease, tag), isTrue);
  }
}

void main() {
  test('legacy unchanged and leases are not transferable between runtimes', () {
    final a = Probe(), b = Probe();
    addTearDown(a.fence.dispose);
    addTearDown(b.fence.dispose);
    expect(a.fence.legacy, isTrue);
    expect(a.fence.permits(), isTrue);
    expect(b.fence.admits(a.fence.snapshot()), isFalse);
  });

  test('complete matching drain, actual receipt, scene and both thaw acks required', () {
    final p = Probe();
    addTearDown(p.fence.dispose);
    final legacy = p.fence.snapshot();
    final lease = p.fence.beginFreeze()!;
    final tag = p.present();
    expect(p.fence.admits(legacy), isFalse);
    expect(p.fence.acknowledgeWebThaw(lease, tag), isFalse);
    p.drain(lease);
    p.scene = null;
    expect(p.fence.acknowledgeWebThaw(lease, tag), isFalse);
    p.scene = tag;
    expect(p.fence.acknowledgeWebThaw(lease, tag), isTrue);
    expect(p.fence.openExact(lease, tag), isFalse);
    expect(p.fence.acknowledgeExternalThaw(lease, tag), isTrue);
    expect(p.fence.openExact(lease, tag), isTrue);
    expect(p.fence.admits(lease), isTrue);
    expect(p.fence.admits(legacy), isFalse);
  });

  test('superseded freeze and stale callbacks cannot reopen new lease', () {
    final p = Probe();
    addTearDown(p.fence.dispose);
    final old = p.fence.beginFreeze()!;
    p.drain(old);
    final a = p.present();
    expect(p.fence.acknowledgeWebThaw(old, a), isTrue);
    final next = p.fence.beginFreeze()!;
    expect(p.fence.acknowledgeExternalThaw(old, a), isFalse);
    expect(p.fence.acknowledgeFlutterDrain(old), isFalse);
    p.drain(next);
    final b = p.present(ordinal: 2);
    p.open(next, b);
    expect(p.fence.admits(old), isFalse);
    expect(p.fence.admits(next), isTrue);
    p.fence.invalidateTagged();
    expect(p.fence.admits(next), isFalse);
  });

  test('clock regression, loss and partial stale thaw require a fresh freeze', () {
    final p = Probe();
    addTearDown(p.fence.dispose);
    final lease = p.fence.beginFreeze()!;
    p.drain(lease);
    final tag = p.present();
    expect(p.fence.acknowledgeWebThaw(lease, tag), isTrue);
    p.now = null;
    expect(p.fence.acknowledgeExternalThaw(lease, tag), isFalse);
    expect(p.fence.lease, isNot(same(lease)));
    p.now = 9999999999;
    expect(p.fence.openExact(lease, tag), isFalse);
    expect(p.fence.permits(), isFalse);
  });

  testWidgets('watchdog reevaluates refresh then closes at earliest freshness boundary', (tester) async {
    final p = Probe();
    addTearDown(p.fence.dispose);
    final lease = p.fence.beginFreeze()!;
    p.drain(lease);
    final tag = p.present();
    p.open(lease, tag);
    p.now = p.now! + 300000000;
    await tester.pump(const Duration(milliseconds: 300));
    expect(p.tx.presented((
      tag: tag, latchOrdinal: 2, captureNs: p.now!, uiPoseNs: p.now!,
      swapSucceeded: true, poseValid: true, cameraVisible: true, worldUiVisible: true,
    ), p.now!), isTrue);
    p.now = p.now! + 51000000;
    await tester.pump(const Duration(milliseconds: 51));
    expect(p.fence.admits(lease), isTrue);
    p.now = p.now! + 300000000;
    await tester.pump(const Duration(milliseconds: 300));
    expect(p.fence.closed, isTrue);
    expect(p.fence.admits(lease), isFalse);
  });
}
