import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/bookmark_repository.dart';
import 'package:notes/data/link_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Opening a side panel builds the editor once (its buttons show what is open); dragging the panel's width bar builds it never.
void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late BookmarkRepository bookmarks;
  late LinkRepository links;
  late String id;
  var editorBuilds = 0;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      bookmarks = BookmarkRepository(db);
      links = LinkRepository(db);
      id = await repo.createNote();
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, bookmarks: bookmarks, links: links)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
  }

  void count() {
    editorBuilds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element is StatefulElement && element.state.runtimeType.toString() == '_FixedPageNoteEditorState') editorBuilds++;
    };
  }

  testWidgets('outline: open, drag the width bar 30 times, close', (tester) async {
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await open(tester);
    count();
    await tester.tap(find.byKey(const ValueKey('outline-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('outline-panel')), findsOneWidget);
    final afterOpen = editorBuilds;
    final before = tester.getSize(find.byKey(const ValueKey('outline-panel'))).width;
    final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('outline-resize'))));
    for (var i = 0; i < 30; i++) {
      await gesture.moveBy(const Offset(-4, 0));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    final afterDrag = editorBuilds;
    expect(tester.getSize(find.byKey(const ValueKey('outline-panel'))).width, greaterThan(before + 100));
    await tester.tap(find.byKey(const ValueKey('outline-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('outline-panel')), findsNothing);
    debugOnRebuildDirtyWidget = null;
    // ignore: avoid_print
    print('PANEL builds: open $afterOpen, drag ${afterDrag - afterOpen}, close ${editorBuilds - afterDrag}');
    expect(afterDrag - afterOpen, 0);
    await tester.pump(const Duration(seconds: 3));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
  });
}
