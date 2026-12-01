import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/repo_changes.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository notes;
  late TaskRepository tasks;
  late TagRepository tags;
  late List<RepoChange> seen;
  late StreamSubscription<RepoChange> sub;

  setUp(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('tasks');
    notes = NoteRepository(db);
    tasks = TaskRepository(db);
    tags = TagRepository(db);
    seen = [];
    sub = RepoChanges.shared.stream.listen(seen.add);
  });
  tearDown(() => sub.cancel());

  /// Runs [write] and gives what was announced during it.
  Future<List<RepoChange>> during(Future<void> Function() write) async {
    seen.clear();
    await write();
    return List.of(seen);
  }

  test('note writes announce their kind and id after the commit', () async {
    late String id;
    final made = await during(() async => id = await notes.createNote(title: 'a'));
    expect(made.single.kind, RepoKind.note);
    expect(made.single.ids, {id});
    expect((await during(() => notes.renameNote(id, 'b'))).single.kind, RepoKind.note);
    expect((await during(() => notes.setFavorite(id, true))).single.ids, {id});
    expect((await during(() => notes.trashNote(id))).single.ids, {id});
    expect((await during(() => notes.restoreNote(id))).single.ids, {id});
    expect((await during(() => notes.deleteNote(id))).single.ids, {id});
  });

  test('folder writes announce the folder kind; deleting one tells that its notes moved', () async {
    late String f;
    final made = await during(() async => f = await notes.createFolder('F'));
    expect(made.single.kind, RepoKind.folder);
    expect(made.single.ids, {f});
    expect((await during(() => notes.renameFolder(f, 'G'))).single.kind, RepoKind.folder);
    final deleted = await during(() => notes.deleteFolder(f));
    expect(deleted.map((c) => c.kind), [RepoKind.folder, RepoKind.note]);
  });

  test('task and tag writes announce their kinds', () async {
    late String t;
    expect((await during(() async => t = await tasks.createTask('x'))).single.kind, RepoKind.task);
    expect((await during(() => tasks.setDone(t, true))).map((c) => c.kind), contains(RepoKind.task));
    expect((await during(() => tasks.deleteTask(t))).single.kind, RepoKind.task);
    final n = await notes.createNote();
    expect((await during(() => tags.setTags(n, ['a']))).single.kind, RepoKind.tag);
  });
}
