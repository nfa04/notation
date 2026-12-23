// A database from before the version graph (schema 87), with the history a person had in it: every version must still be there and open,
// and the history must work on.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';

import 'support/history_fixture.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('the history of a database from before the graph is all there after the upgrade, and goes on', () async {
    final bench = await Bench.open();
    addTearDown(bench.close);
    final id = await bench.notes.createNote(title: 'Plan');
    await bench.commit(id, (n) => n.strokes = {0: [line('a', 10)]});
    await bench.history.createBranch(id, 'idea');
    await bench.commit(id, (n) => n.strokes = {0: [line('a', 10), line('b', 40)]});
    final ideaHead = await bench.commit(id, (n) => n.images = {0: [bench.image('p', [1, 2, 3])]});
    await bench.history.switchTo(id, 'main');
    await bench.change(id, (n) {
      n.strokes = {0: [line('a', 10), line('m', 70)]};
      n.images = {};
    });
    final mine = (await bench.history.snapshot(id))!;
    await bench.history.keep(mine, 'mine');
    final kept = {for (final v in await bench.history.list(id)) v.id};
    // one version whose file has gone missing over the years
    final lost = (await bench.commit(id, (n) => n.title = 'lost'));
    File((await bench.db.query('note_versions', where: 'id = ?', whereArgs: [lost.id])).single['file'] as String).deleteSync();

    // the tables as they were
    final db = bench.db;
    await db.execute('DROP TABLE note_refs');
    for (final column in ['parent', 'merge_parent', 'parents', 'commit_hash', 'tree', 'author', 'hlc']) {
      await db.execute('ALTER TABLE note_versions DROP COLUMN $column');
    }
    for (final column in ['head', 'hlc', 'deleted', 'activated']) {
      await db.execute('ALTER TABLE note_branches DROP COLUMN $column');
    }
    await db.delete('note_branches', where: "name = 'main'");
    // (merging then moved where the branch began to its own head)
    await db.update('note_branches', {'base': ideaHead.id}, where: "name = 'idea'");
    await db.execute('PRAGMA user_version = 87');
    bench.history.dispose();
    await db.close();

    bench.db = await AppDatabase.open(path: '${bench.dir.path}/n.db');
    bench.notes = NoteRepository(bench.db);
    bench.history = bench.newHistory();
    await bench.history.cleanUp();
    final history = bench.history;

    final after = {for (final v in await history.list(id)) v.id: v};
    expect(after.keys, containsAll(kept));
    for (final v in after.values.where((v) => v.id != lost.id)) {
      await history.read(v);
      // (no version is its own ancestor)
      expect(await history.chain(id, v.branch, to: v), isNotEmpty);
    }
    expect(after[mine.id]!.label, 'mine');
    expect((await history.head(id, 'idea'))!.id, ideaHead.id);
    expect((await history.head(id, 'main'))!.id, lost.id);

    // and it goes on: a new version, and the branch can still be merged
    final next = await bench.commit(id, (n) => n.title = 'next');
    expect(next.parent, lost.id);
    final merge = await history.mergeChanges(id, 'idea', await bench.load(id));
    expect([for (final op in merge.changes) op.id], contains('b'));
    expect([for (final op in merge.changes) if (op.deleted) op.id], isEmpty, reason: 'nothing of the note is taken away by merging');
    expect(await history.historyState(id), isNotNull);
  });
}
