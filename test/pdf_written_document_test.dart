import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/export_scene.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_model.dart';
import 'support/native_libs.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('the written document of a note from a PDF is on the first page added after the PDF', () {
    expect(documentPageOf(isBlank: true, infinite: false, nativePages: const {}, pageCount: 1), 0);
    expect(documentPageOf(isBlank: true, infinite: true, nativePages: const {}, pageCount: 1), isNull);
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {}, pageCount: 3), isNull, reason: 'no page was added');
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {1}, pageCount: 3), isNull, reason: 'a page added in between is no page after the PDF');
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {3, 4}, pageCount: 5), 3);
    expect(documentPageOf(isBlank: false, infinite: false, nativePages: const {0, 4}, pageCount: 5), 4);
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
    await tester.tap(find.byKey(const ValueKey('assistant-make-summary')));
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
    await tester.tap(find.byKey(const ValueKey('assistant-make-summary')));
    final add = find.byKey(const ValueKey('note-ai-add-text'));
    await settle(tester, () => add.evaluate().isNotEmpty);
    await tester.tap(add);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('add-target-document')));
    await settle(tester, () => find.byKey(const ValueKey('mode-document-label')).evaluate().isNotEmpty);
    await tester.pump(const Duration(seconds: 2));
    final saved = (await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return repo.loadNote(id);
    }))!;
    expect(saved.pdfPageCount, 3, reason: 'a page was added after the two of the PDF');
    expect(saved.nativePages, {2});
    expect(saved.documentText, '## Summary\n\nCells divide.\n');
    expect(saved.textBoxes.values.expand((b) => b), isEmpty);
  });
}
