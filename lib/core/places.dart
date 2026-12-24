import 'dart:async';
import 'dart:math' as math;

import 'package:sqflite/sqflite.dart' as sql;
import 'package:vector_math/vector_math_64.dart' show Matrix3, Quaternion, Vector3;

import 'spatial.dart';

/// Where each placed window is, on the phone:
/// an indexed SQLite database, `places.db` in the app's files dir.
///
/// * `ov_rooms`: one row per room frame (`room_id`, the room's origin as a
///   pose in the ARCore session that made it: `ox oy oz` and `oqx oqy oqz
///   oqw`, `created_at`). This build makes one room per ARCore session.
/// * `ov_places`: one row per window and room (`room_id`, `window_id`,
///   `mode`, the window's centre `x y z` in the room frame, its rotation
///   `qx qy qz qw`, `arcore_anchor_id` (empty: no ARCore anchor yet),
///   `placed_at`, `updated_at`), indexed on the window id and keyed on the
///   room and the window.
///
/// Written when a window is placed, moved (after the move settles), changes
/// mode or closes; never per frame (the per-frame distance stays in memory).
///
/// Across app restarts ARCore's origin is new, so a stored room is only
/// usable once it is found again in the new session: [RoomFrame.resolve] is
/// that hook. It returns null in this build (no relocalisation yet; Cloud
/// Anchors are not used, everything stays on the phone). A local
/// relocalisation (keyframe features with their 3D points saved here,
/// matched with PnP on restart, an Augmented Image marker as the fallback)
/// plugs in there without a schema change.
abstract class PlaceDb {
  Future<void> open();
  Future<void> putRoom(RoomFrame room);
  Future<void> putPlace(Place p);
  Future<void> deletePlace(String roomId, String windowId);
  Future<List<Place>> placesIn(String roomId);
  Future<List<RoomFrame>> rooms();
  Future<void> close();
}

/// A room frame: the frame placed windows are stored in, with its origin in
/// the ARCore session that made it.
class RoomFrame {
  RoomFrame({required this.id, required this.origin, required this.createdAtMs});

  final String id;

  /// The room's origin in the ARCore session's coordinates (ARCore's own
  /// axes, z flipped as the app's world is): the app world's origin then.
  final RigidFrame origin;
  final int createdAtMs;

  /// Finds a stored room in the running ARCore session (relocalisation) and
  /// returns it with its origin in this session's terms, or null when it
  /// cannot be found. This build has no relocalisation, so null always; the
  /// local one (keyframes and PnP, a marker as the fallback) goes here.
  static Future<RoomFrame?> resolve(PlaceDb db, RoomFrame stored) async => null;

  Map<String, Object?> toRow() {
    final q = Quaternion.fromRotation(origin.rotation);
    final t = origin.translation;
    return {
      'room_id': id,
      'ox': t.x,
      'oy': t.y,
      'oz': t.z,
      'oqx': q.x,
      'oqy': q.y,
      'oqz': q.z,
      'oqw': q.w,
      'created_at': createdAtMs,
    };
  }

  static RoomFrame fromRow(Map<String, Object?> r) {
    double d(String k) => (r[k] as num?)?.toDouble() ?? 0;
    final q = Quaternion(d('oqx'), d('oqy'), d('oqz'), d('oqw'));
    return RoomFrame(
      id: r['room_id'] as String,
      origin: RigidFrame(q.asRotationMatrix(), Vector3(d('ox'), d('oy'), d('oz'))),
      createdAtMs: (r['created_at'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One placed window in a room frame.
class Place {
  Place({
    required this.roomId,
    required this.windowId,
    required this.mode,
    required this.centre,
    required this.rotation,
    this.anchorId = '',
    required this.placedAtMs,
    required this.updatedAtMs,
  });

  final String roomId;
  final String windowId;
  final AnchorMode mode;
  final Vector3 centre;
  final Quaternion rotation;
  final String anchorId;
  final int placedAtMs;
  final int updatedAtMs;

  Map<String, Object?> toRow() => {
        'room_id': roomId,
        'window_id': windowId,
        'mode': mode.name,
        'x': centre.x,
        'y': centre.y,
        'z': centre.z,
        'qx': rotation.x,
        'qy': rotation.y,
        'qz': rotation.z,
        'qw': rotation.w,
        'arcore_anchor_id': anchorId,
        'placed_at': placedAtMs,
        'updated_at': updatedAtMs,
      };

  static Place fromRow(Map<String, Object?> r) {
    double d(String k) => (r[k] as num?)?.toDouble() ?? 0;
    return Place(
      roomId: r['room_id'] as String,
      windowId: r['window_id'] as String,
      mode: AnchorMode.parse('${r['mode']}') ?? AnchorMode.world,
      centre: Vector3(d('x'), d('y'), d('z')),
      rotation: Quaternion(d('qx'), d('qy'), d('qz'), d('qw')),
      anchorId: r['arcore_anchor_id'] as String? ?? '',
      placedAtMs: (r['placed_at'] as num?)?.toInt() ?? 0,
      updatedAtMs: (r['updated_at'] as num?)?.toInt() ?? 0,
    );
  }
}

/// The schema, one statement each.
const List<String> kPlacesSchema = [
  'CREATE TABLE IF NOT EXISTS ov_rooms (room_id TEXT PRIMARY KEY, ox REAL, oy REAL, oz REAL, '
      'oqx REAL, oqy REAL, oqz REAL, oqw REAL, created_at INTEGER NOT NULL)',
  'CREATE TABLE IF NOT EXISTS ov_places (room_id TEXT NOT NULL REFERENCES ov_rooms(room_id), window_id TEXT NOT NULL, '
      'mode TEXT NOT NULL, x REAL, y REAL, z REAL, qx REAL, qy REAL, qz REAL, qw REAL, arcore_anchor_id TEXT, '
      'placed_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY (room_id, window_id))',
  'CREATE INDEX IF NOT EXISTS ov_places_window ON ov_places (window_id)',
];

/// The phone's database (sqflite).
class SqflitePlaceDb implements PlaceDb {
  SqflitePlaceDb(this.path);

  final String path;
  sql.Database? _db;

  @override
  Future<void> open() async {
    _db ??= await sql.openDatabase(path, version: 1, onCreate: (db, _) async {
      for (final s in kPlacesSchema) {
        await db.execute(s);
      }
    });
  }

  sql.Database get _d => _db ?? (throw StateError('places database not open'));

  @override
  Future<void> putRoom(RoomFrame room) => _d.insert('ov_rooms', room.toRow(), conflictAlgorithm: sql.ConflictAlgorithm.replace);

  @override
  Future<void> putPlace(Place p) => _d.insert('ov_places', p.toRow(), conflictAlgorithm: sql.ConflictAlgorithm.replace);

  @override
  Future<void> deletePlace(String roomId, String windowId) =>
      _d.delete('ov_places', where: 'room_id = ? AND window_id = ?', whereArgs: [roomId, windowId]);

  @override
  Future<List<Place>> placesIn(String roomId) async =>
      [for (final r in await _d.query('ov_places', where: 'room_id = ?', whereArgs: [roomId])) Place.fromRow(r)];

  @override
  Future<List<RoomFrame>> rooms() async => [for (final r in await _d.query('ov_rooms', orderBy: 'created_at DESC')) RoomFrame.fromRow(r)];

  @override
  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}

/// In memory, for tests and when the database cannot open.
class MemoryPlaceDb implements PlaceDb {
  final Map<String, RoomFrame> roomsById = {};
  final Map<String, Place> placesByKey = {};

  @override
  Future<void> open() async {}

  @override
  Future<void> putRoom(RoomFrame room) async => roomsById[room.id] = room;

  @override
  Future<void> putPlace(Place p) async => placesByKey['${p.roomId}/${p.windowId}'] = p;

  @override
  Future<void> deletePlace(String roomId, String windowId) async => placesByKey.remove('$roomId/$windowId');

  @override
  Future<List<Place>> placesIn(String roomId) async => [for (final p in placesByKey.values) if (p.roomId == roomId) p];

  @override
  Future<List<RoomFrame>> rooms() async => roomsById.values.toList();

  @override
  Future<void> close() async {}
}

/// A window's place in the world: its centre and its rotation as a standard
/// (Hamilton, x y z w) quaternion: the window's +z (its back) along the
/// direction it was placed in from the anchor frame's origin, its x level,
/// its y up, then the anchor frame's own rotation.
({Vector3 centre, Quaternion rotation}) windowWorldPose(RigidFrame frame, double yaw, double pitch, double distanceM) {
  // The window's axes in its anchor frame: its back (+z) along the
  // placement direction, its x level (right), its y up.
  final back = Vector3(math.sin(yaw) * math.cos(pitch), math.sin(pitch), math.cos(yaw) * math.cos(pitch));
  final right = Vector3(0, 1, 0).cross(back)..normalize();
  final up = back.cross(right)..normalize();
  final centre = frame.apply(back * distanceM);
  final local = Quaternion.fromRotation(Matrix3.columns(right, up, back));
  final rot = Quaternion.fromRotation(frame.rotation) * local;
  return (centre: centre, rotation: rot..normalize());
}

/// Keeps `ov_places` in step with the windows: a write per placement, per
/// settled move (500 ms without a move event), per mode change and per close.
class PlaceStore {
  PlaceStore(this.db, {required this.poseOf, this.settleMs = 500, int Function()? nowMs})
      : _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  PlaceDb db;

  /// The window's world pose now (null when it is gone) and its mode.
  final ({Vector3 centre, Quaternion rotation, AnchorMode mode})? Function(String windowId) poseOf;
  final int settleMs;
  final int Function() _now;
  RoomFrame? room;
  final Map<String, Timer> _pending = {};
  final Map<String, int> _placedAt = {};
  int writes = 0;
  int errors = 0;
  String? lastError;

  /// Starts a room for this ARCore session: [origin] is the app world's
  /// origin in ARCore's coordinates.
  /// [openIds]: the windows already open, written into the new room.
  Future<RoomFrame> startRoom(RigidFrame origin, {List<String> openIds = const []}) async {
    final now = _now();
    final r = RoomFrame(id: 'room-$now-${math.Random().nextInt(1 << 30).toRadixString(36)}', origin: origin, createdAtMs: now);
    room = r;
    await _guard(() => db.putRoom(r));
    for (final id in openIds) {
      await _write(id);
    }
    return r;
  }

  void placed(String id) => unawaited(_write(id));

  /// A move event: written once the window has stopped moving.
  void moved(String id) {
    _pending[id]?.cancel();
    _pending[id] = Timer(Duration(milliseconds: settleMs), () {
      _pending.remove(id);
      unawaited(_write(id));
    });
  }

  void closed(String id) {
    _pending.remove(id)?.cancel();
    _placedAt.remove(id);
    final r = room;
    if (r != null) unawaited(_guard(() => db.deletePlace(r.id, id)));
  }

  Future<void> _write(String id) async {
    final r = room;
    final p = poseOf(id);
    if (r == null || p == null) return;
    final now = _now();
    final placedAt = _placedAt.putIfAbsent(id, () => now);
    // Into the room frame (the app world's origin is the room's in this
    // build, so this is the identity until a relocalised room is in use).
    await _guard(() => db.putPlace(Place(
          roomId: r.id,
          windowId: id,
          mode: p.mode,
          centre: p.centre,
          rotation: p.rotation,
          placedAtMs: placedAt,
          updatedAtMs: now,
        )));
    writes++;
  }

  Future<void> _guard(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      errors++;
      lastError = '$e';
    }
  }

  void dispose() {
    for (final t in _pending.values) {
      t.cancel();
    }
    _pending.clear();
  }
}

/// The rotation of a [RigidFrame] as a quaternion (for logs and rows).
Quaternion quaternionOf(Matrix3 r) => Quaternion.fromRotation(r);
