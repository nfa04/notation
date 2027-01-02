import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/history_fixture.dart' show applyOps;
import 'support/temp_dir.dart';

DrawingStroke line(String id, double y) =>
    DrawingStroke(id: id, color: Colors.black, width: 3, points: [for (var i = 0; i < 6; i++) Offset(100.0 + i * 5, y + i)]);

class Device {
  final Database db;
  final NoteRepository notes;
  final NoteHistory history;
  Device(this.db, this.notes, this.history);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Device a, b;
  late String id;
  var clock = DateTime(2026, 5, 1, 10);

  Future<Device> device(String name) async {
    Directory('${dir.path}/$name').createSync();
    final db = await AppDatabase.open(path: '${dir.path}/$name/n.db');
    final notes = NoteRepository(db);
    return Device(db, notes, NoteHistory(db, notes, supportDirectory: () async => Directory('${dir.path}/$name'), now: () => clock));
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('exchange_');
    a = await device('a');
    b = await device('b');
    id = await a.notes.createNote(title: 'Plan');
    await b.db.insert('notes', (await a.db.query('notes', where: 'id = ?', whereArgs: [id])).single);
  });

  tearDown(() async {
    for (final d in [a, b]) {
      d.history.dispose();
      await d.db.close();
    }
    await deleteTree(dir);
  });

  Future<NoteVersion> commit(Device d, List<DrawingStroke> strokes) async {
    clock = clock.add(const Duration(minutes: 1));
    await d.notes.saveNote((await d.notes.loadNote(id))!..strokes = {0: strokes});
    return (await d.history.snapshot(id))!;
  }

  /// What a sync does, one way: the commits [to] lacks, then where [from]'s branches and tags are.
  Future<int> send(Device from, Device to) async {
    final state = HistoryState.fromJson((await from.history.historyState(id))!.toJson());
    final wanted = await to.history.wantedCommits(id, state);
    for (final c in wanted) {
      await to.history.takeCommit(id, (await from.history.packCommit(id, c))!);
    }
    await to.history.takeRefs(id, state, from: from == a ? 'A' : 'B');
    return wanted.length;
  }

  Future<Set<String>> commits(Device d) async => {for (final v in await d.history.list(id)) v.commit!};

  test('history arrives with the same names, and a second time brings nothing', () async {
    await commit(a, [line('s1', 10)]);
    final second = await commit(a, [line('s1', 10), line('s2', 40)]);
    await a.history.addTag(second, 'handed in');

    expect(await send(a, b), 2);
    expect(await commits(b), await commits(a));
    final there = (await b.history.head(id, 'main'))!;
    expect(there.commit, second.commit);
    expect((await b.history.read(there)).note.strokes[0]!.map((s) => s.id), ['s1', 's2']);
    expect((await b.history.graph(id)).parents[there.id], hasLength(1));
    expect(await b.history.tags(id), {there.id: ['handed in']});
    expect(await send(a, b), 0);
  });

  test('a branch rebased on one device moves along on the other, with no branch beside it', () async {
    await commit(a, [line('base', 10)]);
    await a.history.createBranch(id, 'side');
    await commit(a, [line('base', 10), line('side1', 100)]);
    Future<void> to(NoteVersion v) async => a.notes.saveNote((await a.notes.loadNote(id))!..strokes = (await a.history.read(v)).note.strokes);
    await to((await a.history.switchTo(id, 'main'))!);
    await commit(a, [line('base', 10), line('main1', 300)]);
    await to((await a.history.switchTo(id, 'side'))!);
    await send(a, b);
    await b.notes.saveNote((await b.notes.loadNote(id))!..strokes = (await a.notes.loadNote(id))!.strokes);

    clock = clock.add(const Duration(minutes: 1));
    await a.history.rebase(id, 'main',
        current: () async => (await a.notes.loadNote(id))!,
        applyVersion: to,
        applyChanges: (ops) async {
          final note = (await a.notes.loadNote(id))!;
          applyOps(note, ops);
          await a.notes.saveNote(note);
        },
        tag: 'before rebase');
    // (the note arrives first, then its history, as in a sync)
    await b.notes.saveNote((await b.notes.loadNote(id))!..strokes = (await a.notes.loadNote(id))!.strokes);
    await send(a, b);
    expect((await b.history.branches(id)).map((x) => x.name), unorderedEquals(['main', 'side']));
    expect((await b.history.head(id, 'side'))!.commit, (await a.history.head(id, 'side'))!.commit);
  });

  test('what is not what it says is not taken', () async {
    final v = await commit(a, [line('s1', 10)]);
    final packed = (await a.history.packCommit(id, v.commit!))!;
    final bytes = Uint8List.fromList(packed.zip);
    bytes[bytes.length ~/ 2] ^= 1;
    await expectLater(b.history.takeCommit(id, PackedCommit(packed.meta, bytes, packed.blobs)), throwsA(isA<HistoryRejected>()));
    await expectLater(b.history.takeCommit(id, PackedCommit({...packed.meta, 'time': 5}, packed.zip, packed.blobs)), throwsA(isA<HistoryRejected>()));
    expect(await b.history.list(id), isEmpty);
    expect(() => HistoryState.fromJson({'commits': ['../x'], 'branches': [], 'refs': []}), throwsA(isA<HistoryRejected>()));
  });

  test('the history of a locked note stays on the device, and none is taken for it', () async {
    final v = await commit(a, [line('s1', 10)]);
    final packed = (await a.history.packCommit(id, v.commit!))!;
    for (final mode in [1, 2]) {
      await a.db.update('notes', {'lock_mode': mode}, where: 'id = ?', whereArgs: [id]);
      a.notes.locks.unlocked.add(id); // (not even while it is open)
      expect(await a.history.mayLeaveDevice(id), isFalse);
      expect(await a.history.historyState(id), isNull);
      expect(await a.history.packCommit(id, v.commit!), isNull);
    }
    await b.db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);
    await expectLater(b.history.takeCommit(id, packed), throwsA(isA<HistoryRejected>()));
    expect(await b.history.list(id), isEmpty);
  });

  test('a deleted version and a deleted tag go on the other device too, and do not come back', () async {
    final first = await commit(a, [line('s1', 10)]);
    final middle = await commit(a, [line('s1', 10), line('s2', 40)]);
    await commit(a, [line('s1', 10), line('s2', 40), line('s3', 70)]);
    await a.history.addTag(first, 'start');
    await send(a, b);

    await a.history.removeTag(id, 'start');
    await a.history.delete(middle);
    expect(await send(b, a), 0, reason: 'what was deleted here is not asked for again');
    expect(await a.history.tags(id), isEmpty);
    await send(a, b);
    expect(await commits(b), await commits(a));
    expect(await b.history.tags(id), isEmpty);
  });

  test('where both went on, the other side is added as a branch of its own', () async {
    await commit(a, [line('s1', 10)]);
    await send(a, b);
    final mine = await commit(b, [line('s1', 10), line('b', 40)]);
    final theirs = await commit(a, [line('s1', 10), line('a', 70)]);

    await send(a, b);
    expect((await b.history.head(id, 'main'))!.commit, mine.commit);
    expect((await b.history.branches(id)).map((x) => x.name), ['main', 'main (A)']);
    expect((await b.history.head(id, 'main (A)'))!.commit, theirs.commit);

    // the other way the same: each keeps its own, with the other's beside it, however often it goes back and forth
    for (var i = 0; i < 2; i++) {
      await send(b, a);
      await send(a, b);
    }
    expect((await a.history.head(id, 'main'))!.commit, theirs.commit);
    expect((await a.history.head(id, 'main (B)'))!.commit, mine.commit);
    expect((await a.history.branches(id)).map((x) => x.name), ['main', 'main (B)']);
    expect((await b.history.branches(id)).map((x) => x.name), ['main', 'main (A)']);
  });

  /// What the note sync does: the note on [to] becomes what it is on [from].
  Future<void> content(Device from, Device to) async => to.notes.saveNote((await from.notes.loadNote(id))!);

  test('a version thinned out on the sender does not split the receiver off', () async {
    final first = await commit(a, [line('s1', 10)]);
    await a.history.keep(first, 'kept');
    final second = await commit(a, [line('s1', 10), line('s2', 40)]);
    await send(a, b);
    await content(a, b);
    await a.history.delete(second);
    final third = await commit(a, [line('s1', 10), line('s2', 40), line('s3', 70)]);
    // (only thinned: the other device is not told to delete it)
    await a.db.delete('note_refs', where: "kind = 'gone'");
    await content(a, b);
    await send(a, b);
    expect((await b.history.branches(id)).map((x) => x.name), ['main']);
    expect((await b.history.head(id, 'main'))!.commit, third.commit);
  });

  test('the branch the note is on moves only with the content of the note', () async {
    final first = await commit(a, [line('s1', 10)]);
    await send(a, b);
    await content(a, b);
    await send(a, b);
    final further = await commit(a, [line('s1', 10), line('s2', 40)]);
    await send(a, b);
    expect((await b.history.head(id, 'main'))!.commit, first.commit, reason: 'the note here is not that yet');
    final kept = await b.history.snapshot(id);
    expect(kept!.commit, first.commit, reason: 'nothing changed here, so no version says the other one was undone');
    await content(a, b);
    await send(a, b);
    expect((await b.history.head(id, 'main'))!.commit, further.commit);
  });

  test('a branch added for the other side never takes the place of one with work on it', () async {
    await commit(a, [line('s1', 10)]);
    await send(a, b);
    await content(a, b);
    await b.history.createBranch(id, 'main (A)');
    final work = await commit(b, [line('s1', 10), line('work', 99)]);
    await b.history.switchTo(id, 'main');
    await b.notes.saveNote((await b.notes.loadNote(id))!..strokes = {0: [line('s1', 10), line('b', 40)]});
    await b.history.snapshot(id);
    await commit(a, [line('s1', 10), line('a', 70)]);
    await send(a, b);
    expect((await b.history.head(id, 'main (A)'))!.commit, work.commit);
    expect((await b.history.branches(id)).map((x) => x.name), unorderedEquals(['main', 'main (A)', 'main (A) 2']));
  });

  test('a branch deleted on one device stays on the other if work was added there that the first never saw', () async {
    await commit(a, [line('s1', 10)]);
    await a.history.createBranch(id, 'idea');
    await commit(a, [line('s1', 10), line('i', 40)]);
    await a.history.switchTo(id, 'main');
    await a.notes.saveNote((await a.notes.loadNote(id))!..strokes = {0: [line('s1', 10)]});
    await send(a, b);
    await content(a, b);
    await b.history.switchTo(id, 'idea');
    final unseen = await commit(b, [line('s1', 10), line('i', 40), line('more', 80)]);
    await b.history.switchTo(id, 'main');

    await a.history.deleteBranch(id, 'idea');
    await send(a, b);
    expect((await b.history.head(id, 'idea'))?.commit, unseen.commit);
    expect((await b.history.branches(id)).map((x) => x.name), contains('idea'));
    // and it comes back to the one that deleted it
    await send(b, a);
    expect((await a.history.head(id, 'idea'))?.commit, unseen.commit);
  });

  test('a branch deleted on one device goes on the other too when nothing was added', () async {
    await commit(a, [line('s1', 10)]);
    await a.history.createBranch(id, 'idea');
    await commit(a, [line('s1', 10), line('i', 40)]);
    await a.history.switchTo(id, 'main');
    await send(a, b);
    await a.history.deleteBranch(id, 'idea');
    await send(a, b);
    expect((await b.history.branches(id)).map((x) => x.name), ['main']);
    expect(await commits(b), await commits(a));
  });

  test('a version saved on this device is not deleted because the other one deleted it before knowing', () async {
    await commit(a, [line('s1', 10)]);
    final middle = await commit(a, [line('s1', 10), line('s2', 40)]);
    await commit(a, [line('s1', 10), line('s2', 40), line('s3', 70)]);
    await send(a, b);
    final there = (await b.history.list(id)).firstWhere((v) => v.commit == middle.commit);
    await b.history.keep(there, 'handed in');
    await a.history.delete(middle);
    await send(a, b);
    expect((await b.history.list(id)).map((v) => v.commit), contains(middle.commit));
  });

  test('a name given to a version reaches the other device', () async {
    final v = await commit(a, [line('s1', 10)]);
    await send(a, b);
    await a.history.keep(v, 'final');
    await send(a, b);
    final there = (await b.history.list(id)).single;
    expect((there.manual, there.label), (true, 'final'));
  });

  test('refs that are not all right are not taken in part', () async {
    final v = await commit(a, [line('s1', 10)]);
    await a.history.addTag(v, 'good');
    await send(a, b);
    await a.history.addTag(v, 'second');
    final state = (await a.history.historyState(id))!;
    final bad = HistoryState(commits: state.commits, refs: state.refs, branches: [...state.branches, {'name': 'x' * 500, 'head': v.commit, 'created_at': 0}]);
    await expectLater(b.history.takeRefs(id, bad, from: 'A'), throwsA(isA<HistoryRejected>()));
    expect((await b.history.tags(id)).values.single, ['good']);
  });
}
