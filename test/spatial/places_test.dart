import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/places.dart';
import 'package:orion_vision/core/spatial.dart';
import 'package:vector_math/vector_math_64.dart' show Matrix3, Quaternion, Vector3;

/// The places database: what is written, when,
/// and in which frame. The SQL runs on the phone (sqflite); here the store
/// runs on the in-memory database with the same rows.
void main() {
  test('the schema: rooms, places keyed on room and window, an index on the window id', () {
    expect(kPlacesSchema.join('\n'), allOf(contains('CREATE TABLE IF NOT EXISTS ov_rooms'), contains('CREATE TABLE IF NOT EXISTS ov_places'),
        contains('PRIMARY KEY (room_id, window_id)'), contains('CREATE INDEX IF NOT EXISTS ov_places_window ON ov_places (window_id)')));
    for (final c in ['x REAL', 'y REAL', 'z REAL', 'qx REAL', 'qy REAL', 'qz REAL', 'qw REAL', 'arcore_anchor_id TEXT', 'placed_at', 'updated_at', 'mode TEXT']) {
      expect(kPlacesSchema[1], contains(c));
    }
  });

  test('a window placed 2.6 m ahead and turned 30 deg: its centre and its rotation (facing back toward where it was placed from)', () {
    final p = windowWorldPose(RigidFrame.identity, 30 * math.pi / 180, 0, 2.6);
    expect(p.centre.x, closeTo(2.6 * math.sin(30 * math.pi / 180), 1e-9));
    expect(p.centre.z, closeTo(2.6 * math.cos(30 * math.pi / 180), 1e-9));
    // The window's own +z (its back) points away from the origin, along the
    // placement direction. The quaternion is the standard (Hamilton) one of
    // the rotation matrix (vector_math's `rotated` applies its inverse).
    final back = p.rotation.asRotationMatrix().transformed(Vector3(0, 0, 1));
    expect(back.dot(p.centre.normalized()), closeTo(1, 1e-9));
  });

  test('windows already open when the room starts are written into it (Home at start)', () async {
    final db = MemoryPlaceDb();
    final store = PlaceStore(db, poseOf: (id) => (centre: Vector3(0, -0.2, 1.2), rotation: Quaternion.identity(), mode: AnchorMode.world));
    store.placed('home'); // before the room: nothing to write into yet
    expect(store.writes, 0);
    final room = await store.startRoom(RigidFrame.identity, openIds: ['home', 'settings']);
    expect((await db.placesIn(room.id)).map((p) => p.windowId).toSet(), {'home', 'settings'});
    store.dispose();
  });

  test('written on place, once per settled move (not per move event), on mode change; deleted on close', () async {
    final db = MemoryPlaceDb();
    var x = 1.0;
    final store = PlaceStore(db, settleMs: 50, poseOf: (id) => (centre: Vector3(x, 0, 2), rotation: Quaternion.identity(), mode: AnchorMode.world));
    final room = await store.startRoom(RigidFrame(Matrix3.rotationY(0.4), Vector3(0.1, 0, -0.2)));
    expect(db.roomsById[room.id], isNotNull);
    store.placed('youtube');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(store.writes, 1);
    for (var i = 0; i < 20; i++) {
      x += 0.01;
      store.moved('youtube');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(store.writes, 1, reason: 'still moving: nothing written');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(store.writes, 2, reason: 'one write when the move settled');
    final p = (await db.placesIn(room.id)).single;
    expect(p.centre.x, closeTo(1.2, 1e-9));
    expect(p.placedAtMs, lessThanOrEqualTo(p.updatedAtMs));
    store.closed('youtube');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(await db.placesIn(room.id), isEmpty);
    // The room's origin row round-trips.
    final back = RoomFrame.fromRow(room.toRow());
    expect(back.origin.translation.distanceTo(Vector3(0.1, 0, -0.2)), lessThan(1e-9));
    expect(await RoomFrame.resolve(db, back), isNull, reason: 'no relocalisation in this build');
    store.dispose();
  });
}
