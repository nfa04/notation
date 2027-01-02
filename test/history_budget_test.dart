import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

DrawingStroke line(String id, double y) => DrawingStroke(id: id, color: Colors.black, width: 3, points: [for (var i = 0; i < 6; i++) Offset(10.0 + i * 5, y + i)]);

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository notes;
  late NoteHistory history;
  var clock = DateTime(2026, 10, 19, 12);
  var counter = 0;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('history_budget_');
    Directory('${dir.path}/support').createSync();
    db = await AppDatabase.open(path: '${dir.path}/n.db');
    notes = NoteRepository(db);
    clock = DateTime(2026, 10, 19, 12);
    counter = 0;
    history = NoteHistory(db, notes, supportDirectory: () async => Directory('${dir.path}/support'), now: () => clock);
    await notes.settings.set(NoteHistory.budgetSetting, 'none'); // (no limit while the versions are made)
  });
  tearDown(() async {
    history.dispose();
    await db.close();
    await deleteTree(dir);
  });

  Future<String> newNote(String title) async {
    final id = await notes.createNote(title: title);
    return id;
  }

  /// Changes the note (a new stroke, and the picture if given) and keeps a version.
  Future<NoteVersion> version(String id, {File? picture, bool manual = false}) async {
    final n = (await notes.loadNote(id))!;
    n.strokes = {0: [line('s${counter++}', 10.0 + counter)]};
    n.images = picture == null ? {} : {1: [ImageItem(id: 'pic', path: picture.path, position: const Offset(5, 5), size: const Size(50, 40))]};
    await notes.saveNote(n);
    clock = clock.add(const Duration(minutes: 1));
    final v = (await history.snapshot(id, manual: manual, label: manual ? 'saved' : null))!;
    clock = clock.add(const Duration(minutes: 1));
    return v;
  }

  File picture(String name, int seed) => File('${dir.path}/$name.png')..writeAsBytesSync(Uint8List.fromList(List.generate(20000, (i) => (i * seed + i ~/ 7) % 256)));

  Future<Set<String>> ids(String note) async => {for (final v in await history.list(note)) v.id};

  int diskBytes() => Directory('${dir.path}/support/versions').listSync(recursive: true).whereType<File>().fold(0, (a, f) => a + f.lengthSync());

  test('over the limit, the oldest automatic versions of all notes go first; the newest of each note stays; pictures nothing names are swept', () async {
    final a = await newNote('A'), b = await newNote('B'), c = await newNote('C');
    final pic = picture('one', 3);
    await version(a, picture: pic);
    final b1 = await version(b);
    final c1 = await version(c);
    final a2 = await version(a, picture: pic);
    final b2 = await version(b);
    final c2 = await version(c);
    final a3 = await version(a);
    final b3 = await version(b);
    final c3 = await version(c);
    final before = (await history.usage()).total;
    expect(Directory('${dir.path}/support/versions/blobs').listSync(), isNotEmpty);

    // a little over: only the oldest of all goes
    await notes.settings.set(NoteHistory.budgetSetting, '${(before - 100) / (1 << 20)}');
    await history.cleanUp();
    expect(await ids(a), {a2.id, a3.id});
    expect(await ids(b), {b1.id, b2.id, b3.id});
    expect(await ids(c), {c1.id, c2.id, c3.id});
    expect((await history.usage()).manualOverBudget, isFalse);

    // far over: all but the newest of each note go, and the picture with them
    await history.setBudget(null);
    await notes.settings.set(NoteHistory.budgetSetting, '0.0001');
    await history.cleanUp();
    expect(await ids(a), {a3.id});
    expect(await ids(b), {b3.id});
    expect(await ids(c), {c3.id});
    expect(Directory('${dir.path}/support/versions/blobs').listSync(), isEmpty);
    expect((await history.usage()).manualOverBudget, isFalse); // (what is left is not saved by the person: nothing to tell them to delete)
  });

  test('versions the person saved are never removed: they count, and the notice flag is set', () async {
    final a = await newNote('A');
    final pic = picture('two', 5);
    final old = await version(a, picture: pic);
    final saved = await version(a, picture: pic, manual: true);
    final newest = await version(a);
    await notes.settings.set(NoteHistory.budgetSetting, '0.0001');
    await history.cleanUp();
    expect(await ids(a), {saved.id, newest.id});
    expect(await ids(a), isNot(contains(old.id)));
    final u = await history.usage();
    expect(u.manualOverBudget, isTrue);
    expect(u.total, greaterThan(u.budget!));
    // a roomy limit clears the flag again
    await history.setBudget(2048);
    expect((await history.usage()).manualOverBudget, isFalse);
    expect(await ids(a), {saved.id, newest.id});
  });

  test('with no limit nothing is removed', () async {
    final a = await newNote('A'), b = await newNote('B');
    await version(a);
    await version(a);
    await version(b);
    await version(b);
    await history.setBudget(null);
    await history.cleanUp();
    expect((await history.list(a)).length, 2);
    expect((await history.list(b)).length, 2);
    expect((await history.usage()).budget, isNull);
    expect(await history.budgetBytes(), isNull);
    await notes.settings.set(NoteHistory.budgetSetting, '');
    expect(await history.budgetBytes(), NoteHistory.defaultBudgetMb * (1 << 20)); // (the default: 2 GB)
  });

  test('a version a branch began from, and the head of each branch, are kept', () async {
    final a = await newNote('A');
    final v1 = await version(a);
    final v2 = await version(a);
    await history.createBranch(a, 'idea', from: v1);
    await version(a);
    final i2 = await version(a);
    await notes.settings.set(NoteHistory.budgetSetting, '0.0001');
    await history.cleanUp();
    expect(await ids(a), {v1.id, v2.id, i2.id}); // the version the branch began from, the head of main, the head of the branch
  });

  test('the total kept as versions are made and removed matches a recount of the disk', () async {
    final a = await newNote('A'), b = await newNote('B');
    expect((await history.usage()).total, 0);
    final p1 = picture('p1', 3), p2 = picture('p2', 7);
    await version(a, picture: p1);
    await version(b, picture: p2);
    await version(a, picture: p1);
    await version(a, picture: p2);
    expect((await history.usage()).total, diskBytes());
    // a month later the old automatic ones are thinned out by prune; the total follows
    clock = clock.add(const Duration(days: 40));
    await version(a);
    await version(b);
    expect((await history.usage()).total, diskBytes());
    final last = (await history.list(a)).first;
    await history.delete(last);
    expect((await history.usage()).total, diskBytes());
    await notes.settings.set(NoteHistory.budgetSetting, '0.0001');
    await history.cleanUp();
    expect((await history.usage()).total, diskBytes());
  });
}
