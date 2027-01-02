import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';

import '../close_editor.dart';
import '../ink_prefetch_test.dart' show FakeReader;
import '../support/fake_model.dart';
import '../support/temp_dir.dart';
import 'study_day.dart';

/// Day 3 of Part A, a problem sheet: the working out is written by hand, checked line by line with hints, a step is asked about, and the
/// solved problem becomes a card that the page shows where it was written.

/// What the scripted readers make of a line, by where on the page it was written.
String _line(List<DrawingStroke> strokes) {
  final y = strokes.map((s) => s.points.first.dy).reduce((a, b) => a < b ? a : b);
  return y < 345 ? r'2x + 3 = 11' : (y < 375 ? r'2x = 8' : r'x = 5');
}

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('Day 3: check the working line by line, ask why about a step, and the card stands where it was written', (tester) async {
    screen(tester, const Size(1600, 1000));
    late NoteRepository repo;
    late CardRepository cards;
    late String id;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('day3');
      addTearDown(() => deleteTree(dir));
      final db = await AppDatabase.open(path: '${dir.path}/notes.db');
      repo = NoteRepository(db);
      cards = CardRepository(db);
      id = await repo.createNote(title: 'Problem sheet 4');
    });
    final model = FakeModel()..respond = (_) => 'Because three is taken from both sides.';
    await tester.pumpWidget(MaterialApp(
      home: FixedPageNoteEditor(noteId: id, repository: repo, cards: cards, handwriting: FakeReader(_line), math: FakeReader(_line), inkIdle: const Duration(milliseconds: 40), ai: AiService(providers: [model])),
    ));
    await settleEditor(tester);

    // 1. Write the working out: the maths check and the hints go line by line
    await tester.ensureVisible(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    for (final y in [330.0, 360.0, 390.0]) {
      await penWord(tester, Offset(300, y));
    }
    final wrong = find.byKey(const ValueKey('math-mark-wrong'));
    await waitFor(tester, wrong, 'step 1: the wrong line is marked');
    expect(find.byKey(const ValueKey('math-mark-right')), findsOneWidget, reason: 'step 1: and the right one too');
    // (while drawing the marks let the pen through: they are tapped in another mode)
    await tester.tap(find.text('Select'));
    await tester.pumpAndSettle();
    await tester.tap(wrong);
    await tester.pumpAndSettle();
    expect(find.text('This does not follow from the line above'), findsOneWidget);
    final hint = find.byKey(const ValueKey('math-help-hint'));
    await tester.ensureVisible(hint);
    await tester.pumpAndSettle();
    await tester.tap(hint);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('math-help-level-1')), findsOneWidget, reason: 'step 1: a hint');
    await tester.tapAt(const Offset(10, 10)); // (the sheet is put away)
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('math-check-card')), findsNothing);

    // 2. Select a step and ask why
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip(lassoTooltip));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(lassoTooltip));
    await tester.pumpAndSettle();
    await lassoAround(tester, const Rect.fromLTRB(280, 356, 410, 386), kind: PointerDeviceKind.stylus);
    await tapWhenThere(tester, find.byKey(const ValueKey('selection-more')), 'step 2: the lasso has More, with Ask in it');
    await tester.pumpAndSettle();
    final ask = find.byKey(const ValueKey('selection-ask'));
    await waitFor(tester, ask, 'step 2: the lasso has Ask');
    await tapWhenThere(tester, ask, 'step 2: Ask can be tapped');
    await waitFor(tester, find.byKey(const ValueKey('assistant-quote')), 'step 2: the step is quoted in the assistant');
    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'Why does this follow?');
    await tapWhenThere(tester, find.byKey(const ValueKey('assistant-send')), 'step 2: the assistant has slid in and the question can be sent');
    await waitFor(tester, find.byKey(const ValueKey('assistant-answer-1')), 'step 2: the question is answered');
    await waitUntil(tester, () => model.prompts.isNotEmpty, 'step 2: the model was asked');
    expect(model.prompts.last.user, contains('Why does this follow?'));
    expect(model.prompts.last.user, matches(RegExp(r'asks about it:\n"""\n\$?2x = 8\$?\n"""')), reason: 'step 2: with the step that was selected, and only it');
    await tapWhenThere(tester, find.byKey(const ValueKey('assistant-close')), 'step 2: the assistant has slid in and can be closed');
    await tester.pumpAndSettle();

    // 3. Make a card from the solved problem: it is linked back to where it was written, and the page shows it there
    await tester.tapAt(onPage(tester, const Offset(650, 600)), kind: PointerDeviceKind.stylus); // (the step is let go of, and its buttons with it)
    await tester.pumpAndSettle();
    await lassoAround(tester, const Rect.fromLTRB(270, 312, 430, 425), kind: PointerDeviceKind.stylus);
    await tapWhenThere(tester, find.byKey(const ValueKey('selection-more')), 'step 3: the lasso has More, with the cards in it');
    await tester.pumpAndSettle();
    final make = find.byKey(const ValueKey('make-cards-from-selection'));
    await waitFor(tester, make, 'step 3: the lasso offers cards');
    await tapWhenThere(tester, make, 'step 3: cards can be tapped');
    final answer = find.byKey(const ValueKey('make-card-answer'));
    await waitFor(tester, answer, 'step 3: the card is shown as the picture of the writing');
    await tester.enterText(answer, 'x = 4');
    await tester.pump();
    await tapWhenThere(tester, find.byKey(const ValueKey('make-card-save')), 'step 3: the card can be saved');
    final kept = await waitStored(tester, () => cards.all(source: id), (c) => c.length == 1, 'step 3: the card is kept');
    expect(kept.single.card.page, 0);
    final cited = await waitStored(tester, () => repo.cited.citing(id), (rows) => rows.isNotEmpty, 'step 3: the card says what it was made from');
    final strokes = await waitStored(tester, () async => (await repo.loadNote(id))!.strokes[0] ?? const <DrawingStroke>[], (s) => s.length == 12, 'step 3: the writing is saved');
    expect(cited.single.place.strokeIds.toSet(), {for (final s in strokes) s.id}, reason: 'step 3: the card cites the strokes of the solution');

    final used = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('margin-mark-used:'));
    await waitFor(tester, used, 'step 3: the page shows the card in its margin');
    expect(used, findsOneWidget);
    final dy = tester.getCenter(used).dy;
    expect(dy, inInclusiveRange(onPage(tester, const Offset(0, 300)).dy, onPage(tester, const Offset(0, 430)).dy), reason: 'step 3: beside the writing');
    await tester.pump(const Duration(seconds: 5)); // (the note about the kept card goes)
    await tester.pumpAndSettle();
    await tester.tap(used);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('margin-used-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('used-in-item')), findsOneWidget, reason: 'step 3: and opens it');
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await letRead(tester, 1000);
    await closeEditor(tester);
  });
}
