import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('meta undo snapshots structurally share unchanged pages and boxes, and undo/redo restores accurately', (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      id = await repo.createNote(title: 'Multi-page');
      final note = (await repo.loadNote(id))!;
      note.documentText = 'Doc text';
      note.documentSpans = [TextSpanAttribute(start: 0, end: 3, type: AttributeType.bold)];
      note.textBoxes = {
        0: [
          TextBoxWidgetModel(id: 'b0a', position: const Offset(40, 40), initialText: 'alpha'),
          TextBoxWidgetModel(id: 'b0b', position: const Offset(40, 140), initialText: 'beta'),
        ],
        1: [
          TextBoxWidgetModel(id: 'b1', position: const Offset(40, 40), initialText: 'page one'),
        ],
        2: [
          TextBoxWidgetModel(id: 'b2', position: const Offset(40, 40), initialText: 'page two'),
        ],
      };
      note.images = {
        1: [ImageItem(id: 'img1', path: '/tmp/nonexistent.png', position: const Offset(200, 40), size: const Size(80, 60))],
      };
      note.highlights = {
        1: [PdfHighlight(id: 'hl1', rect: const Rect.fromLTWH(10, 10, 50, 20), color: Colors.yellow)],
      };
      await repo.saveNote(note);
    });

    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();

    final state = tester.state(find.byType(FixedPageNoteEditor));
    await tester.runAsync(() => (state as dynamic).ready as Future<void>);
    await tester.pumpAndSettle();
    final page0Before = debugMetaBoxesPage(state, 0);
    final box0bBefore = debugMetaBoxCopy(state, 0, 1);
    final page1Before = debugMetaBoxesPage(state, 1);
    final page2Before = debugMetaBoxesPage(state, 2);
    final img1Before = debugMetaImagesPage(state, 1);
    final hl1Before = debugMetaHighlightsPage(state, 1);
    final docSpansBefore = debugMetaDocumentSpans(state);

    expect(page0Before, isNotNull);
    expect(box0bBefore, isNotNull);
    expect(page1Before, isNotNull);
    expect(page2Before, isNotNull);
    expect(img1Before, isNotNull);
    expect(hl1Before, isNotNull);
    expect(docSpansBefore, isNotNull);

    // Edit only box b0a on page 0.
    final boxes = (state as dynamic).debugTextBoxesPerPage as Map<int, List<TextBoxWidgetModel>>;
    boxes[0]![0].text = 'alpha edited';
    debugRecordEditorMeta(state);
    await tester.pump();

    // Page 0 snapshot changed, but unchanged box b0b inside page 0 and all snapshots on pages 1 & 2 were reused.
    expect(identical(debugMetaBoxesPage(state, 0), page0Before), isFalse);
    expect(identical(debugMetaBoxCopy(state, 0, 1), box0bBefore), isTrue);
    expect(identical(debugMetaBoxesPage(state, 1), page1Before), isTrue);
    expect(identical(debugMetaBoxesPage(state, 2), page2Before), isTrue);
    expect(identical(debugMetaImagesPage(state, 1), img1Before), isTrue);
    expect(identical(debugMetaHighlightsPage(state, 1), hl1Before), isTrue);
    expect(identical(debugMetaDocumentSpans(state), docSpansBefore), isTrue);

    // Undo restores page 0 without disturbing pages 1 & 2.
    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pump();
    expect(boxes[0]![0].text, 'alpha');
    expect(boxes[0]![1].text, 'beta');
    expect(boxes[1]![0].text, 'page one');
    expect(boxes[2]![0].text, 'page two');

    // Redo reapplies page 0 edit.
    await tester.tap(find.byKey(const ValueKey('redo-any')));
    await tester.pump();
    expect(boxes[0]![0].text, 'alpha edited');
    expect(boxes[1]![0].text, 'page one');
    expect(boxes[2]![0].text, 'page two');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
  });
}
