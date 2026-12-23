import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/navigation_requests.dart';
import 'package:notes/search/search_query.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'support/fake_model.dart';

const _area = Rect.fromLTRB(150, 300, 450, 320);

const _reply = 'EXPLAIN: About a cat.\nREMEMBER: It sat.\nQUOTE: sat on the mat\nQUESTION: Where?\nA: On the mat\nB: On the roof\nANSWER: A\nWHY: It says so.';

void main() {
  setUpAll(AppDatabase.initFfi);

  Future<(NoteRepository, String)> open(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      await repo.settings.set('index_handwriting', '0');
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i <= 20; i++) Offset(150 + i * 15.0, 300 + (i.isEven ? 0 : 20))])];
      await repo.saveNote(note);
      await repo.text.saveInkText(id, [const InkText(key: 'k', page: 0, text: 'the cat sat on the mat and then it slept', bounds: _area)], {'k'});
    });
    final nav = NavigationRequests();
    addTearDown(nav.dispose);
    nav.requestCoach(id);
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, navigation: nav, ai: AiService(providers: [FakeModel(_reply)]))));
    await settleEditor(tester);
    await letRead(tester, 1500);
    expect(nav.coachFor(id), isNull);
    return (repo, id);
  }

  testWidgets('stands beside the pages, lights the quoted writing and keeps it only when asked', (tester) async {
    final (repo, id) = await open(tester, const Size(1600, 1400));
    expect(find.byKey(const ValueKey('coach-side-resize')), findsOneWidget);
    expect(find.text('About a cat.'), findsOneWidget);
    expect(find.byKey(const ValueKey('coach-lit')), findsOneWidget);
    var note = (await tester.runAsync(() async => (await repo.loadNote(id))!))!;
    expect(note.highlights[0] ?? const [], isEmpty);

    await tester.tap(find.byKey(const ValueKey('coach-option-0')));
    await letRead(tester, 300);
    expect(find.byKey(const ValueKey('coach-verdict')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('coach-keep')));
    await letRead(tester, 2500);
    note = (await tester.runAsync(() async => (await repo.loadNote(id))!))!;
    expect(note.highlights[0]!.single.rect, _area);

    await tester.tap(find.byKey(const ValueKey('coach-close')));
    await letRead(tester, 300);
    expect(find.byKey(const ValueKey('coach')), findsNothing);
    expect(find.byKey(const ValueKey('coach-lit')), findsNothing);
    await closeEditor(tester);
  });

  testWidgets('on a narrow screen it is a dock below the page, which stays in sight', (tester) async {
    await open(tester, const Size(420, 900));
    expect(find.byKey(const ValueKey('coach-resize')), findsOneWidget);
    expect(find.byKey(const ValueKey('coach-lit')), findsOneWidget);
    expect(tester.getTopLeft(find.byKey(const ValueKey('coach-panel'))).dy, greaterThan(300));
    await closeEditor(tester);
  });
}
