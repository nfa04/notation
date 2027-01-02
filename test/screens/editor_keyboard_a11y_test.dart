import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../close_editor.dart';

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key, {List<LogicalKeyboardKey> held = const []}) async {
  for (final h in held) {
    await tester.sendKeyDownEvent(h);
  }
  await tester.sendKeyEvent(key);
  for (final h in held.reversed) {
    await tester.sendKeyUpEvent(h);
  }
}

bool _inCanvas(FocusNode? node) {
  if (node == null) return false;
  var found = false;
  node.context?.visitAncestorElements((e) {
    if (e.widget.runtimeType.toString() == '_CanvasKeyboardArea') found = true;
    return !found;
  });
  return found;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.textBoxes[0] = [
        TextBoxWidgetModel(id: 'A', position: const Offset(100, 100), size: const Size(200, 0), initialText: 'First'),
        TextBoxWidgetModel(id: 'B', position: const Offset(100, 300), size: const Size(200, 0), initialText: 'Second'),
      ];
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(
      home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, shortcuts: ShortcutService.inMemory(mac: false)),
    ));
    await settleEditor(tester);
    final pageTop = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(pageTop + const Offset(700, 850));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_inCanvas(FocusManager.instance.primaryFocus), isTrue);
  }

  testWidgets('Tab exits the canvas past the last object and Shift+Tab exits before the first', (tester) async {
    await open(tester);

    // Tab through First -> Second, then Tab past Second exits the canvas.
    await _press(tester, LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 50));
    expect(_inCanvas(FocusManager.instance.primaryFocus), isTrue);

    await _press(tester, LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 50));
    expect(_inCanvas(FocusManager.instance.primaryFocus), isTrue);

    await _press(tester, LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 50));
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(_inCanvas(FocusManager.instance.primaryFocus), isFalse);

    // Wait past the double-tap window so tapping back onto the canvas focuses it without creating a text box.
    await tester.pump(const Duration(milliseconds: 600));
    final pageTop = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(pageTop + const Offset(700, 850));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_inCanvas(FocusManager.instance.primaryFocus), isTrue);

    await _press(tester, LogicalKeyboardKey.tab, held: [LogicalKeyboardKey.shiftLeft]);
    await tester.pump(const Duration(milliseconds: 50));
    expect(_inCanvas(FocusManager.instance.primaryFocus), isTrue);

    await _press(tester, LogicalKeyboardKey.tab, held: [LogicalKeyboardKey.shiftLeft]);
    await tester.pump(const Duration(milliseconds: 50));
    expect(_inCanvas(FocusManager.instance.primaryFocus), isTrue);

    await _press(tester, LogicalKeyboardKey.tab, held: [LogicalKeyboardKey.shiftLeft]);
    await tester.pump(const Duration(milliseconds: 50));
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(_inCanvas(FocusManager.instance.primaryFocus), isFalse);

    await tester.pump(const Duration(seconds: 1));
    await closeEditor(tester);
  });

  testWidgets('Escape with no selection moves focus cleanly instead of dropping to null', (tester) async {
    await open(tester);

    await _press(tester, LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 50));

    final after = FocusManager.instance.primaryFocus;
    expect(after, isNotNull);
    expect(after is FocusScopeNode, isFalse);
    expect(_inCanvas(after), isFalse);

    await tester.pump(const Duration(seconds: 1));
    await closeEditor(tester);
  });
}
