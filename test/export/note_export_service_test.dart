import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/automations/automation.dart';
import 'package:notes/automations/automation_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/export/image_export.dart';
import 'package:notes/export/note_export_service.dart';
import 'package:notes/mcp/mcp_notes.dart';
import 'package:notes/mcp/mcp_approvals.dart' show McpKind;
import 'package:notes/mcp/mcp_protocol.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/properties/note_property.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

final _pdfium = File('build/linux/x64/debug/bundle/lib/libpdfium.so');

/// The text of every page of the PDF in [bytes], as a viewer finds it.
Future<List<String>> _pagesOf(List<int> bytes) async {
  final doc = await PdfDocument.openData(bytes is Uint8List ? bytes : Uint8List.fromList(bytes));
  try {
    return [for (final page in doc.pages) (await page.loadStructuredText()).fullText.replaceAll('\r\n', '\n').trim()];
  } finally {
    await doc.dispose();
  }
}

DrawingStroke _line() => DrawingStroke(
      points: [for (var i = 0; i < 12; i++) Offset(100.0 + i * 10, 300 + (i % 3) * 4)],
      color: const Color(0xFF000000),
      width: 3,
    );

void main() {
  setUpAll(AppDatabase.initFfi);
  tearDownAll(() async {
    if (_pdfium.existsSync()) await PdfrxEntryFunctions.instance.stopBackgroundWorker();
  });

  late NoteRepository repo;
  late TaskRepository tasks;
  late Directory dir;
  late NoteExportService service;

  setUp(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['notes', 'folders', 'text_boxes', 'strokes', 'tasks']) {
      await db.delete(t);
    }
    repo = NoteRepository(db);
    tasks = TaskRepository(db);
    dir = await Directory.systemTemp.createTemp('note_export_');
    service = NoteExportService(repo);
  });
  tearDown(() => deleteTree(dir));

  Future<String> notebook(String title, String text, {bool stroke = false}) async {
    final id = await repo.createNote(title: title);
    final note = (await repo.loadNote(id))!;
    note.textBoxes[0] = [TextBoxWidgetModel(id: 'b-$id', position: const Offset(40, 100), size: const Size(300, 60), initialText: text)];
    if (stroke) note.strokes[0] = [_line()];
    await repo.saveNote(note);
    return id;
  }

  Future<void> lock(String id) => repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);

  group('a closed note', () {
    test('is a PDF, with its text in it, and a locked or missing note is refused', () async {
      final id = await notebook('Heaps', 'A binary heap keeps its largest item at the root');
      final out = await service.exportPdf(id);
      expect(String.fromCharCodes(out.bytes.take(4)), '%PDF');
      if (_pdfium.existsSync()) {
        Pdfrx.pdfiumModulePath = _pdfium.absolute.path;
        final pages = await _pagesOf(out.bytes);
        expect(pages, hasLength(1));
        expect(pages.single, contains('binary heap'));
      }
      await lock(id);
      await expectLater(service.exportPdf(id), throwsA(isA<ExportException>()));
      await expectLater(service.exportMarkdown('missing'), throwsA(isA<ExportException>()));
    });

    test('with a long written document is set in pages, not on one tall page', () async {
      final id = await repo.createNote(title: 'Summary');
      final note = (await repo.loadNote(id))!;
      note.documentText = [for (var i = 0; i < 90; i++) 'Paragraph $i of a long summary that fills several pages of the written document.'].join('\n\n');
      await repo.saveNote(note);
      final out = await service.exportPdf(id);
      if (_pdfium.existsSync()) {
        Pdfrx.pdfiumModulePath = _pdfium.absolute.path;
        final pages = await _pagesOf(out.bytes);
        expect(pages.length, greaterThan(1), reason: 'broken into pages');
        expect(pages.first, contains('Paragraph 0 '));
        expect(pages.last, contains('Paragraph 89 '));
      }
    });

    test('of a PDF note with a long written document: the PDF pages first, then the document in pages', () async {
      if (!_pdfium.existsSync()) return;
      Pdfrx.pdfiumModulePath = _pdfium.absolute.path;
      final id = await repo.createNote(title: 'Slides');
      final src = pw.Document();
      for (var i = 0; i < 3; i++) { src.addPage(pw.Page(build: (_) => pw.Text('slide $i'))); }
      src.addPage(pw.Page(build: (_) => pw.SizedBox())); // the page added after the PDF, which the document is on
      final dir = await Directory.systemTemp.createTemp('pdfsum_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/s.pdf')..writeAsBytesSync(await src.save());
      final note = (await repo.loadNote(id))!;
      note.pdfName = 's.pdf'; note.pdfPath = file.path; note.pdfPageCount = 4;
      note.nativePages = {3};
      note.documentText = [for (var i = 0; i < 90; i++) 'Paragraph $i of a long summary that fills several pages of the written document.'].join('\n\n');
      await repo.saveNote(note);
      final pages = await _pagesOf((await service.exportPdf(id)).bytes);
      expect(pages.length, greaterThan(4), reason: '3 PDF pages + several document pages');
      expect(pages[0], contains('slide 0'));
      expect(pages[2], contains('slide 2'));
      expect(pages[3], contains('Paragraph 0 '));
      expect(pages.last, contains('Paragraph 89 '));
      expect(pages.where((p) => p.contains('slide')).length, 3);
    });

    test('is Markdown, and pictures of its pages (a page with no text needs no screen)', () async {
      final id = await notebook('Heaps', 'Some *text*', stroke: true);
      final md = await service.exportMarkdown(id);
      expect(md.extension, 'md');
      expect(String.fromCharCodes(md.bytes), contains('Some *text*'));
      final only = await repo.createNote(title: 'Lines');
      final note = (await repo.loadNote(only))!;
      note.strokes[0] = [_line()];
      await repo.saveNote(note);
      final pictures = await service.exportImages(only, preset: ImagePreset.web);
      expect(pictures, hasLength(1));
      expect(pictures.single.take(4).toList(), [0x89, 0x50, 0x4E, 0x47]);
      final said = await service.writeImagesInto(only, dir.path, ImagePreset.web);
      expect(said, contains(dir.path));
      expect(File('${dir.path}/Lines.png').existsSync(), isTrue);
    });

    test('standalone Markdown export bundles inline document images, rewrites note links to wikilinks, and includes frontmatter', () async {
      final imagesDir = await Directory('${dir.path}/images').create(recursive: true);
      final imgBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
      File('${imagesDir.path}/inline.png').writeAsBytesSync(imgBytes);
      File('${dir.path}/secret.png').writeAsBytesSync([9, 9, 9]);

      final targetId = await notebook('Linear Algebra', 'vectors');
      final id = await repo.createNote(title: 'Main');
      final note = (await repo.loadNote(id))!;
      note.documentText = 'See [LA](note:$targetId#^p1), [Gone](note:missing-id), ![fig](image:inline.png), ![bad](image:../secret.png).';
      await repo.saveNote(note);
      await TagRepository(repo.database).setTags(id, ['maths/linear']);
      await repo.properties.set(id, 'Status', PropertyType.select, 'Done');

      final exportWithDir = NoteExportService(repo, supportDirectory: () async => dir);
      final exported = await exportWithDir.exportMarkdown(id);
      expect(exported.extension, 'zip');
      final zip = ZipDecoder().decodeBytes(exported.bytes);
      final md = String.fromCharCodes(zip.find('Main.md')!.content);
      expect(md, startsWith('---\ntags:\n  - maths/linear\nStatus: Done\n---\n\n# Main\n\n'));
      expect(md, contains('[[Linear Algebra]]'));
      expect(md, contains('[[Gone]]'));
      expect(md, isNot(contains('note:$targetId')));
      expect(md, contains('![fig](images/inline.png)'));
      expect(md, contains('![bad](image:../secret.png)'));
      expect(zip.find('images/inline.png')!.content, imgBytes);
      expect(zip.find('images/secret.png'), isNull);
    });
  });

  group('the same PDF as the editor makes', () {
    Future<String?> viaEditor(WidgetTester tester, String id, String out) async {
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
      await tester.pump();
      final handle = tester.state(find.byType(FixedPageNoteEditor)) as NoteEditorHandle;
      String? problem = 'pending';
      var done = false;
      handle.exportPdfTo(out).then((r) {
        problem = r;
        done = true;
      });
      for (var i = 0; i < 100 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpWidget(const SizedBox());
      return problem;
    }

    testWidgets('a notebook, and a PDF with a text box on it', skip: !_pdfium.existsSync(), (tester) async {
      Pdfrx.pdfiumModulePath = _pdfium.absolute.path;
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late String blank, imported;
      await tester.runAsync(() async {
        blank = await notebook('Book', 'Hello from the notebook', stroke: true);
        final doc = pw.Document();
        doc.addPage(pw.Page(build: (_) => pw.Text('page one of the file', style: const pw.TextStyle(fontSize: 24))));
        doc.addPage(pw.Page(build: (_) => pw.Text('page two of the file', style: const pw.TextStyle(fontSize: 24))));
        final file = File('${dir.path}/a.pdf')..writeAsBytesSync(await doc.save());
        imported = await repo.createNote(title: 'Imported');
        final note = (await repo.loadNote(imported))!;
        note.pdfName = 'a.pdf';
        note.pdfPath = file.path;
        note.pdfPageCount = 2;
        note.textBoxes[1] = [TextBoxWidgetModel(id: 'c1', position: const Offset(60, 300), size: const Size(300, 60), initialText: 'a note on page two')];
        note.strokes[0] = [_line()];
        await repo.saveNote(note);
      });
      for (final id in [blank, imported]) {
        final out = '${dir.path}/$id-editor.pdf';
        expect(await viaEditor(tester, id, out), isNull);
        final made = await tester.runAsync(() async {
          final fromEditor = await _pagesOf(File(out).readAsBytesSync());
          final fromStore = await _pagesOf((await service.exportPdf(id)).bytes);
          return (fromEditor, fromStore);
        });
        expect(made!.$2, made.$1, reason: 'the same pages with the same text, whoever makes the file');
      }
    });

    testWidgets('the document is in the exported PDF in place of the empty page it is on, whoever makes the file', skip: !_pdfium.existsSync(), (tester) async {
      Pdfrx.pdfiumModulePath = _pdfium.absolute.path;
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late String id;
      await tester.runAsync(() async {
        final doc = pw.Document();
        doc.addPage(pw.Page(build: (_) => pw.Text('slide one', style: const pw.TextStyle(fontSize: 24))));
        doc.addPage(pw.Page(build: (_) => pw.SizedBox()));
        final file = File('${dir.path}/s.pdf')..writeAsBytesSync(await doc.save());
        id = await repo.createNote(title: 'Slides');
        final note = (await repo.loadNote(id))!;
        note.pdfName = 's.pdf';
        note.pdfPath = file.path;
        note.pdfPageCount = 2;
        note.nativePages = {1};
        note.documentText = '## Summary\n\nCells divide by mitosis.';
        await repo.saveNote(note);
      });
      final out = '${dir.path}/$id-editor.pdf';
      expect(await viaEditor(tester, id, out), isNull);
      final made = await tester.runAsync(() async => (await _pagesOf(File(out).readAsBytesSync()), await _pagesOf((await service.exportPdf(id)).bytes)));
      for (final pages in [made!.$1, made.$2]) {
        expect(pages.length, 2);
        expect(pages[0], contains('slide one'));
        expect(pages[1], contains('Cells divide by mitosis.'));
      }
    });
  });

  group('an automation', () {
    test('exports a note that is not open: a PDF and pictures, from what is stored', () async {
      // (a page of lines only: text is drawn by widgets, which need the app on screen)
      final id = await repo.createNote(title: 'Closed');
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [_line()];
      await repo.saveNote(note);
      final s = AutomationService(repo, tasks, exporter: service);
      await s.load();
      await s.add(Automation(id: 'p', event: AutomationEvent.noteStale, action: AutomationAction.exportPdf, params: {'dir': '${dir.path}/pdfs'}));
      await s.add(Automation(id: 'i', event: AutomationEvent.noteStale, action: AutomationAction.exportImages, params: {'dir': '${dir.path}/pics', 'preset': 'web'}));
      final said = await s.run(AutomationEvent.noteStale, noteId: id, title: 'Closed');
      await s.pdfsDone;
      expect(said.join(' '), isNot(contains('not open')));
      expect(String.fromCharCodes(File('${dir.path}/pdfs/Closed.pdf').readAsBytesSync().take(4)), '%PDF');
      expect(File('${dir.path}/pics/Closed.png').existsSync(), isTrue);
      s.dispose();
    });
  });

  group('many notes at once', () {
    test('one file each, a locked note is skipped and counted, two with one title do not overwrite each other', () async {
      final a = await notebook('Same', 'first');
      final b = await notebook('Same', 'second');
      final c = await notebook('Secret', 'hidden');
      final d = await notebook('Other', 'third');
      await lock(c);
      final seen = <int>[];
      final done = await service.exportMany([a, b, c, d], 'pdf', Directory('${dir.path}/out'), progress: (n, total) => seen.add(n));
      expect(done.written, hasLength(3));
      expect(done.skippedLocked, 1);
      expect(done.failed, isEmpty);
      expect(Directory('${dir.path}/out').listSync().map((e) => e.path.split(RegExp(r'[/\\]')).last).toSet(), {'Same.pdf', 'Same (2).pdf', 'Other.pdf'});
      expect(done.message, contains('Exported 3 notes'));
      expect(done.message, contains('1 locked note was skipped'));
      expect(seen.last, 4);

      final md = await service.exportMany([a, d], 'markdown', Directory('${dir.path}/md'));
      expect(md.written, hasLength(2));
      expect(File(md.written.first).readAsStringSync(), contains('first'));

      var stop = false;
      final cut = await service.exportMany([a, b, d], 'markdown', Directory('${dir.path}/cut'), progress: (n, _) => stop = n >= 1, cancelled: () => stop);
      expect(cut.cancelled, isTrue);
      expect(cut.written, hasLength(1));
    });
  });

  group('an agent (MCP)', () {
    late McpProtocol protocol;
    String? folder;
    var next = 0;

    setUp(() {
      folder = null;
      final notes = McpNotes(repository: repo, tasks: tasks, exporter: service, exportFolder: () async => folder);
      protocol = McpProtocol(tools: () => notes.tools, canChange: () => true, allowDeletions: () => true);
    });

    Future<(String, bool)> call(Map<String, Object?> args) async {
      final r = await protocol.handle({'jsonrpc': '2.0', 'id': ++next, 'method': 'tools/call', 'params': {'name': 'export_note', 'arguments': args}});
      final result = r!.body['result'] as Map;
      return (((result['content'] as List).single as Map)['text'] as String, result['isError'] == true);
    }

    test('export_note refuses without an export folder, and writes into the one the person chose', () async {
      final id = await notebook('Agent', 'for the agent');
      final (why, failed) = await call({'note_id': id, 'format': 'pdf'});
      expect(failed, isTrue);
      expect(why, contains('No export folder'));
      expect(dir.listSync(), isEmpty, reason: 'nothing is written anywhere by default');

      folder = '${dir.path}/exports';
      final (said, bad) = await call({'note_id': id, 'format': 'markdown'});
      expect(bad, isFalse, reason: said);
      expect(File('${dir.path}/exports/Agent.md').readAsStringSync(), contains('for the agent'));
      final (pdf, bad2) = await call({'note_id': id, 'format': 'pdf'});
      expect(bad2, isFalse, reason: pdf);
      expect(File('${dir.path}/exports/Agent.pdf').existsSync(), isTrue);

      await lock(id);
      final (locked, refused) = await call({'note_id': id, 'format': 'pdf'});
      expect(refused, isTrue);
      expect(locked, contains('locked'));
      final (odd, notAFormat) = await call({'note_id': id, 'format': 'docx'});
      expect(notAFormat, isTrue, reason: odd);
    });

    test('export_note is a write tool', () {
      expect(mcpToolKinds['export_note'], McpKind.write);
    });
  });
}
