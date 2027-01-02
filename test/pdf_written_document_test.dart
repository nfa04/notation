import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/export_scene.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/undo_stack.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_model.dart';
import 'support/native_libs.dart';
import 'support/temp_dir.dart';
import 'close_editor.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('the written document of a note from a PDF is on the first page added after the PDF', () {
    expect(documentPageOf(isBlank: true, infinite: false, nativePages: const {}, pageCount: 1), 0);
    expect(documentPageOf(isBlank: true, infinite: true, nativePages: const {}, pageCount: 1), isNull);
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {}, pageCount: 3), isNull, reason: 'no page was added');
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {1}, pageCount: 3), isNull, reason: 'a page added in between is no page after the PDF');
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {3, 4}, pageCount: 5), 3);
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {0, 4}, pageCount: 5), 4);
    // the page the note keeps for it wins while it is one of its notebook pages
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {1}, pageCount: 3, kept: 1), 1);
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {3, 4}, pageCount: 5, kept: 4), 4);
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {3}, pageCount: 5, kept: 2), isNull, reason: 'a PDF page is no place for it');
    expect(documentPageOf(isBlank: true, infinite: false, nativePages: const {}, pageCount: 1, kept: 3), 0, reason: 'a notebook has it first');
  });

  test('steps joined are taken back and done again as one', () {
    final stack = UndoStack();
    final done = <String>[];
    void step(String name) => stack.push(UndoStep(() => done.remove(name), () => done.add(name)));
    done.add('a');
    step('a');
    final mark = stack.mark;
    done.add('b');
    step('b');
    done.add('c');
    step('c');
    stack.joinSince(mark);
    expect(stack.undo(), isTrue);
    expect(done, ['a']);
    expect(stack.redo(), isTrue);
    expect(done, ['a', 'b', 'c']);
    stack.undo();
    stack.undo();
    expect(done, isEmpty);
    expect(stack.canUndo, isFalse);
  });

  test('the page kept for the document is saved and goes into the note file', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    final id = await repo.createNote(title: 'Lecture');
    final note = (await repo.loadNote(id))!
      ..pdfName = 'a.pdf'
      ..pdfPath = '/nowhere/a.pdf'
      ..pdfPageCount = 3
      ..nativePages = {1}
      ..documentPage = 1;
    await repo.saveNote(note);
    expect((await repo.loadNote(id))!.documentPage, 1);
    final parsed = decodeNoteFile(encodeNoteFile(NoteFileParts(NoteData(id: 'n', nativePages: {1}, documentPage: 1))));
    expect(parsed.note.documentPage, 1);
  });

  // needs PDFium, which only a built app bundles (see pdf_page_loader_test.dart)
  final pdfium = pdfiumLibrary();

  /// A note made from a PDF of [pdfPages] pages, the last [added] of them pages added after it.
  Future<(NoteRepository, String, Directory)> pdfNote(WidgetTester tester, {int pdfPages = 2, int added = 1}) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    late NoteRepository repo;
    late String id;
    late Directory dir;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('pwd_');
      final doc = pw.Document();
      for (var i = 0; i < pdfPages + added; i++) {
        doc.addPage(pw.Page(build: (_) => i < pdfPages ? pw.Text('slide ${i + 1}', style: const pw.TextStyle(fontSize: 30)) : pw.SizedBox()));
      }
      final file = File('${dir.path}/slides.pdf')..writeAsBytesSync(await doc.save());
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote(title: 'Lecture');
      final note = (await repo.loadNote(id))!;
      note.pdfName = 'slides.pdf';
      note.pdfPath = file.path;
      note.pdfPageCount = pdfPages + added;
      note.nativePages = {for (var i = pdfPages; i < pdfPages + added; i++) i};
      await repo.saveNote(note);
    });
    addTearDown(() => deleteTree(dir));
    return (repo, id, dir);
  }

  Future<void> settle(WidgetTester tester, [bool Function()? done]) async {
    for (var i = 0; i < 40 && !(done?.call() ?? false); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets('a summary put "on a page of its own" in a note from a PDF goes after the PDF, and the third mode follows the page in view',
      skip: !pdfium.existsSync(), (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (repo, id, _) = await pdfNote(tester);
    final model = FakeModel()..respond = (_) => 'Cells divide.';
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [model]))));
    await settle(tester, () => find.byKey(const ValueKey('mode-edit-pdf-label')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('mode-edit-pdf-label')), findsOneWidget, reason: 'on the first page of the PDF');

    await tester.ensureVisible(find.byKey(const ValueKey('assistant-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('assistant-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('assistant-tab-made')));
    for (var n = 0; n < 40 && find.byKey(const ValueKey('generated-make-summary')).evaluate().isEmpty; n++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const ValueKey('generated-make-summary')));
    final makeSummary = find.byKey(const ValueKey('note-ai-make-summary')); // (the length is chosen first, then the summary is made)
    for (var i = 0; i < 40 && makeSummary.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(makeSummary);
    final add = find.byKey(const ValueKey('note-ai-add-text'));
    await settle(tester, () => add.evaluate().isNotEmpty);
    await tester.tap(add);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('add-target-page')));
    await settle(tester, () => find.byKey(const ValueKey('mode-document-label')).evaluate().isNotEmpty);

    await tester.pump(const Duration(seconds: 2));
    final saved = (await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return repo.loadNote(id);
    }))!;
    expect(saved.documentText, '## Summary\n\nCells divide.\n');
    expect(saved.textBoxes.values.expand((b) => b), isEmpty, reason: 'no text box on a page of the PDF');
    expect(find.byKey(const ValueKey('mode-document-label')), findsOneWidget, reason: 'the screen went to the summary, after the PDF');
    expect(find.textContaining('Cells divide.', findRichText: true), findsWidgets, reason: 'drawn on the page after the PDF');

    // the third mode there writes the document; back on the PDF it is the PDF's again
    await tester.tap(find.byKey(const ValueKey('mode-document-label')));
    await settle(tester);
    expect(find.byKey(const ValueKey('mode-document-label')), findsOneWidget);
    final list = find.byType(Scrollable).first;
    await tester.drag(list, const Offset(0, 6000));
    await settle(tester, () => find.byKey(const ValueKey('mode-edit-pdf-label')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('mode-edit-pdf-label')), findsOneWidget);
  });

  Future<void> summarise(WidgetTester tester, String target) async {
    await tester.ensureVisible(find.byKey(const ValueKey('assistant-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('assistant-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('assistant-tab-made')));
    for (var n = 0; n < 40 && find.byKey(const ValueKey('generated-make-summary')).evaluate().isEmpty; n++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const ValueKey('generated-make-summary')));
    final makeSummary = find.byKey(const ValueKey('note-ai-make-summary')); // (the length is chosen first, then the summary is made)
    for (var i = 0; i < 40 && makeSummary.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(makeSummary);
    final add = find.byKey(const ValueKey('note-ai-add-text'));
    await settle(tester, () => add.evaluate().isNotEmpty);
    await tester.tap(add);
    await settle(tester);
    await tester.tap(find.byKey(ValueKey(target)));
    await settle(tester, () => find.byKey(const ValueKey('mode-document-label')).evaluate().isNotEmpty);
    await tester.pump(const Duration(seconds: 2));
  }

  Future<NoteData> saved(WidgetTester tester, NoteRepository repo, String id) async {
    await tester.pump(const Duration(seconds: 2));
    return (await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return repo.loadNote(id);
    }))!;
  }

  testWidgets('a summary does not cover handwriting on the page after the PDF: it gets a page of its own, and one undo takes both back',
      skip: !pdfium.existsSync(), (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (repo, id, _) = await pdfNote(tester);
    await tester.runAsync(() async {
      final note = (await repo.loadNote(id))!;
      note.strokes[2] = [DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i < 12; i++) Offset(100.0 + i * 10, 200)])];
      await repo.saveNote(note);
    });
    final model = FakeModel()..respond = (_) => 'Cells divide.';
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [model]))));
    await settle(tester, () => find.byKey(const ValueKey('mode-edit-pdf-label')).evaluate().isNotEmpty);
    await summarise(tester, 'add-target-document');

    var note = await saved(tester, repo, id);
    expect(note.pdfPageCount, 4, reason: 'a page was added after the one with the drawing');
    expect(note.nativePages, {2, 3});
    expect(note.documentPage, 3);
    expect(note.documentText, '## Summary\n\nCells divide.\n', reason: 'no page break before it');
    expect(note.strokes[2], hasLength(1), reason: 'the drawing stays where it was');

    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await settle(tester);
    note = await saved(tester, repo, id);
    expect(note.documentText, '', reason: 'the text went with the page');
    expect(note.pdfPageCount, 3);
    expect(note.nativePages, {2});
  });

  testWidgets('the page with the written document can be moved in a note from a PDF, and the document goes with it',
      skip: !pdfium.existsSync(), (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (repo, id, _) = await pdfNote(tester);
    await tester.runAsync(() async {
      final note = (await repo.loadNote(id))!..documentText = 'My own words.\n';
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await settle(tester, () => find.byKey(const ValueKey('mode-edit-pdf-label')).evaluate().isNotEmpty);
    // to the last page (the document's), and up one: the PDF's last page comes after it
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -20000));
    await settle(tester, () => find.byKey(const ValueKey('mode-document-label')).evaluate().isNotEmpty);
    await tester.tap(find.byKey(const ValueKey('pages-menu')));
    await settle(tester);
    await tester.tap(find.text('Move page up'));
    await settle(tester);
    final note = await saved(tester, repo, id);
    expect(note.nativePages, {1});
    expect(note.documentPage, 1, reason: 'the document went with its page, not to the page after the PDF (there is none now)');
    expect(note.documentText, 'My own words.\n');
  });

  testWidgets('a summary for a PDF with no page after it adds that page', skip: !pdfium.existsSync(), (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (repo, id, _) = await pdfNote(tester, added: 0);
    final model = FakeModel()..respond = (_) => 'Cells divide.';
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [model]))));
    await settle(tester, () => find.byKey(const ValueKey('mode-edit-pdf-label')).evaluate().isNotEmpty);

    await tester.ensureVisible(find.byKey(const ValueKey('assistant-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('assistant-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('assistant-tab-made')));
    for (var n = 0; n < 40 && find.byKey(const ValueKey('generated-make-summary')).evaluate().isEmpty; n++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const ValueKey('generated-make-summary')));
    final makeSummary = find.byKey(const ValueKey('note-ai-make-summary')); // (the length is chosen first, then the summary is made)
    for (var i = 0; i < 40 && makeSummary.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(makeSummary);
    final add = find.byKey(const ValueKey('note-ai-add-text'));
    await settle(tester, () => add.evaluate().isNotEmpty);
    await tester.tap(add);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('add-target-document')));
    await settle(tester, () => find.byKey(const ValueKey('mode-document-label')).evaluate().isNotEmpty);
    await tester.pump(const Duration(seconds: 2));
    // (the page is written in the background: looked for until it is saved, up to 20 s on a slow machine)
    var saved = (await tester.runAsync<NoteData?>(() => repo.loadNote(id)))!;
    for (var i = 0; i < 200 && (saved.pdfPageCount != 3 || saved.documentText.isEmpty); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
      saved = (await tester.runAsync<NoteData?>(() => repo.loadNote(id)))!;
    }
    expect(saved.pdfPageCount, 3, reason: 'a page was added after the two of the PDF');
    expect(saved.nativePages, {2});
    expect(saved.documentText, '## Summary\n\nCells divide.\n');
    expect(saved.textBoxes.values.expand((b) => b), isEmpty);
    await letRead(tester, 1000); // (where the summary came from is written after the save, and the Made tab reads again)
    await closeEditor(tester);
  });

  testWidgets('a page added between the pages of the PDF can hold the written document: the mode button says Document there and the document is kept on it',
      skip: !pdfium.existsSync(), (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (repo, id, _) = await pdfNote(tester, pdfPages: 3, added: 0);
    await tester.runAsync(() async {
      final note = (await repo.loadNote(id))!..nativePages = {1};
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await settle(tester, () => find.byKey(const ValueKey('mode-edit-pdf-label')).evaluate().isNotEmpty);
    // down to the added page (the second), where the button is the document's, and back up to the PDF's
    final list = find.byType(Scrollable).first;
    for (var i = 0; i < 12 && find.byKey(const ValueKey('mode-document-label')).evaluate().isEmpty; i++) {
      await tester.drag(list, const Offset(0, -400));
      await settle(tester);
    }
    expect(find.byKey(const ValueKey('mode-document-label')), findsOneWidget, reason: 'on a page added between the PDF\'s pages');
    await tester.tap(find.byKey(const ValueKey('mode-document-label')));
    await settle(tester);
    expect(find.byKey(const ValueKey('mode-document-label')), findsOneWidget);
    final note = await saved(tester, repo, id);
    expect(note.documentPage, 1, reason: 'the empty document is written on the page in view');
    expect(note.nativePages, {1});
  });
}
