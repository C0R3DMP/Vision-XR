import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/geometry_transaction.dart';

const t0 = 10000000000;

GeometryReceipt receipt(GeometryTag tag, int ordinal, int now, {
  int? capture, int? pose, bool swap = true, bool validPose = true,
  bool camera = true, bool ui = true,
}) => (
  tag: tag, latchOrdinal: ordinal, captureNs: capture ?? now - 20000000,
  uiPoseNs: pose ?? now - 10000000, swapSucceeded: swap, poseValid: validPose,
  cameraVisible: camera, worldUiVisible: ui,
);

GeometryTransaction owner({int max = GeometryTransaction.wireMaxGeneration}) {
  final g = GeometryTransaction(maxGeneration: max);
  expect(g.attachOwner(7, 11, 1), isTrue);
  return g;
}

void main() {
  test('new generation requires matching prepare and actual good swap', () {
    final g = owner();
    final a = g.propose(GeometryMode.cameraFrustum, t0)!;
    expect(g.permitsInput(a, t0), isFalse);
    expect(g.presented(receipt(a, 1, t0), t0), isFalse);
    final wrong = (session: a.session, generation: a.generation,
      cameraEpoch: a.cameraEpoch, cameraRevision: a.cameraRevision,
      mode: GeometryMode.natural);
    expect(g.acknowledgePrepared(wrong, t0), isFalse);
    expect(g.acknowledgePrepared(a, t0), isTrue);
    expect(g.acknowledgePrepared(a, t0), isFalse);
    for (final r in [receipt(wrong, 1, t0), receipt(a, 1, t0, swap: false),
      receipt(a, 1, t0, validPose: false), receipt(a, 1, t0, camera: false),
      receipt(a, 1, t0, ui: false)]) {
      expect(g.presented(r, t0), isFalse);
      expect(g.permitsInput(a, t0), isFalse);
    }
    final ok = receipt(a, 1, t0);
    expect(g.presented(ok, t0), isTrue);
    expect(g.committed, a);
    expect(g.pending, isNull);
    expect(g.permitsInput(a, t0), isTrue);
    expect(g.presented(ok, t0), isFalse);
    expect(g.presented(receipt(a, 2, t0, capture: ok.captureNs - 1), t0), isFalse);
    expect(g.presented(receipt(a, 2, t0, capture: ok.captureNs), t0), isTrue);
  });

  test('strict frame time validity and monotonic local clock', () {
    final g = owner();
    final a = g.propose(GeometryMode.cameraFrustum, t0)!;
    expect(g.acknowledgePrepared(a, t0 - 1), isFalse);
    expect(g.acknowledgePrepared(a, t0), isTrue);
    for (final r in [receipt(a, 1, t0, capture: 0),
      receipt(a, 1, t0, capture: t0 + 1),
      receipt(a, 1, t0, capture: t0 - GeometryTransaction.liveNs - 1),
      receipt(a, 1, t0, pose: 0), receipt(a, 1, t0, pose: t0 + 501),
      receipt(a, 1, t0, pose: t0 - GeometryTransaction.uiLiveNs - 1),
      receipt(a, 0, t0)]) {
      expect(g.presented(r, t0), isFalse);
    }
    expect(g.presented(receipt(a, 1, t0, capture: t0, pose: t0 + 500), t0), isTrue);
    expect(g.permitsInput(a, t0 - 1), isFalse);
    expect(g.permitsInput(a, t0 + GeometryTransaction.liveNs), isTrue);
    expect(g.permitsInput(a, t0 + GeometryTransaction.liveNs + 1), isFalse);
    expect(g.presented(receipt(a, 2, t0), t0), isFalse);
    expect(g.propose(GeometryMode.natural, t0), isNull);
  });

  test('same camera rollback never accepts old generation', () {
    final g = owner();
    final a = g.propose(GeometryMode.cameraFrustum, t0)!;
    expect(g.acknowledgePrepared(a, t0), isTrue);
    expect(g.presented(receipt(a, 1, t0), t0), isTrue);
    final b = g.rollback(t0 + 1)!;
    expect(b.cameraEpoch, a.cameraEpoch);
    expect(b.generation, greaterThan(a.generation));
    expect(b.mode, GeometryMode.natural);
    expect(g.committed, isNull);
    expect(g.permitsInput(a, t0 + 1), isFalse);
    expect(g.acknowledgePrepared(a, t0 + 1), isFalse);
    expect(g.presented(receipt(a, 2, t0 + 1), t0 + 1), isFalse);
    expect(g.presented(receipt(b, 2, t0 + 1), t0 + 1), isFalse);
    expect(g.acknowledgePrepared(b, t0 + 1), isTrue);
    expect(g.presented(receipt(b, 2, t0 + 1), t0 + 1), isTrue);
    expect(g.permitsInput(b, t0 + 1), isTrue);
    expect(g.presented(receipt(a, 3, t0 + 2), t0 + 2), isFalse);
  });

  test('camera replacement and surface retirement invalidate receipts', () {
    final g = owner();
    final a = g.propose(GeometryMode.cameraFrustum, t0)!;
    expect(g.acknowledgePrepared(a, t0), isTrue);
    expect(g.presented(receipt(a, 1, t0), t0), isTrue);
    expect(g.replaceCamera(7, 10, 1), isFalse);
    expect(g.replaceCamera(7, 11, 1), isFalse);
    expect(g.replaceCamera(7, 11, 2), isTrue);
    expect(g.permitsInput(a, t0), isFalse);
    final b = g.rollback(t0)!;
    expect(b.cameraRevision, 2);
    expect(g.acknowledgePrepared(b, t0), isTrue);
    expect(g.presented(receipt(a, 2, t0), t0), isFalse);
    expect(g.presented(receipt(b, 1, t0), t0), isFalse);
    expect(g.presented(receipt(b, 2, t0), t0), isTrue);
    expect(g.loseOwner(6), isFalse);
    expect(g.loseOwner(7), isTrue);
    expect(g.attachOwner(7, 12, 1), isFalse);
    expect(g.attachOwner(8, 1, 1), isTrue);
    final c = g.rollback(t0)!;
    expect(c.generation, greaterThan(b.generation));
    expect(c.session, 8);
    expect(g.acknowledgePrepared(c, t0), isTrue);
    expect(g.presented(receipt(b, 3, t0), t0), isFalse);
    expect(g.presented(receipt(c, 1, t0), t0), isTrue);
  });

  test('timeout and abort freeze until newly presented rollback', () {
    final g = owner();
    final a = g.propose(GeometryMode.cameraFrustum, t0)!;
    final end = t0 + GeometryTransaction.startupNs;
    expect(g.acknowledgePrepared(a, end), isFalse);
    expect(g.presented(receipt(a, 1, end), end), isFalse);
    expect(g.expire(end - 1), isFalse);
    expect(g.expire(end), isTrue);
    expect(g.pending, isNull);
    expect(g.permitsInput(a, end), isFalse);
    final b = g.rollback(end)!;
    expect(g.acknowledgePrepared(b, end), isTrue);
    expect(g.presented(receipt(b, 1, end), end), isTrue);
    expect(g.expire(end + GeometryTransaction.watchdogNs), isTrue);
    expect(g.permitsInput(b, end + GeometryTransaction.watchdogNs), isFalse);
    final c = g.rollback(end + GeometryTransaction.watchdogNs)!;
    g.abort();
    expect(g.acknowledgePrepared(c, end + GeometryTransaction.watchdogNs), isFalse);
  });

  test('allocator lifetime and exhaustion fail closed', () {
    expect(() => GeometryTransaction(maxGeneration: 0), throwsRangeError);
    expect(() => GeometryTransaction(maxGeneration: GeometryTransaction.wireMaxGeneration + 1), throwsRangeError);
    final g = owner(max: 2);
    final a = g.rollback(t0)!;
    expect(g.acknowledgePrepared(a, t0), isTrue);
    expect(g.presented(receipt(a, 1, t0), t0), isTrue);
    final b = g.propose(GeometryMode.cameraFrustum, t0 + 1)!;
    expect(g.exhausted, isTrue);
    expect(g.acknowledgePrepared(b, t0 + 1), isTrue);
    expect(g.presented(receipt(b, 2, t0 + 1), t0 + 1), isTrue);
    expect(g.rollback(t0 + 2), isNull);
    expect(g.permitsInput(b, t0 + 2), isFalse);
    expect(g.loseOwner(7), isTrue);
    expect(g.attachOwner(8, 1, 1), isTrue);
    expect(g.rollback(t0 + 3), isNull);
  });
}
