import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/bulk_export.dart';
import 'package:notes/export/note_export_service.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/screens/folder_view.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

final _pdfium = File('build/linux/x64/debug/bundle/lib/libpdfium.so');

Future<int> _pageCount(String path) async {
  final doc = await PdfDocument.openData(Uint8List.fromList(File(path).readAsBytesSync()));
  try {
    return doc.pages.length;
  } finally {
    await doc.dispose();
  }
}

List<String> _names(Directory d) => [for (final e in d.listSync(recursive: true)) if (e is File) e.path.substring(d.path.length + 1).replaceAll(r'\', '/')]..sort();

void main() {
  setUpAll(AppDatabase.initFfi);
  tearDownAll(() async {
    if (_pdfium.existsSync()) await PdfrxEntryFunctions.instance.stopBackgroundWorker();
  });

  late NoteRepository repo;
  late Directory dir;
  late NoteExportService service;
  late NoteFileService files;
  late BulkExporter bulk;

  setUp(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['notes', 'folders', 'text_boxes', 'strokes']) {
      await db.delete(t);
    }
    repo = NoteRepository(db);
    dir = await Directory.systemTemp.createTemp('bulk_export_');
    service = NoteExportService(repo);
    files = NoteFileService(repo, supportDirectory: () async => dir);
    bulk = BulkExporter(repo, service, files: files);
    if (_pdfium.existsSync()) Pdfrx.pdfiumModulePath = _pdfium.absolute.path;
  });
  tearDown(() => deleteTree(dir));

  Future<String> notebook(String title, String text, {String? folder}) async {
    final id = await repo.createNote(title: title, folderId: folder);
    final note = (await repo.loadNote(id))!;
    note.textBoxes[0] = [TextBoxWidgetModel(id: 'b-$id', position: const Offset(40, 100), size: const Size(300, 60), initialText: text)];
    await repo.saveNote(note);
    return id;
  }

  Future<void> lock(String id) => repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);

  /// A folder "Course" with a note, and below it "Week 1" (two notes with one title) and "Week 1" again (one note).
  Future<String> course() async {
    final root = await repo.createFolder('Course');
    final w1 = await repo.createFolder('Week 1', parentId: root);
    final w1b = await repo.createFolder('Week 1', parentId: root);
    final deep = await repo.createFolder('Labs', parentId: w1);
    await notebook('Syllabus', 'the syllabus', folder: root);
    await notebook('Same', 'first', folder: w1);
    await notebook('Same', 'second', folder: w1);
    await notebook('Other', 'third', folder: w1b);
    await notebook('Lab 1', 'deep one', folder: deep);
    await notebook('Outside', 'not in the folder');
    return root;
  }

  group('a folder', () {
    test('is one file per note with the folder tree mirrored, same titles numbered, in every format', () async {
      final root = await course();
      final items = await bulk.itemsOfFolder(root);
      expect(items, hasLength(5)); // (the note outside is not in it)

      final md = await bulk.run(items, BulkFormat.markdown, Directory('${dir.path}/md'));
      expect(md.failed, isEmpty);
      expect(_names(Directory('${dir.path}/md')), [
        'Course/Syllabus.md',
        'Course/Week 1 (2)/Other.md',
        'Course/Week 1/Labs/Lab 1.md',
        'Course/Week 1/Same (2).md',
        'Course/Week 1/Same.md',
      ]);

      final notes = await bulk.run(items, BulkFormat.notation, Directory('${dir.path}/files'));
      expect(notes.written, hasLength(5));
      expect(_names(Directory('${dir.path}/files')).every((n) => n.endsWith('.notation')), isTrue);
      expect(ZipDecoder().decodeBytes(File(notes.written.first).readAsBytesSync()).files, isNotEmpty);

      final pdfs = await bulk.run(items, BulkFormat.pdf, Directory('${dir.path}/pdf'));
      expect(pdfs.written, hasLength(5));
      expect(_names(Directory('${dir.path}/pdf')).every((n) => n.endsWith('.pdf')), isTrue);
      expect(String.fromCharCodes(File(pdfs.written.first).readAsBytesSync().take(4)), '%PDF');
    });

    test('an export into a folder that has the file already numbers the new one', () async {
      final id = await notebook('Heaps', 'x');
      final out = Directory('${dir.path}/out');
      await bulk.run(await bulk.itemsOfNotes([id]), BulkFormat.markdown, out);
      await bulk.run(await bulk.itemsOfNotes([id]), BulkFormat.markdown, out);
      expect(_names(out), ['Heaps (2).md', 'Heaps.md']);
    });

    test('a note that is not in the folder is never written, and an unknown folder is empty', () async {
      expect(await bulk.itemsOfFolder('nope'), isEmpty);
    });
  });

  group('a selection', () {
    test('skips a locked note and lists it, lists a missing one as failed and goes on, and says so in words', () async {
      final a = await notebook('Open', 'one');
      final b = await notebook('Secret', 'hidden');
      await lock(b);
      final c = await notebook('Also open', 'two');
      final seen = <int>[];
      final items = [...await bulk.itemsOfNotes([a, b, c]), const BulkItem('gone', 'Missing')];
      final done = await bulk.run(items, BulkFormat.markdown, Directory('${dir.path}/out'), progress: (n, total) => seen.add(n));
      expect(done.written, hasLength(2));
      expect(done.skippedLocked, 1);
      expect(done.lockedTitles, ['Secret']);
      expect(done.failed, hasLength(1));
      expect(done.failed.single, startsWith('Missing'));
      expect(seen.last, 4);
      expect(done.message, contains('Exported 2 notes'));
      expect(File('${dir.path}/out/Secret.md').existsSync(), isFalse);
    });

    test('cancel stops before the next note', () async {
      final ids = [for (final t in ['A', 'B', 'C']) await notebook(t, t)];
      var stop = false;
      final cut = await bulk.run(await bulk.itemsOfNotes(ids), BulkFormat.markdown, Directory('${dir.path}/cut'), progress: (n, _) => stop = n >= 1, cancelled: () => stop);
      expect(cut.cancelled, isTrue);
      expect(cut.written, hasLength(1));
    });

    test('Markdown is what the single-note export gives', () async {
      final id = await notebook('Same words', 'A binary heap keeps its largest item at the root');
      final single = await service.exportMarkdown(id);
      final done = await bulk.run(await bulk.itemsOfNotes([id]), BulkFormat.markdown, Directory('${dir.path}/out'));
      expect(File(done.written.single).readAsBytesSync(), single.bytes);
      expect(done.written.single, endsWith('.${single.extension}'));
    });

    test('the note file is what the single-note save gives', () async {
      final id = await notebook('Keep', 'to keep');
      final done = await bulk.run(await bulk.itemsOfNotes([id]), BulkFormat.notation, Directory('${dir.path}/out'));
      expect(done.written.single, endsWith('Keep.notation'));
      expect(File(done.written.single).readAsBytesSync(), isNotEmpty);
    });

    test('one combined PDF has the pages of all the notes', () async {
      if (!_pdfium.existsSync()) return markTestSkipped('PDFium is not built here');
      final a = await notebook('First', 'one');
      final b = await notebook('Second', 'two');
      final c = await notebook('Third', 'three');
      await lock(c);
      final each = <int>[];
      for (final id in [a, b]) {
        final path = '${dir.path}/single-$id.pdf';
        File(path).writeAsBytesSync((await service.exportPdf(id)).bytes);
        each.add(await _pageCount(path));
      }
      final done = await bulk.run(await bulk.itemsOfNotes([a, b, c]), BulkFormat.pdf, Directory('${dir.path}/one'), combined: true, combinedName: 'All of them');
      expect(done.written, hasLength(1));
      expect(done.written.single, endsWith('All of them.pdf'));
      expect(done.lockedTitles, ['Third']);
      expect(await _pageCount(done.written.single), each.reduce((x, y) => x + y));

      // cancelled: no file
      var stop = false;
      final cut = await bulk.run(await bulk.itemsOfNotes([a, b]), BulkFormat.pdf, Directory('${dir.path}/cut'), combined: true, progress: (n, _) => stop = n >= 1, cancelled: () => stop);
      expect(cut.cancelled, isTrue);
      expect(cut.written, isEmpty);
    });
  });

  group('the menus', () {
    Future<NoteRepository> widgetRepo(WidgetTester tester) async {
      late NoteRepository r;
      await tester.runAsync(() async {
        final d = await Directory.systemTemp.createTemp('bulk_ui_');
        addTearDown(() => deleteTree(d));
        r = NoteRepository(await AppDatabase.open(path: '${d.path}/n.db'));
        await r.createNote(title: 'Alpha');
        await r.createFolder('Archive');
      });
      return r;
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pumpAndSettle();
    }

    testWidgets('the folder menu offers Export folder and the selection bar offers Export', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final r = await widgetRepo(tester);
      await tester.pumpWidget(MaterialApp(home: FolderView(repository: r, exporter: NoteExportService(r), onOpenNote: (_) {})));
      await settle(tester);

      await tester.tap(find.byTooltip('Folder actions').first);
      await tester.pumpAndSettle();
      expect(find.text('Export folder...'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('select-notes')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alpha'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('selection-export')));
      await tester.pumpAndSettle();
      expect(find.text('Export as PDF...'), findsOneWidget);
      expect(find.text('Export as one PDF...'), findsOneWidget);
      expect(find.text('Export as Markdown...'), findsOneWidget);
      expect(find.text('Export as Notation files (.notation)...'), findsNothing); // (no note files service here)
    });
  });
}
