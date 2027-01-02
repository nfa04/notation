import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/markdown/live_markdown.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A real Ctrl+Z (key events, through the app's early key handler of [ShortcutService]) in a text box that is being edited: the
/// handler leaves the key to the text field while the field has something to take back, and takes it itself (the note's undo, which
/// covers the text of boxes) where the field has nothing: the typing that came first in a box, which the field's history starts after.
void main() {
  setUpAll(AppDatabase.initFfi);

  Future<(Finder, TextEditingController)> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'a', position: const Offset(100, 200), initialText: 'first')];
      await repo.saveNote(note);
    });
    final service = ShortcutService.inMemory(mac: false);
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, shortcuts: service)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(origin + const Offset(130, 215));
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate((w) => w is EditableText && w.controller is LiveMarkdownController);
    return (field, tester.widget<EditableText>(field).controller);
  }

  Future<void> ctrlZ(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  testWidgets('Ctrl+Z takes back the first edit made in a text box', (tester) async {
    final (field, controller) = await open(tester);
    await tester.enterText(field, 'first and more');
    await tester.pump(const Duration(milliseconds: 700));
    expect(controller.text, 'first and more');
    await ctrlZ(tester);
    expect(controller.text, 'first');
  });

  testWidgets('Ctrl+Z takes back the last of several edits made in a text box', (tester) async {
    final (field, controller) = await open(tester);
    await tester.enterText(field, 'first and more');
    await tester.pump(const Duration(milliseconds: 700));
    await tester.enterText(field, 'first and more words');
    await tester.pump(const Duration(milliseconds: 700));
    await ctrlZ(tester);
    expect(controller.text, 'first and more');
  });
}
