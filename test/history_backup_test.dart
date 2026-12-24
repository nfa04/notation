// A library backup holds the history of the notes, and restoring it brings every version, branch and tag back.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/export/library_backup.dart';

import 'support/history_fixture.dart';
import 'support/quick_seal.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Bench from, to;
  setUp(() async {
    from = await Bench.open();
    to = await Bench.open();
  });
  tearDown(() async {
    await from.close();
    await to.close();
  });

  LibraryBackup backup(Bench b) => LibraryBackup(b.notes, NoteFileService(b.notes, supportDirectory: () async => Directory(b.support)), history: b.history)..sealKdf = quickSealKdf;

  test('versions, branches, tags and the pictures only they have come back from a backup', () async {
    final id = await from.notes.createNote(title: 'Plan');
    final first = await from.commit(id, (n) {
      n.strokes = {0: [line('a', 10)]};
      n.images = {0: [from.image('p', [1, 2, 3])]};
    });
    await from.history.keep(first, 'handed in');
    await from.history.addTag(first, 'start');
    await from.commit(id, (n) => n.images = {});
    await from.history.createBranch(id, 'idea');
    await from.commit(id, (n) => n.strokes = {0: [line('a', 10), line('i', 40)]});

    final path = '${from.dir.path}/b.notationbackup';
    await backup(from).write(path);
    final summary = await backup(to).restore(path);
    expect(summary.warnings, isEmpty);

    Future<Set<String>> commits(Bench b) async => {for (final v in await b.history.list(id)) v.commit!};
    expect(await commits(to), await commits(from));
    expect(await to.history.activeBranch(id), 'idea');
    expect((await to.history.head(id, 'idea'))!.commit, (await from.history.head(id, 'idea'))!.commit);
    expect((await to.history.head(id, 'main'))!.commit, (await from.history.head(id, 'main'))!.commit);
    expect((await to.history.tags(id)).values.single, ['start']);
    final old = (await to.history.list(id)).firstWhere((v) => v.commit == first.commit);
    expect((old.manual, old.label), (true, 'handed in'));
    expect((await to.history.read(old)).note.images[0]!.single.id, 'p');
    await to.checkGraph(id);

    // again, into the library that has it now: nothing doubles
    await backup(to).restore(path, mode: RestoreMode.merge);
    expect(await commits(to), await commits(from));
    expect((await to.history.branches(id)).map((b) => b.name), unorderedEquals(['main', 'idea']));
  });

  test('the history of a locked note is not in a backup', () async {
    final id = await from.notes.createNote(title: 'Secret');
    await from.commit(id, (n) => n.strokes = {0: [line('a', 10)]});
    await from.db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);
    final written = <String>[];
    final b = backup(from)..onEntryWritten = (name, _) => written.add(name);
    await b.write('${from.dir.path}/b.notationbackup');
    expect(written.where((n) => n.startsWith('history/')), isEmpty);
  });
}
