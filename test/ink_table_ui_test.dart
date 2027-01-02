import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notes/ink/ink_recognizer.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/selection_more.dart';

/// A reader that says what the id of the first stroke of a cell says (`w-<row>-<column>`), or fails for the cell `w-1-1`.
class CellReader extends InkRecognizer {
  @override
  Future<String> recognize(List<DrawingStroke> strokes) async {
    final id = strokes.first.id;
    if (id == 'w-1-1') throw StateError('unreadable');
    return 'T$id';
  }

  @override
  HandwritingStatus get status => HandwritingStatus.installed;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  int get sizeMb => 1;
  @override
  Future<void> load() async {}
  @override
  Future<void> install() async {}
  @override
  Future<void> remove() async {}
}

void main() {
  setUpAll(AppDatabase.initFfi);

  DrawingStroke line(Offset a, Offset b) => DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i <= 8; i++) a + (b - a) * (i / 8)]);

  for (final replace in [false, true]) {
    testWidgets('a hand-drawn grid is made a table (${replace ? 'replacing the drawing' : 'beside it'}), and taking it back restores the page', (tester) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late NoteRepository repo;
      late String id;
      late List<DrawingStroke> drawn;
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        await repo.settings.set('index_handwriting', '0');
        await repo.settings.set('pdf_handwriting_text', '0');
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        // a 2 x 3 grid at (100, 200), slightly slanted, with a word in each cell
        drawn = [
          for (var r = 0; r <= 2; r++) line(Offset(96, 200.0 + r * 70), Offset(470, 206.0 + r * 70)),
          for (var c = 0; c <= 3; c++) line(Offset(100.0 + c * 120, 196), Offset(104.0 + c * 120, 345)),
          for (var r = 0; r < 2; r++)
            for (var c = 0; c < 3; c++)
              DrawingStroke(
                id: 'w-$r-$c',
                color: const Color(0xFF000000),
                width: 3,
                points: [for (var i = 0; i < 6; i++) Offset(125.0 + c * 120 + i * 8, 225.0 + r * 70 + (i.isEven ? 0 : 10))],
              ),
        ];
        note.strokes[0] = drawn;
        await repo.saveNote(note);
      });

      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, handwriting: CellReader())));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Draw'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'));
      await tester.pumpAndSettle();
      final pageTop = tester.getTopLeft(find.byType(CustomScrollView));
      final left = (1600 - 57 - 800) / 2;
      Offset at(double x, double y) => Offset(left + x, pageTop.dy + 16 + y);
      final lasso = await tester.startGesture(at(60, 150), kind: PointerDeviceKind.touch);
      for (final p in [at(60, 150), at(520, 150), at(520, 400), at(60, 400), at(60, 155)]) {
        await lasso.moveTo(p);
        await tester.pump();
      }
      await lasso.up();
      await tester.pumpAndSettle();
      await openSelectionMore(tester);
      expect(find.byKey(const ValueKey('table-from-ink')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('table-from-ink')));
      await tester.pumpAndSettle();
      expect(find.textContaining('2 rows and 3 columns'), findsOneWidget);
      if (replace) {
        await tester.tap(find.byKey(const ValueKey('ink-table-replace')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const ValueKey('ink-table-make')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));

      var note = (await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        return (await repo.loadNote(id))!;
      }))!;
      final boxes = note.textBoxes[0]!;
      expect(boxes.length, 1);
      final text = boxes.single.controller.text;
      expect(text.split('\n').first, '| Tw-0-0 | Tw-0-1 | Tw-0-2 |');
      expect(text.split('\n').last, '| Tw-1-0 |  | Tw-1-2 |', reason: 'the cell that could not be read is left empty');
      expect(find.textContaining('1 cells could not be read'), findsOneWidget);
      if (replace) {
        expect(note.strokes[0] ?? const [], isEmpty);
        expect(boxes.single.position.dx, closeTo(96, 8));
      } else {
        expect(note.strokes[0]!.length, drawn.length);
        expect(boxes.single.position.dx, greaterThan(470));
      }

      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      note = (await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        return (await repo.loadNote(id))!;
      }))!;
      expect(note.textBoxes[0] ?? const [], isEmpty, reason: 'one undo takes the table away');
      expect(note.strokes[0]!.map((s) => s.id).toList(), drawn.map((s) => s.id).toList(), reason: 'and brings the drawing back, in its order');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a selection without a grid does not offer the table', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      await repo.settings.set('index_handwriting', '0');
      await repo.settings.set('pdf_handwriting_text', '0');
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [for (var i = 0; i < 4; i++) line(Offset(100, 200.0 + i * 20), Offset(300, 215.0 + i * 25))];
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, handwriting: CellReader())));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'));
    await tester.pumpAndSettle();
    final pageTop = tester.getTopLeft(find.byType(CustomScrollView));
    final left = (1600 - 57 - 800) / 2;
    Offset at(double x, double y) => Offset(left + x, pageTop.dy + 16 + y);
    final lasso = await tester.startGesture(at(60, 150), kind: PointerDeviceKind.touch);
    for (final p in [at(60, 150), at(400, 150), at(400, 400), at(60, 400), at(60, 155)]) {
      await lasso.moveTo(p);
      await tester.pump();
    }
    await lasso.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delete-selection')), findsOneWidget);
    expect(find.byKey(const ValueKey('table-from-ink')), findsNothing);
    await tester.pump(const Duration(seconds: 12));
  });
}
