import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notes/history/version_diff.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository notes;
  late NoteHistory history;
  late String id;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('history0_');
    Directory('${dir.path}/support/images').createSync(recursive: true);
    db = await AppDatabase.open(path: '${dir.path}/n.db');
    notes = NoteRepository(db);
    history = NoteHistory(db, notes, supportDirectory: () async => Directory('${dir.path}/support'));
    id = await notes.createNote(title: 'Plan');
  });
  tearDown(() async {
    history.dispose();
    await db.close();
    await deleteTree(dir);
  });

  test('a picture of the written document is kept with the version and put back under its name', () async {
    final picture = File('${dir.path}/support/images/doc.png')..writeAsBytesSync([1, 2, 3, 4]);
    await notes.saveNote((await notes.loadNote(id))!..documentText = '![a](image:doc.png)');
    final v = (await history.snapshot(id))!;
    await notes.saveNote((await notes.loadNote(id))!..documentText = '');
    picture.deleteSync(); // (as the clean-up of unused files does)

    await history.restoreChanges(v, (await notes.loadNote(id))!);
    expect(picture.readAsBytesSync(), [1, 2, 3, 4]);
  });

  test('a change to a filled-in form field shows in the difference', () {
    final diff = VersionDiff.between(NoteData(id: 'a', formValues: {'name': ['Ann']}), NoteData(id: 'a', formValues: {'name': ['Ben']}));
    expect(diff.fields, contains('form'));
    expect(VersionDiff.between(NoteData(id: 'a', formValues: {'name': ['Ann']}), NoteData(id: 'a')).fields, contains('form'));
  });

  test('a version with other PDF pages is not taken for one with the same', () {
    NoteData pdf(int pages) => NoteData(id: 'a', pdfName: 'a.pdf', pdfSha256: 'abc', pdfPageCount: pages);
    expect(NoteHistory.samePdfPages(pdf(3), pdf(3)), isTrue);
    expect(NoteHistory.samePdfPages(pdf(3), pdf(4)), isFalse);
    expect(NoteHistory.samePdfPages(NoteData(id: 'a'), NoteData(id: 'a')), isTrue);
  });
}
