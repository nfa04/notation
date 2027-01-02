import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A gesture on the selection, the guides or the symmetry handle must not build the whole editor again at every pointer move.
void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;
  var editorBuilds = 0;
  var allBuilds = 0;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [
        DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i < 20; i++) Offset(300.0 + i * 4, 300.0 + (i.isEven ? 0 : 10))]),
      ];
      await repo.saveNote(note);
    });
    await tester.runAsync(() => repo.settings.set('draw_bar_more', '1'));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
  }

  void count() {
    editorBuilds = 0;
    allBuilds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      allBuilds++;
      if (element is StatefulElement && element.state.runtimeType.toString() == '_FixedPageNoteEditorState') editorBuilds++;
    };
  }

  Future<void> pull(WidgetTester tester, Offset from, Offset step, int n) async {
    final g = await tester.startGesture(from, kind: PointerDeviceKind.touch);
    // (the first moves tell a drag from a tap)
    await g.moveTo(from + step * 4);
    await tester.pump();
    count();
    for (var i = 5; i < 5 + n; i++) {
      await g.moveTo(from + step * i.toDouble());
      await tester.pump();
    }
    debugOnRebuildDirtyWidget = null;
    await g.up();
    await tester.pumpAndSettle();
  }

  testWidgets('resizing a selection: the editor is not built again for each move', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await open(tester);
    await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'));
    await tester.pumpAndSettle();
    final pageTop = tester.getTopLeft(find.byType(CustomScrollView));
    final left = (1600 - 57 - 800) / 2;
    Offset at(double x, double y) => Offset(left + x, pageTop.dy + 16 + y);
    final lasso = await tester.startGesture(at(280, 280), kind: PointerDeviceKind.touch);
    for (final p in [at(280, 280), at(400, 280), at(400, 340), at(280, 340), at(280, 285)]) {
      await lasso.moveTo(p);
      await tester.pump();
    }
    await lasso.up();
    await tester.pump();
    expect(find.byKey(const ValueKey('resize-br')), findsOneWidget);
    await pull(tester, tester.getCenter(find.byKey(const ValueKey('resize-br'))), const Offset(1, 0.3), 60);
    // ignore: avoid_print
    print('RESIZE 60 moves: editor builds $editorBuilds, element builds $allBuilds');
    expect(editorBuilds, 0);
    await tester.pump(const Duration(seconds: 3));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
  });

  testWidgets('the symmetry handle and a vanishing point: no build of the editor for each move', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await open(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('symmetry-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symmetry-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symmetry-leftRight')));
    await tester.pumpAndSettle();
    await pull(tester, tester.getCenter(find.byKey(const ValueKey('symmetry-handle'))), const Offset(1, 0.5), 60);
    // ignore: avoid_print
    print('SYMMETRY 60 moves: editor builds $editorBuilds, element builds $allBuilds');
    expect(editorBuilds, 0);
    await tester.ensureVisible(find.byKey(const ValueKey('guides-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guides-picker')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('guide-perspective-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guide-perspective-1')));
    await tester.pumpAndSettle();
    await pull(tester, tester.getCenter(find.byKey(const ValueKey('vanishing-0'))), const Offset(1, 0.5), 60);
    // ignore: avoid_print
    print('VANISHING 60 moves: editor builds $editorBuilds, element builds $allBuilds');
    expect(editorBuilds, 0);
  });
}
