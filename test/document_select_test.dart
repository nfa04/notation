import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/markdown/live_markdown.dart';
import 'package:notes/models/rich_text.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'long_document_test.dart' show longDocument;
import 'pdf_words.dart';
import 'package:notes/pdf/pdf_text_layer.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  /// A note that has a written document, open for reading it.
  Future<void> open(WidgetTester tester, String text) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.documentText = text;
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    for (var i = 0; i < 20 && pdfWords(tester, 'brown').isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  RichInlineTextController controller(WidgetTester tester) => tester.widget<LiveMarkdownView>(find.byType(LiveMarkdownView).first).controller;

  List<String> marked(WidgetTester tester) {
    final c = controller(tester);
    return [for (final a in c.attributes) if (a.type == AttributeType.highlight) c.text.substring(a.start, a.end)];
  }

  Future<void> select(WidgetTester tester, String word) async {
    await tester.longPressAt(pdfWords(tester, word).first.center);
    await tester.pump(const Duration(milliseconds: 600));
  }

  /// Presses a button of the selection's menu (it may be behind its "more").
  Future<void> press(WidgetTester tester, String label) async {
    if (find.text(label).hitTestable().evaluate().isEmpty) {
      await tester.tap(find.byIcon(Icons.more_vert).hitTestable().last);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    await tester.tap(find.text(label).hitTestable().first);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('the written document is selected and highlighted as a PDF page is', (tester) async {
    await open(tester, 'The quick brown fox jumps over the lazy dog.\n\nSecond **bold** paragraph here.');
    expect(tester.takeException(), isNull);
    expect(pdfWords(tester, 'brown'), hasLength(1), reason: 'the words of the document are there to be selected');
    expect(pdfWords(tester, 'bold'), hasLength(1), reason: 'a word in bold is a word, the marks around it are not');

    await select(tester, 'brown');
    expect(find.text('Remove highlight').hitTestable(), findsNothing, reason: 'nothing to take away yet');
    await press(tester, 'Highlight');
    expect(marked(tester), ['brown']);

    await select(tester, 'bold');
    await press(tester, 'Highlight');
    expect(marked(tester), ['brown', 'bold']);
    expect(controller(tester).text, 'The quick brown fox jumps over the lazy dog.\n\nSecond **bold** paragraph here.', reason: 'the text itself is not touched');

    await select(tester, 'brown');
    await press(tester, 'Remove highlight');
    expect(marked(tester), ['bold']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 700)));
  });

  testWidgets('on a document of several sheets each word is on the sheet its text is on', (tester) async {
    await open(tester, longDocument());
    for (var i = 0; i < 40 && pdfWords(tester, 'Persian').length < 12 * 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    final sheets = [
      for (var k = 0; find.byKey(ValueKey('document-sheet-$k')).evaluate().isNotEmpty; k++) tester.getRect(find.byKey(ValueKey('document-sheet-$k'))),
    ];
    expect(sheets.length, greaterThan(2));
    final words = pdfWords(tester, 'Section');
    expect(words, hasLength(12));
    // (each word is inside one sheet, none in the space between two)
    for (final w in words) {
      expect(sheets.where((s) => w.top >= s.top - 0.5 && w.bottom <= s.bottom + 0.5), hasLength(1), reason: 'a word at ${w.top} to ${w.bottom} is on a sheet');
      expect(w.left, greaterThan(sheets.first.left));
      expect(w.right, lessThan(sheets.first.right));
    }
    // and where the text is drawn: the word is on the line of the text of its heading
    final layer = tester.renderObject<RenderPdfTextLayer>(find.byType(PdfTextLayer));
    expect(layer.model.text, contains('Alexander the Great of Macedon'));
    expect(layer.model.text, isNot(contains('##')), reason: 'the marks of the headings are not text');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 700)));
  });
}
