import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DrawingStroke _letter(double x, double base) => DrawingStroke(color: const Color(0xFF000000), width: 2, points: [
      for (var i = 0; i <= 8; i++) Offset(x + 8.0 * i / 8, base - 14 * math.sin(math.pi * i / 8)),
    ]);

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('neaten levels the selected writing in one step, and undo gives the points back exactly', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    List<List<Offset>> before = [];
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      // two words of two letters whose baselines are 12 apart
      note.strokes[0] = [_letter(300, 300), _letter(312, 300), _letter(350, 312), _letter(362, 312)];
      before = [for (final s in note.strokes[0]!) List.of(s.points)];
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'));
    await tester.pumpAndSettle();
    final pageTop = tester.getTopLeft(find.byType(CustomScrollView));
    final left = (1600 - 57 - 800) / 2;
    Offset at(double x, double y) => Offset(left + x, pageTop.dy + 16 + y);
    final lasso = await tester.startGesture(at(280, 270), kind: PointerDeviceKind.touch);
    for (final p in [at(280, 270), at(400, 270), at(400, 340), at(280, 340), at(280, 275)]) {
      await lasso.moveTo(p);
      await tester.pump();
    }
    await lasso.up();
    await tester.pump();

    Future<List<List<Offset>>> saved() async {
      await tester.pump(const Duration(seconds: 3));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      return [for (final s in (await tester.runAsync(() => repo.loadNote(id)))!.strokes[0]!) List.of(s.points)];
    }

    final original = await saved();
    await tester.tap(find.byKey(const ValueKey('neaten-selection')));
    await tester.pump();
    final after = await saved();
    expect(after.length, before.length);
    double base(List<Offset> p) => p.map((q) => q.dy).reduce(math.max);
    expect(after[2].first, isNot(before[2].first), reason: 'the points moved');
    expect((base(after[2]) - base(after[0])).abs(), lessThan(1), reason: 'both words stand on one line now');

    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pump();
    final undone = await saved();
    for (var i = 0; i < before.length; i++) {
      expect(undone[i], original[i], reason: 'stroke $i is back exactly');
    }
    await tester.pump(const Duration(seconds: 1));
  });
}
