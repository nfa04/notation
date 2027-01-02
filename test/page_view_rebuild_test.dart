import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Scrolling through the pages and zooming must not build the whole editor again at every step: the pages and the page indicator listen
/// to the page view controller instead.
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
      final note = (await repo.loadNote(id))!;
      // (a note of eight pages: the last page that has something on it makes the pages)
      for (final page in [0, 7]) {
        note.strokes[page] = [
          DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i < 20; i++) Offset(300.0 + i * 4, 300.0 + (i.isEven ? 0 : 10))]),
        ];
      }
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
  }

  void count() {
    editorBuilds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element is StatefulElement && element.state.runtimeType.toString() == '_FixedPageNoteEditorState') editorBuilds++;
    };
  }

  // (whichever page is built: they are all as wide)
  final somePage = find.byWidgetPredicate((w) => w.key is ValueKey<String> && RegExp(r'^page-\d+$').hasMatch((w.key! as ValueKey<String>).value)).first;

  testWidgets('scrolling through the pages and zooming build the editor (almost) never', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await open(tester);
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(const Offset(600, 500)));
    await tester.pump();

    final widthAtStart = tester.getSize(somePage).width;
    count();
    for (var i = 0; i < 40; i++) {
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 300)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 500));
    final scrolled = editorBuilds;

    count();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    var widest = 0.0;
    for (var i = 0; i < 20; i++) {
      await tester.sendEventToBinding(mouse.scroll(Offset(0, i < 10 ? -60 : 60)));
      await tester.pump(const Duration(milliseconds: 16));
      if (i == 9) widest = tester.getSize(somePage).width;
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(milliseconds: 500));
    final zoomed = editorBuilds;
    debugOnRebuildDirtyWidget = null;
    // ignore: avoid_print
    print('PAGEVIEW builds: 40 scroll steps $scrolled, 20 zoom steps $zoomed');
    expect(widest, greaterThan(widthAtStart * 1.3), reason: 'the zoom really zoomed the pages');
    expect(scrolled, lessThanOrEqualTo(2));
    expect(zoomed, lessThanOrEqualTo(2));
    await tester.pump(const Duration(seconds: 3));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
  });
}
