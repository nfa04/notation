import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'ink_prefetch_test.dart' show FakeReader, word;
import 'support/fake_model.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late MasteryRepository mastery;
  late String id;
  FakeModel? model;

  // the line "x = 5" does not follow from "2x = 8"
  final lines = {'a': r'2x + 3 = 11', 'b': r'2x = 8', 'c': r'x = 5'};

  Future<void> open(WidgetTester tester, {bool withAi = false}) async {
    final features = FeatureSettings((k) async => null, (k, v) async {});
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      mastery = MasteryRepository(db);
      await repo.settings.set('index_handwriting', '0');
      await repo.settings.set('pdf_handwriting_text', '0');
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      var y = 300.0;
      note.strokes[0] = [for (final name in lines.keys) ...word(name, 300, y += 30)];
      await repo.saveNote(note);
    });
    model = withAi ? (FakeModel()..respond = (_) => 'What did you do to the left side of the line above?') : null;
    await tester.pumpWidget(MaterialApp(
      home: FixedPageNoteEditor(
        key: ValueKey(id),
        noteId: id,
        repository: repo,
        handwriting: FakeReader((s) => 'x = 1'),
        math: FakeReader((s) => lines[s.first.id[0]]!),
        inkIdle: const Duration(milliseconds: 40),
        features: features,
        masteryLog: mastery,
        ai: withAi ? AiService(providers: [model!]) : null,
      ),
    ));
    await settleEditor(tester);
    await letRead(tester, 900);
    await tester.tap(find.byKey(const ValueKey('math-mark-wrong')));
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, String key) async {
    final f = find.byKey(ValueKey(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
    await closeEditor(tester);
  }

  testWidgets('a wrong line explains itself and gives hints one level at a time; only the last one counts for mastery', (tester) async {
    await open(tester);
    expect(find.byKey(const ValueKey('math-help-why')), findsOneWidget);
    expect(find.byKey(const ValueKey('math-help-ai')), findsNothing, reason: 'no assistant, no button');

    await press(tester, 'math-help-why');
    expect(find.textContaining('The step from line 2 to line 3 is wrong.'), findsOneWidget);
    expect(find.textContaining('solves the line above, but not this line'), findsOneWidget);

    await press(tester, 'math-help-hint');
    expect(find.text('Hint 1 of 3'), findsOneWidget);
    expect(find.text('Hint 2 of 3'), findsNothing);
    await press(tester, 'math-help-hint');
    expect(find.text('Hint 2 of 3'), findsOneWidget);
    expect(find.text('Hint 3 of 3'), findsNothing);
    expect(await tester.runAsync(() => mastery.all()), isEmpty, reason: 'hints 1 and 2 do not count');

    await press(tester, 'math-help-hint');
    expect(find.text('Hint 3 of 3'), findsOneWidget);
    expect(find.byKey(const ValueKey('math-help-hint')), findsNothing, reason: 'the ladder ends');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    final kept = (await tester.runAsync(() => mastery.all()))!;
    expect(kept, hasLength(1));
    expect(kept.single.noteId, id);
    expect(kept.single.page, 0);
    expect(kept.single.score, lessThan(0.3));
    await finish(tester);
  });

  testWidgets('the hint level reached stays for the line while the note is open', (tester) async {
    await open(tester);
    await press(tester, 'math-help-hint');
    await press(tester, 'math-help-hint');
    await tester.tapAt(const Offset(10, 10)); // (the card closes)
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('math-mark-wrong')));
    await tester.pumpAndSettle();
    expect(find.text('Hint 2 of 3'), findsOneWidget);
    expect(find.text('Hint 3 of 3'), findsNothing);
    await finish(tester);
  });

  testWidgets('with an assistant, the button sends the two lines and what the checker found, and shows the answer', (tester) async {
    await open(tester, withAi: true);
    expect(find.byKey(const ValueKey('math-help-ai')), findsOneWidget);
    expect(model!.prompts, isEmpty, reason: 'nothing is sent until the button is pressed');
    await press(tester, 'math-help-ai');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(model!.prompts, hasLength(1));
    final p = model!.prompts.single;
    expect(p.user, allOf(contains('x = 5'), contains('2x = 8'), contains('solves the line above')));
    expect(p.user, isNot(contains('2x + 3 = 11')), reason: 'only the two lines are sent');
    expect(find.text('What did you do to the left side of the line above?'), findsOneWidget);
    await finish(tester);
  });
}
