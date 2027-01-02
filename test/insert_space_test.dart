import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/painters/canvas_painters.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late NoteRepository repo;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('settings');
      repo = NoteRepository(db);
      id = await repo.createNote();
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
  }

  List<DrawingStroke> strokes() {
    final paint = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is InkLayerPainter);
    return {for (final p in paint.evaluate()) ...((p.widget as CustomPaint).painter as InkLayerPainter).strokes}.toList();
  }

  double topOf(DrawingStroke s) => s.points.map((p) => p.dy).reduce((a, b) => a < b ? a : b);

  Offset onPage(WidgetTester tester, Offset p) => tester.getTopLeft(find.byKey(const ValueKey('page-0'))) + p;

  Future<void> drag(WidgetTester tester, Offset a, Offset b) async {
    final g = await tester.createGesture();
    await g.down(onPage(tester, a));
    for (var i = 1; i <= 12; i++) {
      await g.moveTo(onPage(tester, Offset.lerp(a, b, i / 12)!));
    }
    await g.up();
    await tester.pumpAndSettle();
  }

  /// Three boxes: one above y = 300, one crossing it, one below.
  Future<void> drawBoxes(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR); // (rectangle)
    await tester.pumpAndSettle();
    await drag(tester, const Offset(100, 100), const Offset(300, 200));
    await drag(tester, const Offset(100, 250), const Offset(300, 400));
    await drag(tester, const Offset(100, 450), const Offset(300, 550));
  }

  testWidgets('dragging down from a line moves what is below it, live, and one undo takes it all back', (tester) async {
    await open(tester);
    await drawBoxes(tester);
    expect(strokes(), hasLength(3));
    final before = [for (final s in strokes()) topOf(s)];
    await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('insert-space-button')), findsOneWidget);
    final g = await tester.createGesture();
    await g.down(onPage(tester, const Offset(500, 300)));
    for (var i = 1; i <= 5; i++) {
      await g.moveBy(const Offset(0, 20));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('gap-guide')), findsOneWidget, reason: 'the line and the arrow show while dragging');
    // (live: the lowest box is already moved before the pen is lifted)
    expect([for (final s in strokes()) topOf(s)], [before[0], before[1], before[2] + 100]);
    await g.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('gap-guide')), findsNothing);
    expect([for (final s in strokes()) topOf(s)], [before[0], before[1], before[2] + 100], reason: 'one that crosses the line stays');
    // undo: one step puts it back
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect([for (final s in strokes()) topOf(s)], before);
    await closeEditor(tester);
  });

  testWidgets('dragging up takes space out but never moves anything above the line', (tester) async {
    await open(tester);
    await drawBoxes(tester);
    final before = [for (final s in strokes()) topOf(s)];
    await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
    await tester.pumpAndSettle();
    final g = await tester.createGesture();
    await g.down(onPage(tester, const Offset(500, 420)));
    for (var i = 1; i <= 10; i++) {
      await g.moveBy(const Offset(0, -30)); // (300 up: far more than the 30 there is between the line and the box)
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    final after = [for (final s in strokes()) topOf(s)];
    expect(after[0], before[0]);
    expect(after[1], before[1]);
    expect(after[2], closeTo(420, 0.01), reason: 'the box stops at the line');
    await closeEditor(tester);
  });
}
