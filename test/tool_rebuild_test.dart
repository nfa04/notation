import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Picking a colour, a width or another tool must not build the whole editor again: the draw bar and the ring at the pen listen.
void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;
  var editorBuilds = 0;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
  }

  void count() {
    editorBuilds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element is StatefulElement && element.state.runtimeType.toString() == '_FixedPageNoteEditorState') editorBuilds++;
    };
  }

  testWidgets('colour, width, pen, eraser, highlighter and lasso: the editor is not built again', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await open(tester);
    count();
    // a colour
    await tester.tap(find.bySemanticsLabel(RegExp('^Pen colour')).at(2));
    await tester.pumpAndSettle();
    // a width from the menu
    await tester.tap(find.byTooltip('Stroke Size'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Thick (6.0pt)'));
    await tester.pumpAndSettle();
    // pen -> eraser -> pen
    await tester.tap(find.byTooltip('Eraser (drawings only)'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Eraser (drawings only)'));
    await tester.pumpAndSettle();
    // the highlighter on and off, the lasso on and off
    final highlighter = find.byTooltip('Highlighter (see-through, in the chosen colour)');
    if (highlighter.evaluate().isNotEmpty) {
      await tester.tap(highlighter);
      await tester.pumpAndSettle();
      await tester.tap(highlighter);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'));
    await tester.pumpAndSettle();
    debugOnRebuildDirtyWidget = null;
    // ignore: avoid_print
    print('TOOLS colour, width, 2 eraser, 2 highlighter, 2 lasso taps: editor builds $editorBuilds');
    expect(editorBuilds, 0);
    await tester.pump(const Duration(seconds: 3));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
  });
}
