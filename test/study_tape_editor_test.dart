import 'package:flutter/material.dart';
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

  List<DrawingStroke> tapes() => [for (final s in strokes()) if (s.isTape) s];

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

  Future<void> tap(WidgetTester tester, Offset at) async {
    final g = await tester.createGesture();
    await g.down(onPage(tester, at));
    await g.up();
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(const ValueKey('study-tape-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('dragging with the tape tool lays a strip, a tap peels it and puts it back, hide all and show all do it for the page', (tester) async {
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('study-tape-button')));
    await tester.pumpAndSettle();
    await drag(tester, const Offset(100, 100), const Offset(300, 140));
    await drag(tester, const Offset(100, 200), const Offset(300, 240));
    expect(tapes(), hasLength(2));
    expect(tapes().every((t) => t.isTape && !t.isPeeled), isTrue);
    expect(tapes().first.tapeArea.width, closeTo(200, 1));

    // a tap on a tape peels it back, another puts it on again
    await tap(tester, const Offset(200, 120));
    expect(tapes().where((t) => t.isPeeled), hasLength(1));
    await tap(tester, const Offset(200, 120));
    expect(tapes().where((t) => t.isPeeled), isEmpty);

    // show all, hide all
    await choose(tester, 'study-tape-show-all');
    expect(tapes().every((t) => t.isPeeled), isTrue);
    await choose(tester, 'study-tape-hide-all');
    expect(tapes().any((t) => t.isPeeled), isFalse);

    // taking back removes the last strip; a tiny drag lays none
    await drag(tester, const Offset(500, 500), const Offset(503, 502));
    expect(tapes(), hasLength(2));
    await closeEditor(tester);
  });
}
