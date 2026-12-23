import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/ink/pad_reading.dart';
import 'package:notes/review/mastery.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/mastery_service.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/quiz_runner.dart';
import 'package:notes/screens/review_view.dart';

import '../close_editor.dart';
import '../ink_prefetch_test.dart' show FakeReader, word;
import '../support/temp_dir.dart';
import 'study_day.dart';

/// Day 4 of Part A, exam prep: a quiz is answered by hand, the wrong answers become cards and go into mastery, and the lecture note
/// shows what was forgotten.
void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('Day 4: answer by hand, keep the mistakes, and see on the lecture page what is forgotten', (tester) async {
    screen(tester, const Size(800, 1200));
    late NoteRepository notes;
    late CardRepository cards;
    late MasteryRepository log;
    late QuizRepository quizzes;
    late String note, quiz;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('day4');
      addTearDown(() => deleteTree(dir));
      final db = await AppDatabase.open(path: '${dir.path}/notes.db');
      notes = NoteRepository(db);
      cards = CardRepository(db, settings: SettingsRepository(db));
      log = MasteryRepository(db);
      quizzes = QuizRepository(LearningRepository(db));
      note = await notes.createNote(title: 'Cell biology lecture');
      final n = (await notes.loadNote(note))!;
      n.strokes = {0: word('cell', 150, 300, n: 6)};
      await notes.saveNote(n);
      quiz = await quizzes.create(name: 'Mock paper', questions: [
        QuizItem(type: QuizType.cloze, prompt: 'Body cells divide by {{c1::mitosis}}.', noteId: note, page: 0),
        QuizItem(type: QuizType.free, prompt: 'Solve x + 1 = 5.', answer: r'$x = 4$', noteId: note, page: 0),
      ]);
    });

    var written = 'meiosis';
    final reader = PadReader(text: FakeReader((s) => written), math: FakeReader((s) => 'x = 6'), rest: const Duration(milliseconds: 50));

    Future<void> tap(String key) async {
      final f = find.byKey(ValueKey(key));
      await waitFor(tester, f, 'the quiz has "$key"');
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<void> writeOnPad() async {
      final pad = find.byKey(const ValueKey('writing-pad'));
      await waitFor(tester, pad, 'there is a pad to write on');
      await tester.ensureVisible(pad);
      await tester.pumpAndSettle();
      final g = await tester.startGesture(tester.getCenter(pad) - const Offset(40, 0), kind: PointerDeviceKind.stylus);
      await g.moveBy(const Offset(20, 8));
      await g.moveBy(const Offset(20, -8));
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
    }

    // 1. Take a quiz, answering by hand: a word, then maths
    await tester.pumpWidget(MaterialApp(home: QuizRunnerScreen(quizzes: quizzes, quizId: quiz, cards: cards, mastery: log, noteTitles: {note: 'Cell biology lecture'}, reader: reader)));
    await tap('quiz-start');
    await tap('answer-write');
    await writeOnPad();
    await waitFor(tester, find.text('meiosis'), 'step 1: the handwritten answer is read');
    await tap('quiz-check');
    await tap('quiz-next');
    // (the choice to write stays for the next question, or is made again)
    await waitFor(tester, find.byKey(const ValueKey('quiz-show')), 'step 1: the maths question follows');
    if (find.byKey(const ValueKey('writing-pad')).evaluate().isEmpty) await tap('answer-write');
    written = r'$x = 6$';
    await writeOnPad();
    await waitFor(tester, find.byKey(const ValueKey('pad-edit')), 'step 1: the handwritten maths is read');
    await tap('quiz-show');
    await tap('quiz-self-wrong');
    await tap('quiz-next');
    await waitFor(tester, find.text('0 of 2 right'), 'step 1: the quiz is marked');

    // 2. Wrong answers become cards and go into mastery
    final made = await waitStored(tester, () => cards.all(source: note), (c) => c.length == 2, 'step 2: each wrong answer is a card of the lecture note');
    expect([for (final c in made) c.card.page], [0, 0], reason: 'step 2: of the page it was asked about');
    await waitStored(tester, () => log.all(), (entries) => entries.where((e) => e.noteId == note && e.page == 0).length >= 2, 'step 2: and both count in mastery');
    await waitStored(tester, () async => (await quizzes.load(quiz))!.attempts.length, (n) => n == 1, 'step 2: the attempt is kept');
    final answers = (await tester.runAsync(() async => (await quizzes.load(quiz))!.attempts.single.answers))!;
    expect([for (final a in answers) a.picture != null], [true, true], reason: 'step 1: what was written is kept with the answer');

    // (the card of a wrong answer shows what was actually written)
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(home: ReviewScreen(cards: cards, source: note, clock: () => DateTime.now().add(const Duration(days: 1)))));
    await tap('flashcard-flip');
    await waitFor(tester, find.byKey(const ValueKey('ink-picture')), 'step 2: the card shows the writing');
    await tester.pumpWidget(const SizedBox());

    // 3. Open the lecture note: the page shows which parts are forgotten
    screen(tester, const Size(1600, 1000));
    late MasteryService mastery;
    await tester.runAsync(() async {
      mastery = MasteryService(cards: cards, log: log);
      await mastery.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    addTearDown(mastery.dispose);
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: note, repository: notes, cards: cards, mastery: mastery)));
    final recall = find.byKey(const ValueKey('margin-mark-recall:0'));
    await waitFor(tester, recall, 'step 3: the page has a recall mark, without going to the hub');
    expect(mastery.index.recallAt([Place(note, 0)], DateTime.now()).recall, lessThan(weakRecall), reason: 'step 3: it is weak, from the answers just given');
    await tester.tap(recall);
    await tester.pumpAndSettle();
    expect(find.textContaining('Recall: weak'), findsOneWidget, reason: 'step 3: and says so');
    expect(find.byKey(const ValueKey('margin-practise')), findsOneWidget);
    await tester.tapAt(const Offset(10, 500));
    await tester.pumpAndSettle();
    await letRead(tester, 500);
    await closeEditor(tester);
  });
}
