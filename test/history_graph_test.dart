import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/history/commit_graph.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

DrawingStroke line(String id, double y) => DrawingStroke(id: id, color: Colors.black, width: 3, points: [for (var i = 0; i < 6; i++) Offset(10.0 + i * 5, y + i)]);

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the graph', () {
    // a - b - c ----- m
    //      \         /
    //       d ----- e - f
    final Parents parents = {
      'a': [],
      'b': ['a'],
      'c': ['b'],
      'd': ['b'],
      'e': ['d'],
      'm': ['c', 'e'],
      'f': ['e'],
    };
    final times = {'a': 1, 'b': 2, 'c': 3, 'd': 4, 'e': 5, 'm': 6, 'f': 7};

    test('what two lines last had in common, also after one was merged into the other', () {
      expect(mergeBase(parents, times, 'c', 'e'), 'b');
      expect(mergeBase(parents, times, 'm', 'f'), 'e');
      expect(mergeBase(parents, times, 'm', 'e'), 'e');
      expect(mergeBase({'x': [], 'y': []}, {}, 'x', 'y'), isNull);
    });

    test('the line to a version goes on with the line a merge was made on', () {
      expect(firstParentLine(parents, 'm'), ['a', 'b', 'c', 'm']);
      expect(isAncestor(parents, 'd', of: 'm'), isTrue);
      expect(isAncestor(parents, 'f', of: 'm'), isFalse);
    });

    test('a circle in a damaged graph ends', () {
      expect(firstParentLine({'a': ['b'], 'b': ['a']}, 'a'), ['b', 'a']);
      expect(ancestorsOf({'a': ['b'], 'b': ['a']}, 'a'), {'a', 'b'});
    });
  });

  test('the lanes of the graph, and runs of plain versions as one', () {
    final Parents parents = {'a': [], 'b': ['a'], 'c': ['b'], 'd': ['c'], 'e': ['b'], 'm': ['d', 'e']};
    final order = newestFirst(parents, {'a': 1, 'b': 2, 'c': 3, 'd': 4, 'e': 5, 'm': 6});
    expect(order, ['m', 'e', 'd', 'c', 'b', 'a']);
    final rows = {for (final r in layoutLanes(order, parents)) r.id: r};
    expect(rows['m']!.lane, 0);
    expect(rows['m']!.below, [0, 1]);
    expect((rows['e']!.lane, rows['d']!.lane), (1, 0));
    expect(rows['b']!.above, hasLength(2));
    expect(foldRuns(order, parents, (id) => id != 'm'), {'d': ['d', 'c']});
  });

  group('the versions of a note', () {
    late Directory dir;
    late Database db;
    late NoteRepository notes;
    late NoteHistory history;
    late String id;
    var clock = DateTime(2026, 10, 19, 12);
    NoteHistory open() => NoteHistory(db, notes, supportDirectory: () async => Directory('${dir.path}/support'), now: () => clock);

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('graph_');
      Directory('${dir.path}/support').createSync();
      db = await AppDatabase.open(path: '${dir.path}/n.db');
      notes = NoteRepository(db);
      clock = DateTime(2026, 10, 19, 12);
      history = open();
      id = await notes.createNote(title: 'Plan');
      await notes.saveNote((await notes.loadNote(id))!..strokes = {0: [line('s1', 10)]});
    });
    tearDown(() async {
      history.dispose();
      await db.close();
      await deleteTree(dir);
    });

    Future<NoteData> note() async => (await notes.loadNote(id))!;
    Future<NoteVersion> commit(String title) async {
      await notes.saveNote((await note())..title = title);
      clock = clock.add(const Duration(minutes: 1));
      return (await history.snapshot(id))!;
    }

    test('each version names the one it was made from, by a name that does not change with what it is called', () async {
      final a = await commit('a'), b = await commit('b');
      expect(a.parents, isEmpty);
      expect(b.parents, [a.id]);
      expect(b.commit, isNotNull);
      expect(b.commit, isNot(a.commit));
      await history.keep(b, 'Named');
      expect((await history.list(id)).first.commit, b.commit);
    });

    test('a branch can be merged twice, and blame on it ends', () async {
      await commit('a');
      await history.createBranch(id, 'idea');
      final first = await commit('b');
      await history.switchTo(id, 'main');
      await history.completeMerge(id, 'idea', first);

      await history.switchTo(id, 'idea');
      final second = await commit('c');
      await history.switchTo(id, 'main');
      final merge = await history.mergeChanges(id, 'idea', await note()..title = 'b');
      expect(merge.head.id, second.id);
      expect([for (final op in merge.changes) op.id], contains('title'));

      final blame = await history.blame(id, await note(), branch: 'idea');
      expect(blame.versions.last.id, second.id);
    });

    test('what was made from a deleted version is then made from the one before it', () async {
      final a = await commit('a'), b = await commit('b'), c = await commit('c');
      await history.delete(b);
      final left = await history.list(id);
      expect(left.firstWhere((v) => v.id == c.id).parent, a.id);
      await history.delete(c);
      expect((await history.head(id, 'main'))!.id, a.id);
    });

    test('a tagged version stays, and what was set aside comes back', () async {
      final a = await commit('a');
      await history.keep(a, 'Saved');
      final b = await commit('b');
      await history.addTag(b, 'handed in');
      expect(await history.tags(id), {b.id: ['handed in']});
      await expectLater(history.addTag(a, 'handed in'), throwsStateError);

      await notes.saveNote((await note())..strokes = {0: [line('s1', 10), line('draft', 80)]});
      clock = clock.add(const Duration(minutes: 1));
      final base = (await history.stash(id, 'draft'))!;
      expect(base.id, a.id);
      final aside = (await history.stashes(id)).single;
      expect(aside.name, 'draft');
      expect((await history.head(id, 'main'))!.id, isNot(aside.version.id));
      final back = (await history.prepareCherryPick(aside.version)).run((await history.read(base)).note);
      expect([for (final op in back.ops) op.id], contains('draft'));
      await history.dropStash(id, 'draft');
      expect(await history.stashes(id), isEmpty);
    });

    test('what is deleted leaves a marker, and its name can be given again', () async {
      final a = await commit('a');
      await history.addTag(a, 'mark');
      await history.removeTag(id, 'mark');
      expect(await history.tags(id), isEmpty);
      var row = (await db.query('note_refs', where: "name = 'mark'")).single;
      expect(row['deleted'], 1);
      final gone = row['hlc'] as int;
      await history.addTag(a, 'mark');
      row = (await db.query('note_refs', where: "name = 'mark'")).single;
      expect((row['deleted'], (row['hlc'] as int) > gone), (0, true));

      await history.createBranch(id, 'idea');
      await history.switchTo(id, 'main');
      await history.deleteBranch(id, 'idea');
      expect((await history.branches(id)).map((b) => b.name), ['main']);
      expect((await db.query('note_branches', where: "name = 'idea'")).single['deleted'], 1);
      await history.createBranch(id, 'idea');
      expect((await history.branches(id)).map((b) => b.name), ['main', 'idea']);
    });

    test('versions from before the graph get what they were made from, and their names', () async {
      final a = await commit('a');
      await history.createBranch(id, 'idea');
      final b = await commit('b');
      await db.update('note_versions', {'parent': null, 'merge_parent': null, 'parents': null, 'commit_hash': null, 'tree': null});
      await db.update('note_branches', {'head': null});
      await db.execute('PRAGMA user_version = 85');
      history.dispose();
      await db.close();

      db = await AppDatabase.open(path: '${dir.path}/n.db');
      notes = NoteRepository(db);
      history = open();
      await history.cleanUp();
      final versions = {for (final v in await history.list(id)) v.id: v};
      expect(versions[a.id]!.parents, isEmpty);
      expect(versions[b.id]!.parents, [a.id]);
      expect(versions[a.id]!.commit, a.commit);
      expect(versions[b.id]!.commit, b.commit);
    });
  });
}
