import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/editor_handles.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../close_editor.dart';
import 'editor_wet_ink_test.dart' show endSession, openSession, pen, pickDraw;

/// A change from elsewhere while a line is being drawn does not lose the line.
void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('a line of a guest that arrives while the host draws: both are there', (tester) async {
    final s = await openSession(tester);
    final ben = s.ben, benNote = s.benNote, let = s.let;
    await pickDraw(tester);
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0'))) + const Offset(150, 200);
    await tester.sendEventToBinding(pen(PointerDownEvent, origin));
    await tester.pump();
    for (var i = 1; i <= 4; i++) {
      await tester.sendEventToBinding(pen(PointerMoveEvent, origin + Offset(i * 15.0, 0)));
      await let(rounds: 1);
    }
    (benNote.strokes[0] ??= []).add(DrawingStroke(id: 'from-ben', color: Colors.green, width: 3, points: const [Offset(400, 500), Offset(500, 520)]));
    ben.localChanged();
    await let(rounds: 8);
    final state = tester.state<State>(find.byType(FixedPageNoteEditor)) as dynamic;
    List<DrawingStroke> lines() => [for (final l in (state.debugStrokesPerPage as Map<int, List<DrawingStroke>>).values) ...l];
    expect(lines().map((l) => l.id), contains('from-ben'), reason: 'the line of the guest came while the pen was down');
    for (var i = 5; i <= 8; i++) {
      await tester.sendEventToBinding(pen(PointerMoveEvent, origin + Offset(i * 15.0, 0)));
      await let(rounds: 1);
    }
    await tester.sendEventToBinding(pen(PointerUpEvent, origin + const Offset(120, 0)));
    await tester.pump();
    await let(rounds: 8);
    expect(lines(), hasLength(2));
    expect(benNote.strokes.values.expand((l) => l), hasLength(2), reason: 'and the guest got the line of the host');
    await endSession(tester, s);
  });

  testWidgets('a newer copy of the note that arrives while a line is drawn: the line is not lost', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote(title: 'Reload');
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await settleEditor(tester);
    await pickDraw(tester);
    final state = tester.state<State>(find.byType(FixedPageNoteEditor));
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0'))) + const Offset(150, 200);
    await tester.sendEventToBinding(pen(PointerDownEvent, origin));
    await tester.pump();
    for (var i = 1; i <= 4; i++) {
      await tester.sendEventToBinding(pen(PointerMoveEvent, origin + Offset(i * 15.0, 0)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    // the pen rests long enough for the half line to be saved, and something else then writes a newer copy
    await tester.pump(const Duration(seconds: 1));
    await letRead(tester, 400);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final note = (await repo.loadNote(id))!;
      note.title = 'Renamed elsewhere';
      await repo.saveNote(note);
    });
    (state as StoreRefreshable).refreshFromStore().ignore();
    await letRead(tester, 600);
    for (var i = 5; i <= 8; i++) {
      await tester.sendEventToBinding(pen(PointerMoveEvent, origin + Offset(i * 15.0, 0)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.sendEventToBinding(pen(PointerUpEvent, origin + const Offset(120, 0)));
    await tester.pump(const Duration(seconds: 1));
    await letRead(tester, 800);
    double width(DrawingStroke l) => l.points.last.dx - l.points.first.dx;
    final shownLines = [for (final l in ((state as dynamic).debugStrokesPerPage as Map<int, List<DrawingStroke>>).values) ...l];
    expect(shownLines, hasLength(1), reason: 'the line on the screen');
    expect(width(shownLines.single), greaterThan(100), reason: 'all of it');
    final stored = (await tester.runAsync(() => repo.loadNote(id)))!.strokes.values.expand((l) => l).toList();
    expect(stored.where((l) => width(l) > 100), isNotEmpty, reason: 'and in the database');
    await closeEditor(tester);
  });
}
