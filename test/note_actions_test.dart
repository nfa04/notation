import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/dashboard_view.dart';
import 'package:notes/screens/folder_view.dart';
import 'package:notes/screens/note_actions.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

NoteSummary _note({int lock = 0, bool favorite = false}) => NoteSummary(id: 'n1', title: 'Algebra', updatedAt: DateTime(2026), isPdf: false, folderId: null, themeImage: null, favorite: favorite, lockMode: lock);

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('the menu holds the same entries in the same order, and a locked note only the safe ones', (tester) async {
    late NoteRepository repo;
    await tester.runAsync(() async => repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath)));
    final actions = NoteActions(repository: repo, onOpenNote: (_) {}, onChanged: () {}, onSelect: (_) {});
    expect(actions.actionsOf(_note()), [NoteAction.open, NoteAction.star, NoteAction.select, NoteAction.rename, NoteAction.move, NoteAction.property, NoteAction.transcript, NoteAction.trash]);
    expect(actions.actionsOf(_note(lock: 1)), [NoteAction.open, NoteAction.star, NoteAction.select, NoteAction.move, NoteAction.trash]);
    expect(NoteActions.labelOf(NoteAction.star, _note(favorite: true)), 'Remove from favourites');
    expect(NoteActions.labelOf(NoteAction.trash, _note(), narrow: true), 'Move to trash');
  });

  Future<NoteRepository> open(WidgetTester tester) async {
    late NoteRepository repo;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      await repo.createNote(title: 'Algebra');
    });
    return repo;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
    await tester.pumpAndSettle();
  }

  Set<String> labels(WidgetTester tester) => {
        for (final k in tester.widgetList<PopupMenuItem<NoteAction>>(find.byType(PopupMenuItem<NoteAction>))) (k.child as dynamic).data as String,
      };

  testWidgets('the dashboard card and the folder row offer the same menu, and Rename works from it', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = await open(tester);

    await tester.pumpWidget(MaterialApp(home: DashboardView(repository: repo, onOpenNote: (_) {})));
    await settle(tester);
    await tester.tap(find.byTooltip('Note actions'));
    await tester.pumpAndSettle();
    final onDashboard = labels(tester);
    expect(onDashboard, containsAll(['Open', 'Rename', 'Move to...', 'Select', 'Delete']));
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await tester.pumpWidget(MaterialApp(home: FolderView(key: UniqueKey(), repository: repo, onOpenNote: (_) {})));
    await settle(tester);
    await tester.tap(find.byTooltip('Note actions'));
    await tester.pumpAndSettle();
    expect(labels(tester), onDashboard);

    // rename from the folder view's menu
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('note-rename-field')), 'Linear algebra');
    await tester.tap(find.byKey(const ValueKey('note-rename-ok')));
    await settle(tester);
    expect(find.text('Linear algebra'), findsOneWidget);
    final notes = await tester.runAsync(() => repo.listNotes());
    expect(notes!.single.title, 'Linear algebra');
  });
}
