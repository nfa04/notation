import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/file_gc.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/blob_exchange.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late NoteRepository repo;
  // (a file is "old" when the run is made two hours later; the status time of a file cannot be set back)
  late DateTime later;

  File put(String folder, String name) {
    final f = File('${root.path}/$folder/$name');
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(List.filled(100, 1));
    return f;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('file_gc_');
    db = await AppDatabase.open(path: '${root.path}/n.db');
    repo = NoteRepository(db);
    later = DateTime.now().add(const Duration(hours: 2));
  });
  tearDown(() async {
    if (db.isOpen) await db.close();
    await deleteTree(root);
  });

  test('an old file that no row refers to is deleted; one that a row refers to, in any column, is kept', () async {
    final orphanPdf = put('pdfs', 'orphan.pdf'), orphanImage = put('images', 'orphan.png');
    final notePdf = put('pdfs', 'kept.pdf'), several = put('pdfs', 'second.pdf'), picture = put('images', 'pic.png');
    final theme = put('images', 'theme.png'), folderTheme = put('images', 'ftheme.png'), inText = put('images', 'doc-image.png');
    final setting = put('images', 'wallpaper.png');
    final id = await repo.createNote(title: 'N');
    await db.insert('images', {'id': 'i1', 'note_id': id, 'page_index': 0, 'seq': 0, 'path': picture.path, 'x': 0, 'y': 0, 'width': 1, 'height': 1}, conflictAlgorithm: ConflictAlgorithm.ignore);
    final folder = await repo.createFolder('F');
    await db.update('folders', {'theme_image': folderTheme.path}, where: 'id = ?', whereArgs: [folder]);
    final n = (await repo.loadNote(id))!;
    n.documentText = 'a picture ![x](image:doc-image.png) in the text';
    await repo.saveNote(n);
    await db.update('notes', {'pdf_name': 'kept.pdf', 'pdf_path': notePdf.path, 'theme_image': theme.path, 'pdf_files': '{"files":[{"path":"${several.path}"}]}'}, where: 'id = ?', whereArgs: [id]);
    await db.insert('settings', {'key': 'background', 'value': setting.path}, conflictAlgorithm: ConflictAlgorithm.replace);

    final r = await FileGc.run(db, root, now: later, web: false);
    expect(r.skipped, isNull);
    expect([for (final f in [notePdf, several, picture, theme, folderTheme, inText, setting]) if (!f.existsSync()) f.path], isEmpty);
    expect(r.deleted, 2);
    expect(r.bytes, 200);
    expect(orphanPdf.existsSync(), isFalse);
    expect(orphanImage.existsSync(), isFalse);
    for (final f in [notePdf, several, picture, theme, folderTheme, inText, setting]) {
      expect(f.existsSync(), isTrue, reason: f.path);
    }
  });

  test('files in use do not count towards what one run decides about: an unused one behind thousands of them goes', () async {
    final id = await repo.createNote(title: 'N');
    final batch = db.batch();
    for (var i = 0; i < FileGc.maxPerRun + 100; i++) {
      final f = put('images', 'used$i.png');
      batch.insert('images', {'id': 'i$i', 'note_id': id, 'page_index': 0, 'seq': i, 'path': f.path, 'x': 0, 'y': 0, 'width': 1, 'height': 1});
    }
    await batch.commit(noResult: true);
    final orphan = put('pdfs', 'orphan.pdf'); // (the pictures are looked at first)
    final r = await FileGc.run(db, root, now: later, web: false);
    expect(r.deleted, 1);
    expect(r.postponed, 0);
    expect(orphan.existsSync(), isFalse);
  });

  test('a file younger than an hour is kept, whether or not a row refers to it', () async {
    final fresh = put('images', 'fresh.png');
    final r = await FileGc.run(db, root, web: false);
    expect(r.deleted, 0);
    expect(fresh.existsSync(), isTrue);
  });

  test('when a question to the database fails, nothing is deleted', () async {
    final orphan = put('pdfs', 'orphan.pdf');
    await db.close();
    final r = await FileGc.run(db, root, now: later, web: false);
    expect(r.deleted, 0);
    expect(r.skipped, isNotNull);
    expect(orphan.existsSync(), isTrue);
  });

  test('a link is neither followed nor deleted', () async {
    final target = File('${root.path}/outside.txt')..writeAsStringSync('keep me');
    Directory('${root.path}/images').createSync();
    Link('${root.path}/images/link.png').createSync(target.path);
    final r = await FileGc.run(db, root, now: later, web: false);
    expect(r.deleted, 0);
    expect(target.existsSync(), isTrue);
    expect(Link('${root.path}/images/link.png').existsSync(), isTrue);
  });

  test('the folder for files that wait for a sync is cleared of old files only', () async {
    final stage = Directory('${root.path}/sync_blobs')..createSync();
    final f = File('${stage.path}/abc')..writeAsBytesSync([1]);
    await BlobStore.sweep(root, now: DateTime.now().add(const Duration(days: 2)));
    expect(f.existsSync(), isFalse);
  });

  test('when every old file is a known reference, the search of every column is not reached', () async {
    final pdf = put('pdfs', 'a.pdf'), pic = put('images', 'b.png'), doc = put('images', 'c.png');
    final id = await repo.createNote(title: 'N');
    await db.insert('images', {'id': 'i1', 'note_id': id, 'page_index': 0, 'seq': 0, 'path': pic.path, 'x': 0, 'y': 0, 'width': 1, 'height': 1});
    final n = (await repo.loadNote(id))!;
    n.documentText = '![x](image:c.png)';
    await repo.saveNote(n);
    await db.update('notes', {'pdf_name': 'a.pdf', 'pdf_path': pdf.path}, where: 'id = ?', whereArgs: [id]);
    final before = FileGc.broadPasses;
    final r = await FileGc.run(db, root, now: later, web: false);
    expect(r.deleted, 0);
    expect(FileGc.broadPasses, before);
    for (final f in [pdf, pic, doc]) {
      expect(f.existsSync(), isTrue);
    }
  });

  test('a big library with 500 referenced files is decided in about a second', () async {
    final id = await repo.createNote(title: 'N');
    final long = List.filled(2000, 'lecture words ').join();
    final batch = db.batch();
    for (var i = 0; i < 5000; i++) {
      batch.rawInsert('INSERT INTO notes (id, title, document_text, created_at, updated_at) VALUES (?, ?, ?, 1, 1)', ['n$i', 'T$i', long]);
    }
    await batch.commit(noResult: true);
    final files = [for (var i = 0; i < 500; i++) put('images', 'p$i.png')];
    final b2 = db.batch();
    for (var i = 0; i < files.length; i++) {
      b2.insert('images', {'id': 'i$i', 'note_id': id, 'page_index': 0, 'seq': i, 'path': files[i].path, 'x': 0, 'y': 0, 'width': 1, 'height': 1});
    }
    await b2.commit(noResult: true);
    final clock = Stopwatch()..start();
    final r = await FileGc.run(db, root, now: later, web: false);
    expect(r.deleted, 0);
    expect(clock.elapsedMilliseconds, lessThan(1500));
    expect(files.every((f) => f.existsSync()), isTrue);
  });
}
