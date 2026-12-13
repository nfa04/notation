import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DrawingStroke _stroke() => DrawingStroke(
  color: Colors.black,
  width: 3,
  points: [for (var i = 0; i < 20; i++) Offset(100.0 + i * 5, 300.0 + i)],
);

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets(
    'the buttons beside a page move it up and down and delete it',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late NoteRepository repo;
      late String id;
      await tester.runAsync(() async {
        repo = NoteRepository(
          await AppDatabase.open(path: inMemoryDatabasePath),
        );
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        note.strokes[0] = [_stroke()];
        note.strokes[1] = [_stroke(), _stroke()];
        await repo.saveNote(note);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: FixedPageNoteEditor(noteId: id, repository: repo),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();

      Future<Map<int, int>> saved() async {
        await tester.pump(
          const Duration(seconds: 1),
        ); // the note is saved a moment after a change
        return tester
            .runAsync(() async {
              await Future<void>.delayed(const Duration(milliseconds: 300));
              final n = (await repo.loadNote(id))!;
              return {
                for (final e in n.strokes.entries)
                  if (e.value.isNotEmpty) e.key: e.value.length,
              };
            })
            .then((v) => v!);
      }

      expect(await saved(), {0: 1, 1: 2});
      expect(tester.widget<IconButton>(find.byKey(const ValueKey('page-up-0'))).onPressed, isNull); // nothing above the first page

      await tester.tap(find.byKey(const ValueKey('page-down-0')));
      await tester.pumpAndSettle();
      expect(await saved(), {0: 2, 1: 1});

      await tester.tap(find.byKey(const ValueKey('page-up-1')));
      await tester.pumpAndSettle();
      expect(await saved(), {0: 1, 1: 2});

      await tester.tap(find.byKey(const ValueKey('page-delete-0')));
      await tester.pumpAndSettle();
      expect(await saved(), {0: 2});
    },
  );

  testWidgets('deleting the last written page stays deleted once saved', (tester) async {
    tester.view.physicalSize = const Size(1600, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [_stroke()];
      note.strokes[1] = [_stroke(), _stroke()];
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('page-delete-1')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    final left = await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final n = (await repo.loadNote(id))!;
      return {for (final e in n.strokes.entries) if (e.value.isNotEmpty) e.key: e.value.length};
    });
    expect(left, {0: 1});
  });
}
