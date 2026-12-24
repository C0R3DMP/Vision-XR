import 'package:sqflite/sqflite.dart';

import 'memory_store.dart';

/// Notes in a local sqlite database (`orion_memory.db` in the app's
/// databases dir). Nothing else is stored: no transcripts, no screenshots.
class SqliteMemoryStore implements MemoryStore {
  SqliteMemoryStore({this.fileName = 'orion_memory.db'});

  final String fileName;
  Database? _db;

  @override
  Future<void> open() async {
    if (_db != null) return;
    final dir = await getDatabasesPath();
    _db = await openDatabase(
      '$dir/$fileName',
      version: 1,
      onCreate: (db, v) => db.execute(
        'CREATE TABLE notes (id INTEGER PRIMARY KEY AUTOINCREMENT, text TEXT NOT NULL, created_at INTEGER NOT NULL)',
      ),
    );
  }

  @override
  Future<MemoryNote> remember(String text) async {
    final db = _db!;
    final now = DateTime.now();
    final id = await db.insert('notes', <String, Object?>{'text': text, 'created_at': now.millisecondsSinceEpoch});
    return MemoryNote(id: id, text: text, createdAt: now);
  }

  @override
  Future<List<MemoryNote>> notes({int limit = 20}) async {
    final rows = await _db!.query('notes', orderBy: 'id DESC', limit: limit);
    return rows.reversed
        .map((r) => MemoryNote(
              id: r['id'] as int,
              text: r['text'] as String,
              createdAt: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
            ))
        .toList();
  }

  @override
  Future<void> forget(int id) => _db!.delete('notes', where: 'id = ?', whereArgs: <Object?>[id]);

  @override
  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}
