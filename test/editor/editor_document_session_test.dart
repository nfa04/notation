import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/editor_document_session.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database db;
  late NoteRepository repo;
  late String noteId;

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    repo = NoteRepository(db);
    noteId = await repo.createNote(title: 'Initial');
  });

  tearDown(() async {
    await db.close();
  });

  test('commits a normal save and updates dbStamp', () async {
    final initial = await repo.noteTimes(noteId);
    final session = EditorDocumentSession(repository: repo, noteId: noteId, dbStamp: initial!.edited);
    final note = (await repo.loadNote(noteId))!..title = 'Updated';

    final result = await session.saveWithConflictResolution(
      note: note,
      conflictCopyTitle: (t) => '$t (conflict copy)',
    );
    expect(result.status, EditorSaveStatus.committed);
    expect(result.madeCopy, isFalse);
    expect(session.dbStamp, isNotNull);
    expect((await repo.loadNote(noteId))!.title, 'Updated');
  });

  test('hasExternalUpdate detects strictly newer timestamps', () {
    final t1 = DateTime.fromMillisecondsSinceEpoch(1000);
    final t2 = DateTime.fromMillisecondsSinceEpoch(2000);
    final session = EditorDocumentSession(repository: repo, noteId: noteId, dbStamp: t1);
    expect(session.hasExternalUpdate(null), isFalse);
    expect(session.hasExternalUpdate(t1), isFalse);
    expect(session.hasExternalUpdate(t2), isTrue);
  });

  test('creates a conflict copy when remote content differs', () async {
    final initial = await repo.noteTimes(noteId);
    final session = EditorDocumentSession(repository: repo, noteId: noteId, dbStamp: initial!.edited);

    // Simulate external write advancing updated_at.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final remote = (await repo.loadNote(noteId))!..documentText = 'Remote text';
    await repo.saveNote(remote);

    final local = NoteData(id: noteId, title: 'Initial', documentText: 'Local text');
    final result = await session.saveWithConflictResolution(
      note: local,
      conflictCopyTitle: (t) => '$t (conflict copy)',
    );
    expect(result.status, EditorSaveStatus.committed);
    expect(result.madeCopy, isTrue);

    final all = await repo.listNotes();
    expect(all.length, 2);
    final copyMeta = all.firstWhere((n) => n.id != noteId);
    expect(copyMeta.title, contains('conflict copy'));
    expect((await repo.loadNote(copyMeta.id))!.documentText, 'Remote text');
    expect((await repo.loadNote(noteId))!.documentText, 'Local text');
  });

  test('skips creating a conflict copy when remote digests match local', () async {
    final initial = await repo.noteTimes(noteId);
    final session = EditorDocumentSession(repository: repo, noteId: noteId, dbStamp: initial!.edited);

    await Future<void>.delayed(const Duration(milliseconds: 5));
    final remote = (await repo.loadNote(noteId))!..documentText = 'Same text';
    await repo.saveNote(remote);

    final local = NoteData(id: noteId, title: 'Initial', documentText: 'Same text');
    final result = await session.saveWithConflictResolution(
      note: local,
      conflictCopyTitle: (t) => '$t (conflict copy)',
    );
    expect(result.status, EditorSaveStatus.committed);
    expect(result.madeCopy, isFalse);
    expect((await repo.listNotes()).length, 1);
  });

  test('reports deleted when note was removed externally before save', () async {
    final initial = await repo.noteTimes(noteId);
    final session = EditorDocumentSession(repository: repo, noteId: noteId, dbStamp: initial!.edited);
    await db.delete('notes', where: 'id = ?', whereArgs: [noteId]);

    final local = NoteData(id: noteId, title: 'Initial', documentText: 'Local');
    final result = await session.saveWithConflictResolution(
      note: local,
      conflictCopyTitle: (t) => '$t (conflict copy)',
    );
    expect(result.status, EditorSaveStatus.deleted);
  });

  test('reports secondConflict when a write occurs between conflict read and retry', () async {
    final stub = _SecondConflictRepo(db);
    final id = await stub.createNote(title: 'Note');
    final t0 = await stub.noteTimes(id);
    final session = EditorDocumentSession(repository: stub, noteId: id, dbStamp: t0!.edited);
    stub.fireConflicts = 2;

    final result = await session.saveWithConflictResolution(
      note: NoteData(id: id, title: 'Note', documentText: 'Local'),
      conflictCopyTitle: (t) => '$t (copy)',
    );
    expect(result.status, EditorSaveStatus.secondConflict);
    expect(session.dbStamp, isNotNull);
  });
}

class _SecondConflictRepo extends NoteRepository {
  int fireConflicts = 0;

  _SecondConflictRepo(super.db);

  @override
  Future<void> saveNote(
    NoteData n, {
    int? expectedUpdatedAt,
    void Function()? onConflict,
  }) async {
    if (fireConflicts > 0 && expectedUpdatedAt != null) {
      fireConflicts--;
      onConflict?.call();
      return;
    }
    await super.saveNote(n, expectedUpdatedAt: expectedUpdatedAt, onConflict: onConflict);
  }
}
