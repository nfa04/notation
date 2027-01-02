import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/citations.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/ink/ink_clusters.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/navigation/navigation_requests.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'ink_prefetch_test.dart' show FakeReader, word;
import 'support/fake_model.dart';

const _area = Rect.fromLTRB(150, 300, 450, 320);

void main() {
  setUpAll(AppDatabase.initFfi);

  test('a quote of handwriting is found among the readings of its page only', () {
    const rows = [InkText(key: 'a', page: 0, text: 'the cat sat on\nthe mat', bounds: _area), InkText(key: 'b', page: 1, text: 'another line', bounds: _area)];
    expect(citedInk(rows, 0, 'sat on the mat')?.key, 'a');
    expect(citedInk(rows, null, 'another line')?.key, 'b');
    expect(citedInk(rows, 1, 'sat on the mat'), isNull);
    expect(citedInk(rows, 0, ''), isNull);
  });

  testWidgets('a cited passage of handwriting is outlined where its strokes lie, for a moment', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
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
      await repo.text.saveInkText(id, [const InkText(key: 'k', page: 0, text: 'the cat sat on the mat', bounds: _area)], {'k'});
    });
    final nav = NavigationRequests();
    addTearDown(nav.dispose);
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, navigation: nav, ai: AiService(providers: [FakeModel()]))));
    await settleEditor(tester);
    expect(find.byKey(const ValueKey('cited-outline')), findsNothing);

    nav.go(AtCitation(id, 0, 'cat sat on the mat'));
    await letRead(tester, 500);
    final outline = find.byKey(const ValueKey('cited-outline'));
    expect(outline, findsOneWidget);
    final positioned = tester.widget<Positioned>(find.ancestor(of: outline, matching: find.byType(Positioned)).first);
    expect(Rect.fromLTWH(positioned.left!, positioned.top!, positioned.width!, positioned.height!), _area.inflate(6));
    expect(nav.pending<AtCitation>(id), isNull);

    await tester.pump(const Duration(seconds: 3));
    expect(outline, findsNothing);
    await closeEditor(tester);
  });

  testWidgets('Edit in "What the AI read" asks what the writing says and keeps it as a correction', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      await repo.settings.set('index_handwriting', '1');
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      final strokes = word('a', 100, 100);
      note.strokes[0] = strokes;
      await repo.saveNote(note);
      final bounds = clusterStrokes(0, strokes).single.bounds;
      await repo.text.saveInkText(id, [InkText(key: InkCluster.keyOf(strokes), page: 0, text: 'lambda is two', bounds: bounds)], {InkCluster.keyOf(strokes)});
    });
    final nav = NavigationRequests();
    addTearDown(nav.dispose);
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, navigation: nav, handwriting: FakeReader((s) => 'lambda is two'), ai: AiService(providers: [FakeModel()]))));
    await settleEditor(tester);

    nav.go(AtCitation(id, 0, 'lambda is two', correct: true));
    await letRead(tester, 6000);
    final field = find.byKey(const ValueKey('ink-correct-field'));
    expect(field, findsOneWidget);
    await tester.enterText(field, 'lambda is three');
    await tester.tap(find.byKey(const ValueKey('ink-correct-save')));
    await letRead(tester, 3000);
    await closeEditor(tester);
    final kept = (await tester.runAsync(() => repo.text.inkTexts(id)))!;
    expect((kept.single.text, kept.single.corrected), ('lambda is three', true));
    expect(kept.single.correctedAt, greaterThan(0));
  });
}
