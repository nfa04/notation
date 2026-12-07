import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/graph/study.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/spaced_repetition.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/screens/graph_study.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Service extends GraphService {
  final prompts = <AiPrompt>[];
  _Service(super.notes);

  @override
  bool get canStudy => true;

  @override
  Future<String> studyComplete(AiPrompt prompt, {int maxTokens = 900, AiCancel? cancel}) async {
    prompts.add(prompt);
    final s = prompt.system;
    if (s.contains('flashcards')) return 'Q: What do mitochondria make?\nA: ATP, the energy of the cell. [1]\n\nQ: What holds the DNA?\nA: The nucleus.';
    if (s.contains('quiz questions')) return 'Q: Why does a cell need mitochondria?\nA: They make ATP, which is its energy.\n\nQ: Where is the DNA kept?\nA: In the nucleus.';
    if (s.contains('judging')) return prompt.user.contains('Student answer: ATP') ? 'Score: 10\nCorrect: yes\nFeedback:' : 'Score: 4\nCorrect: no\nFeedback: The nucleus is missing.';
    return 'I cannot answer this question from the facts. They say nothing about it.';
  }
}

const facts = [
  StudyFact('Cell: Mitochondria', 'Mitochondria make ATP, the energy of the cell.', noteId: 'n1', page: 2),
  StudyFact('Cell: Nucleus', 'The nucleus holds the DNA of the cell.', noteId: 'n2', page: 4),
];

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the parts', () {
    test('a grade is read from the lines of the answer, with a score only as the least', () {
      final g = parseGrade('Score: 7\nCorrect: yes\nFeedback: A detail is missing.\nIt is the third step.')!;
      expect((g.score, g.correct), (7, true));
      expect(g.feedback, 'A detail is missing.\nIt is the third step.');
      expect(parseGrade('Score: 10\nCorrect: yes\nFeedback: great')!.feedback, isEmpty, reason: 'a perfect answer needs no correction');
      expect(parseGrade('**Score:** 3\n**Correct:** no')!.correct, isFalse);
      expect(parseGrade('Punkte: 9')!.correct, isTrue, reason: 'no verdict: the score decides');
      expect(parseGrade('no idea'), isNull);
    });

    test('a quiz asks the weakest question next and drops the ones that are mastered', () {
      final quiz = QuizSession([const Flashcard('a?', 'a'), const Flashcard('b?', 'b'), const Flashcard('c?', 'c')]);
      final a = quiz.current!;
      quiz.record(a, const Grade(4, false, 'x'));
      expect(a.weight, closeTo(0.2, 1e-9));
      quiz.advance();
      expect(quiz.current!.question, 'b?', reason: 'the others are less known than a');
      quiz.record(quiz.current!, const Grade(10, true, ''));
      expect(quiz.masteredCount, 1);
      quiz.advance();
      expect(quiz.current!.question, 'c?');
      quiz.record(quiz.current!, const Grade(9, true, ''));
      quiz.advance();
      expect(quiz.current, a, reason: 'only the one that was missed is left');
      quiz.record(a, const Grade(8, true, ''));
      expect(quiz.done, isTrue);
      expect(quiz.overall, 1);
    });

    test('a card cites its fact as [n]; the tag is taken off, and without a valid one the words decide', () {
      final cited = parseCitedCards('Q: What holds the DNA?\nA: The nucleus. [2]\n\nQ: Odd?\nA: Mitochondria make energy [9]\n\nQ: Which part makes ATP?\nA: The mitochondria', facts);
      expect(cited.map((c) => c.card.back), ['The nucleus.', 'Mitochondria make energy', 'The mitochondria']);
      expect(cited[0].fact, facts[1], reason: 'the tag decides');
      expect(cited[0].card.page, 4, reason: 'the page is the one of the fact');
      expect(cited[1].fact, facts[0], reason: '9 is no fact of the batch: the words decide');
      expect(cited[2].fact, facts[0]);
      expect(parseCitedCards('Q: Unrelated?\nA: Zebras [Fact 1]', facts).single.fact, facts[0], reason: 'a tag as "Fact 1" counts');
      expect(parseCitedCards('Q: xyz?\nA: qqq', facts).single.fact, isNull, reason: 'no tag and no shared word');
      expect(parseCitedCards('Q: nothing\nA: [1]', facts), isEmpty, reason: 'a card with an empty side is no card');
      expect(factByOverlap('the nucleus', facts), facts[1]);
    });

    test('the prompts number the facts and ask for the number', () {
      expect(cardsFromFactsPrompt(facts, 4).user, allOf(contains('1. Cell: Mitochondria: Mitochondria make ATP'), contains('2. Cell: Nucleus'), contains('4 flashcards')));
      expect(cardsFromFactsPrompt(facts, 4).system, contains('[n]'));
      expect(quizPrompt(facts, 4).system, contains('[n]'));
    });

    test('a cited quiz keeps the fact of each question', () {
      final quiz = QuizSession.cited(parseCitedCards('Q: Where is the DNA kept?\nA: In the nucleus [2]', facts));
      expect(quiz.current!.fact, facts[1]);
    });

    test('the prompts carry the facts and the rules', () {
      expect(quizPrompt(facts, 4).user, allOf(contains('1. Cell: Mitochondria: Mitochondria make ATP'), contains('4 questions')));
      expect(gradePrompt('q', 'e', 'a').user, allOf(contains('Question: q'), contains('Expected answer: e'), contains('Student answer: a')));
    });
  });

  testWidgets('flashcards are kept with the notes of their facts and opened for review', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late _Service service;
    late CardRepository cards;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('review_cards');
      service = _Service(NoteRepository(db));
      cards = CardRepository(db);
    });
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(onPressed: () => showGraphStudy(context, service: service, cards: cards, title: 'Cell', facts: facts), child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('study-cards-make')));
    for (var i = 0; i < 20 && find.byKey(const ValueKey('flashcard-front')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('flashcard-front')), findsOneWidget, reason: 'the review of the new cards is open');
    expect(find.byKey(const ValueKey('study-cards-make')), findsNothing, reason: 'the dialog is gone');
    final n1 = await tester.runAsync(() => cards.all(source: 'n1'));
    final n2 = await tester.runAsync(() => cards.all(source: 'n2'));
    expect(n1!.single.card.front, 'What do mitochondria make?');
    expect(n1.single.card.back, 'ATP, the energy of the cell.');
    expect(n1.single.card.page, 2);
    expect(n2!.single.card.page, 4, reason: 'no tag: the words found the nucleus fact');
    expect(await tester.runAsync(() => cards.all(source: CardRepository.graphSource)), isEmpty);
  });

  testWidgets('without a place for cards there is only the quiz', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late _Service service;
    await tester.runAsync(() async => service = _Service(NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath))));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: GraphStudy(service: service, title: 'Cell', facts: facts))));
    expect(find.byKey(const ValueKey('study-cards-make')), findsNothing);
    expect(find.byKey(const ValueKey('quiz-make')), findsOneWidget);
  });

  testWidgets('a graded quiz and a question from the facts', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late _Service service;
    await tester.runAsync(() async => service = _Service(NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath))));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: GraphStudy(service: service, title: 'Cell', facts: facts))));

    // quiz
    await tester.tap(find.byKey(const ValueKey('quiz-make')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quiz-question')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('quiz-answer')), 'They make ATP');
    await tester.tap(find.byKey(const ValueKey('quiz-send')));
    await tester.pumpAndSettle();
    expect(find.text('Score 4 of 10'), findsOneWidget);
    expect(find.text('The nucleus is missing.'), findsOneWidget);
    expect(find.byKey(const ValueKey('quiz-expected')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('quiz-next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quiz-feedback')), findsNothing);
  });

  testWidgets('a graded answer is kept as evidence at the place of its fact; one that was not correct also becomes a card, answered again', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late _Service service;
    late CardRepository cards;
    late MasteryRepository mastery;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['review_cards', 'review_log', 'mastery_log']) {
        await db.delete(t);
      }
      service = _Service(NoteRepository(db));
      cards = CardRepository(db);
      mastery = MasteryRepository(db);
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: GraphStudy(service: service, title: 'Cell', facts: facts, initial: StudyTool.quiz, cards: cards, mastery: mastery))));
    await tester.tap(find.byKey(const ValueKey('quiz-make')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quiz-question')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('quiz-answer')), 'They make ATP');
    await tester.tap(find.byKey(const ValueKey('quiz-send')));
    for (var i = 0; i < 40 && find.byKey(const ValueKey('quiz-score')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Score 4 of 10'), findsOneWidget);
    final log = (await tester.runAsync(() => mastery.all()))!;
    expect(log, hasLength(1));
    expect((log.single.noteId, log.single.page, log.single.kind), ('n1', 2, MasteryEntry.quiz));
    expect(log.single.score, closeTo(0.4, 1e-9));
    expect(log.single.ref, 'Why does a cell need mitochondria?');
    final kept = (await tester.runAsync(() => cards.all(source: 'n1')))!;
    expect(kept.single.card.front, 'Why does a cell need mitochondria?');
    expect(kept.single.card.back, 'They make ATP, which is its energy.');
    expect(kept.single.card.page, 2);
    expect(kept.single.schedule.lastReview, isNotNull, reason: 'answered again once');
    final reviews = (await tester.runAsync(() => cards.log(kept.single.id)))!;
    expect(reviews.map((r) => r.$2), [Recall.again]);
  });

  test('a correct answer is evidence only; without a place for cards or evidence nothing is written and nothing fails', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['review_cards', 'review_log', 'mastery_log']) {
      await db.delete(t);
    }
    final cards = CardRepository(db), mastery = MasteryRepository(db);
    final q = QuizQuestion('Where is the DNA kept?', 'In the nucleus.', fact: facts[1]);
    await recordQuizAnswer(q, const Grade(10, true, ''), cards: cards, mastery: mastery);
    expect((await mastery.all()).single.score, 1);
    expect(await cards.all(), isEmpty);
    await recordQuizAnswer(q, const Grade(2, false, 'x'), mastery: mastery);
    expect(await mastery.all(), hasLength(2), reason: 'each graded attempt is evidence');
    expect(await cards.all(), isEmpty, reason: 'no place for cards');
    await recordQuizAnswer(q, const Grade(2, false, 'x'), cards: cards);
    expect(await mastery.all(), hasLength(2));
    expect((await cards.all(source: 'n2')).single.card.page, 4);
    await recordQuizAnswer(QuizQuestion('No fact', 'x'), const Grade(1, false, ''), cards: cards, mastery: mastery);
    expect(await mastery.all(), hasLength(2), reason: 'a question without a fact has no place');
    await db.close();
  });
}
