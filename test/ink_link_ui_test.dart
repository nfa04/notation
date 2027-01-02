import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/ink_link.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('lassoed writing is linked to a note, a tap in the select mode opens it, and taking the step back removes the link', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late NoteRepository repo;
    late String id, target;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      await repo.settings.set('index_handwriting', '0');
      await repo.settings.set('pdf_handwriting_text', '0');
      id = await repo.createNote(title: 'Here');
      target = await repo.createNote(title: 'Algebra notes');
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [
        DrawingStroke(id: 'w1', color: Colors.black, width: 3, points: [for (var i = 0; i < 8; i++) Offset(200 + i * 8.0, 300 + (i.isEven ? 0 : 100))]),
        DrawingStroke(id: 'w2', color: Colors.black, width: 3, points: [for (var i = 0; i < 8; i++) Offset(280 + i * 8.0, 300 + (i.isEven ? 0 : 100))]),
      ];
      await repo.saveNote(note);
    });
    final opened = <String>[];
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, onOpenNote: opened.add)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'));
    await tester.pumpAndSettle();
    final pageTop = tester.getTopLeft(find.byType(CustomScrollView));
    final left = (1600 - 57 - 800) / 2;
    Offset at(double x, double y) => Offset(left + x, tester.getTopLeft(find.byType(CustomScrollView)).dy + 16 + y); // (the bars differ from mode to mode)
    expect(pageTop.dy, greaterThan(0));
    final lasso = await tester.startGesture(at(150, 250), kind: PointerDeviceKind.touch);
    for (final p in [at(150, 250), at(400, 250), at(400, 450), at(150, 450), at(150, 255)]) {
      await lasso.moveTo(p);
      await tester.pump();
    }
    await lasso.up();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('link-from-ink')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300))); // (the list of notes is read)
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ink-link-save')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('ink-link-save'))).onPressed, isNull, reason: 'no note chosen yet');
    await tester.tap(find.byKey(const ValueKey('ink-link-pick-note')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Algebra notes'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ink-link-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ink-links-0')), findsOneWidget, reason: 'the linked ink is marked');

    // (select mode: a tap on the writing opens the note)
    await tester.tap(find.text('Select'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Eraser (drawings only)'), findsNothing, reason: 'the select mode');
    await tester.tapAt(at(272, 350));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
    await tester.pumpAndSettle();
    expect(opened, [target]);

    // taking the step back takes the link off
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ink-links-0')), findsNothing);
    await tester.tap(find.text('Select'));
    await tester.pumpAndSettle();
    await tester.tapAt(at(272, 350));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
    await tester.pumpAndSettle();
    expect(opened, [target], reason: 'no link, nothing opens');

    await tester.pump(const Duration(seconds: 12));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a link to a web address asks before it opens', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      await repo.settings.set('index_handwriting', '0');
      await repo.settings.set('pdf_handwriting_text', '0');
      id = await repo.createNote(title: 'Here');
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [
        DrawingStroke(id: 'w1', color: Colors.black, width: 3, points: [for (var i = 0; i < 8; i++) Offset(200 + i * 8.0, 300 + (i.isEven ? 0 : 14))], inkLink: const InkLink.web('https://example.org/x')),
      ];
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    final pageTop = tester.getTopLeft(find.byType(CustomScrollView));
    final left = (1600 - 57 - 800) / 2;
    await tester.tapAt(Offset(left + 226, pageTop.dy + 16 + 307));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('https://example.org/x'), findsOneWidget);
    expect(find.byKey(const ValueKey('ink-link-open-web')), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 12));
  });
}
