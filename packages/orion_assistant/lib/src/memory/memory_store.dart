/// One remembered note.
class MemoryNote {
  const MemoryNote({required this.id, required this.text, required this.createdAt});
  final int id;
  final String text;
  final DateTime createdAt;
}

/// The small long-term memory: notes the assistant saved with `remember`,
/// plus the last few exchanges for continuity inside a session.
abstract class MemoryStore {
  Future<void> open();
  Future<MemoryNote> remember(String text);
  Future<List<MemoryNote>> notes({int limit = 20});
  Future<void> forget(int id);
  Future<void> close();
}

/// In-memory store for tests and the desktop harness.
class InMemoryStore implements MemoryStore {
  final List<MemoryNote> _notes = <MemoryNote>[];
  int _next = 1;

  @override
  Future<void> open() async {}

  @override
  Future<MemoryNote> remember(String text) async {
    final n = MemoryNote(id: _next++, text: text, createdAt: DateTime.now());
    _notes.add(n);
    return n;
  }

  @override
  Future<List<MemoryNote>> notes({int limit = 20}) async =>
      _notes.reversed.take(limit).toList().reversed.toList();

  @override
  Future<void> forget(int id) async => _notes.removeWhere((n) => n.id == id);

  @override
  Future<void> close() async {}
}
