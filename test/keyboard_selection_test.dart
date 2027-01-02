import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/shortcuts/key_combo.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';

const _ctrl = LogicalKeyboardKey.controlLeft;
const _shift = LogicalKeyboardKey.shiftLeft;

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key, {List<LogicalKeyboardKey> held = const []}) async {
  for (final h in held) {
    await tester.sendKeyDownEvent(h);
  }
  await tester.sendKeyEvent(key);
  for (final h in held.reversed) {
    await tester.sendKeyUpEvent(h);
  }
}

/// The keys that act on the selection: arrows move it (1, Shift: 10), Delete deletes, Tab walks through the objects of the page,
/// Escape lets go; none of them while a text is being typed in; which keys is set in [ShortcutService]; and Tab goes through the
/// toolbars and the work surface as places of their own.
void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;
  late ShortcutService service;

  Iterable<SemanticsNode> walk(SemanticsNode from) sync* {
    yield from;
    final children = <SemanticsNode>[];
    from.visitChildren((c) {
      children.add(c);
      return true;
    });
    for (final c in children) {
      yield* walk(c);
    }
  }

  // ignore: deprecated_member_use
  String? selectedLabel(WidgetTester tester) => walk(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!).where((n) => n.label.startsWith('Selected')).map((n) => n.label).firstOrNull;

  Future<void> open(WidgetTester tester, {void Function(ShortcutService)? configure}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      // reading order: A (top right), the rectangle, B (middle left); the line is handwriting, which Tab leaves out
      note.textBoxes[0] = [
        TextBoxWidgetModel(id: 'B', position: const Offset(100, 400), size: const Size(200, 0), initialText: 'The end'),
        TextBoxWidgetModel(id: 'A', position: const Offset(450, 100), size: const Size(200, 0), initialText: 'Start here'),
      ];
      note.strokes[0] = [
        DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i < 20; i++) Offset(100.0 + i * 4, 700 + (i.isEven ? 0 : 10))]),
        DrawingStroke(id: 'rect', color: const Color(0xFF000000), width: 3, fill: Colors.red, points: const [Offset(100, 200), Offset(200, 200), Offset(200, 260), Offset(100, 260), Offset(100, 200)]),
      ];
      await repo.saveNote(note);
    });
    service = ShortcutService.inMemory(mac: false);
    configure?.call(service);
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, shortcuts: service)));
    await settleEditor(tester);
    // a press on the empty page: the work surface has the keyboard, nothing is selected
    final pageTop = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(pageTop + const Offset(700, 850));
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Saves now and reads the note back.
  Future<dynamic> saved(WidgetTester tester) async {
    await _press(tester, LogicalKeyboardKey.keyS, held: [_ctrl]);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    return tester.runAsync(() => repo.loadNote(id));
  }

  Offset boxAt(dynamic note, String name) => (note.textBoxes[0] as List<TextBoxWidgetModel>).firstWhere((b) => b.id == name).position;
  Offset rectAt(dynamic note) => (note.strokes[0] as List<DrawingStroke>).firstWhere((s) => s.id == 'rect').points.first;

  Future<void> tab(WidgetTester tester, {bool back = false}) async {
    await _press(tester, LogicalKeyboardKey.tab, held: back ? [_shift] : const []);
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1)); // (what the keys left to do a moment later)
    await closeEditor(tester);
  }

  bool inCanvas(FocusNode n) {
    var found = false;
    n.context?.visitAncestorElements((e) {
      if (e.widget.runtimeType.toString() == '_CanvasKeyboardArea') found = true;
      return !found;
    });
    return found;
  }

  bool inToolbar(FocusNode n) {
    var found = false;
    n.context?.visitAncestorElements((e) {
      if (e.widget is AppBar || e.widget.key == const ValueKey('bottom-toolbar')) found = true;
      return !found;
    });
    return found;
  }

  testWidgets('Tab walks through the objects of the page in reading order and exits at the ends', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester);
    expect(selectedLabel(tester), isNull);
    await tab(tester);
    expect(selectedLabel(tester), 'Selected text box, top right of page 1'); // A
    await tab(tester);
    expect(selectedLabel(tester), 'Selected shape, top left of page 1'); // the rectangle
    await tab(tester);
    expect(selectedLabel(tester), 'Selected text box, middle left of page 1'); // B
    await tab(tester);
    expect(selectedLabel(tester), isNull); // exits past the last object
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(inCanvas(FocusManager.instance.primaryFocus!), isFalse);

    await tester.pump(const Duration(milliseconds: 600));
    final pageTop = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(pageTop + const Offset(700, 850));
    await tester.pump(const Duration(milliseconds: 100));
    expect(inCanvas(FocusManager.instance.primaryFocus!), isTrue);

    await tab(tester);
    expect(selectedLabel(tester), 'Selected text box, top right of page 1'); // A
    await _press(tester, LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 100));
    expect(selectedLabel(tester), isNull);
    expect(inCanvas(FocusManager.instance.primaryFocus!), isTrue);

    await tab(tester, back: true);
    expect(selectedLabel(tester), 'Selected text box, middle left of page 1'); // B
    await tab(tester, back: true);
    expect(selectedLabel(tester), 'Selected shape, top left of page 1'); // the rectangle
    await tab(tester, back: true);
    expect(selectedLabel(tester), 'Selected text box, top right of page 1'); // A
    await tab(tester, back: true);
    expect(selectedLabel(tester), isNull); // exits before the first object
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(inCanvas(FocusManager.instance.primaryFocus!), isFalse);

    await finish(tester);
    handle.dispose();
  });

  testWidgets('arrows move a selected drawing by 1 and with Shift by 10, one press is one step to take back', (tester) async {
    await open(tester);
    await tab(tester);
    await tab(tester); // the rectangle
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await tester.pump();
    var note = await saved(tester);
    expect(rectAt(note), const Offset(101, 200));
    await _press(tester, LogicalKeyboardKey.arrowDown, held: [_shift]);
    await tester.pump();
    note = await saved(tester);
    expect(rectAt(note), const Offset(101, 210));
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await tester.pump();
    note = await saved(tester);
    expect(rectAt(note), const Offset(100, 209));
    await _press(tester, LogicalKeyboardKey.keyZ, held: [_ctrl]);
    await tester.pump();
    note = await saved(tester);
    expect(rectAt(note), const Offset(100, 210), reason: 'one undo takes back one press');
    await _press(tester, LogicalKeyboardKey.keyZ, held: [_ctrl]);
    await _press(tester, LogicalKeyboardKey.keyZ, held: [_ctrl]);
    await _press(tester, LogicalKeyboardKey.keyZ, held: [_ctrl]);
    await tester.pump();
    note = await saved(tester);
    expect(rectAt(note), const Offset(100, 200));
    await finish(tester);
  });

  testWidgets('arrows move a selected text box, a run of presses is one step, and Delete deletes it and undo brings it back', (tester) async {
    await open(tester);
    await tab(tester); // A
    for (var i = 0; i < 3; i++) {
      await _press(tester, LogicalKeyboardKey.arrowRight);
    }
    await _press(tester, LogicalKeyboardKey.arrowDown, held: [_shift]);
    await tester.pump();
    var note = await saved(tester);
    expect(boxAt(note, 'A'), const Offset(453, 110));
    await _press(tester, LogicalKeyboardKey.keyZ, held: [_ctrl]); // (the run is one step)
    await tester.pump();
    note = await saved(tester);
    expect(boxAt(note, 'A'), const Offset(450, 100));

    await tab(tester); // the rectangle
    await tab(tester); // B
    await _press(tester, LogicalKeyboardKey.delete);
    await tester.pump();
    note = await saved(tester);
    expect((note.textBoxes[0] as List).length, 1);
    await _press(tester, LogicalKeyboardKey.keyZ, held: [_ctrl]);
    await tester.pump();
    note = await saved(tester);
    expect((note.textBoxes[0] as List).length, 2);
    expect(boxAt(note, 'B'), const Offset(100, 400));
    await finish(tester);
  });

  testWidgets('Delete deletes a selected drawing and undo restores it', (tester) async {
    await open(tester);
    await tab(tester);
    await tab(tester); // the rectangle
    await _press(tester, LogicalKeyboardKey.backspace);
    await tester.pump();
    var note = await saved(tester);
    expect((note.strokes[0] as List).length, 1);
    await _press(tester, LogicalKeyboardKey.keyZ, held: [_ctrl]);
    await tester.pump();
    note = await saved(tester);
    expect((note.strokes[0] as List).length, 2);
    await finish(tester);
  });

  testWidgets('a keyboard move updates what a screen reader is told of the selection', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester);
    await tab(tester);
    await tab(tester);
    await tab(tester); // B, at the left
    expect(selectedLabel(tester), 'Selected text box, middle left of page 1');
    for (var i = 0; i < 10; i++) {
      await _press(tester, LogicalKeyboardKey.arrowRight, held: [_shift]);
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(selectedLabel(tester), 'Selected text box, centre of page 1');
    await finish(tester);
    handle.dispose();
  });

  testWidgets('a press of an arrow key does not build the editor', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await open(tester);
    await tab(tester);
    await tab(tester); // the rectangle
    var editorBuilds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element is StatefulElement && element.state.runtimeType.toString() == '_FixedPageNoteEditorState') editorBuilds++;
    };
    for (var i = 0; i < 6; i++) {
      await _press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump();
    }
    debugOnRebuildDirtyWidget = null;
    expect(editorBuilds, 0);
    await finish(tester);
  });

  testWidgets('the keys do nothing while a text box is being typed in', (tester) async {
    await open(tester);
    final pageTop = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(pageTop + const Offset(470, 112)); // opens box A for writing
    await tester.pump(const Duration(milliseconds: 200));
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.arrowDown, held: [_shift]);
    await _press(tester, LogicalKeyboardKey.delete);
    await _press(tester, LogicalKeyboardKey.backspace);
    await tester.pump(const Duration(milliseconds: 100));
    final note = await saved(tester);
    expect(boxAt(note, 'A'), const Offset(450, 100));
    expect((note.textBoxes[0] as List).length, 2);
    await finish(tester);
  });

  testWidgets('the keys do nothing while the title is being typed in', (tester) async {
    await open(tester);
    await tab(tester);
    await tab(tester); // the rectangle is selected
    await tester.tap(find.byType(TextField).first); // the title
    await tester.pump(const Duration(milliseconds: 200));
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.delete);
    await tester.pump(const Duration(milliseconds: 100));
    final note = await saved(tester);
    expect(rectAt(note), const Offset(100, 200));
    expect((note.strokes[0] as List).length, 2);
    await finish(tester);
  });

  testWidgets('a key the person chose moves the selection, and the usual one does not', (tester) async {
    await open(tester, configure: (s) => s.setBindings('edit.nudgeRight', [KeyCombo(LogicalKeyboardKey.keyD)]));
    await tab(tester);
    await tab(tester); // the rectangle
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await tester.pump();
    var note = await saved(tester);
    expect(rectAt(note), const Offset(100, 200));
    await _press(tester, LogicalKeyboardKey.keyD);
    await tester.pump();
    note = await saved(tester);
    expect(rectAt(note), const Offset(101, 200));
    await finish(tester);
  });

  testWidgets('Tab goes through the toolbar and then the work surface as places of their own', (tester) async {
    await open(tester);
    // (the tap on the page put the focus on the work surface: start from the top again)
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    final order = <String>[];
    for (var i = 0; i < 80; i++) {
      await tab(tester);
      final focused = FocusManager.instance.primaryFocus;
      if (focused == null) continue;
      final where = inCanvas(focused) ? 'canvas' : inToolbar(focused) ? 'toolbar' : 'other';
      if (order.isEmpty || order.last != where) order.add(where);
      if (where == 'canvas') break;
    }
    expect(order.first, 'toolbar');
    expect(order.last, 'canvas', reason: 'Tab from the toolbar reaches the work surface: $order');
    // on the work surface Tab walks through the objects (nothing is selected yet: the first)
    await tab(tester);
    expect(inCanvas(FocusManager.instance.primaryFocus!), isTrue);
    // Escape lets go of the selection, and with nothing selected it moves focus out of the work surface to the next control
    await _press(tester, LogicalKeyboardKey.escape);
    await _press(tester, LogicalKeyboardKey.escape);
    await tester.pump();
    final after = FocusManager.instance.primaryFocus;
    expect(after, isNotNull);
    expect(after is FocusScopeNode, isFalse);
    expect(inCanvas(after!), isFalse);
    // (the margin beside the page is a place of its own after the work surface: Tab goes through it and on to the toolbar)
    var back = inToolbar(after);
    for (var i = 0; i < 20 && !back; i++) {
      await tab(tester);
      final now = FocusManager.instance.primaryFocus!;
      expect(inCanvas(now), isFalse, reason: 'Tab goes on from the work surface, not back into it');
      back = inToolbar(now);
    }
    expect(back, isTrue, reason: 'Tab comes back to the toolbar');
    await finish(tester);
  });
}
