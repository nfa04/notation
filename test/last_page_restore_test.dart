import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DrawingStroke _stroke() => DrawingStroke(
  color: Colors.black,
  width: 3,
  points: [const Offset(100, 100), const Offset(200, 200)],
);

ScrollableState? _findPageScroll(WidgetTester tester) {
  for (final e in find.byType(Scrollable).evaluate()) {
    final s = (e as StatefulElement).state as ScrollableState;
    if (s.position.axisDirection == AxisDirection.down && s.position.maxScrollExtent > 500) {
      return s;
    }
  }
  return null;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('remembers last viewed page and auto-scrolls there on reopen', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote(title: 'Multi-page');
      final note = (await repo.loadNote(id))!;
      for (var i = 0; i < 5; i++) {
        note.strokes[i] = [_stroke()];
      }
      await repo.saveNote(note);
    });

    Future<void> settle() async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo)));
    await settle();

    // Scroll down to page 3 (index 2).
    final pageScroll = _findPageScroll(tester);
    expect(pageScroll, isNotNull);
    pageScroll!.position.jumpTo(pageScroll.position.maxScrollExtent * 0.55);
    await tester.pumpAndSettle();
    expect(pageScroll.position.pixels, greaterThan(100));

    // Close the editor so dispose() persists the page.
    await tester.pumpWidget(const SizedBox());
    await settle();
    final saved = await tester.runAsync(() => repo.settings.get('note_page_$id'));
    expect(int.tryParse(saved ?? ''), greaterThan(0));

    // Reopen the note without specifying initialPage: should auto-scroll back near the saved page.
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: UniqueKey(), noteId: id, repository: repo)));
    await settle();

    final reopenedScroll = _findPageScroll(tester);
    expect(reopenedScroll, isNotNull);
    expect(reopenedScroll!.position.pixels, greaterThan(100));

    // Explicit initialPage overrides the saved page.
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: UniqueKey(), noteId: id, repository: repo, initialPage: 1)));
    await settle();

    final explicitScroll = _findPageScroll(tester);
    expect(explicitScroll, isNotNull);
    expect(explicitScroll!.position.pixels, lessThan(reopenedScroll.position.pixels));

    await tester.pumpWidget(const SizedBox());
  });
}
