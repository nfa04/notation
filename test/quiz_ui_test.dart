import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/graph/study.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:notes/screens/quiz_runner.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository notes;
  late CardRepository cards;
  late MasteryRepository mastery;
  late QuizRepository quizzes;

  Future<void> data(WidgetTester tester, Future<void> Function() fill) => tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['settings', 'review_cards', 'review_log', 'notes', 'folders', 'note_ai', 'learning_items', 'mastery_log']) {
          await db.delete(t);
        }
        notes = NoteRepository(db);
        cards = CardRepository(db, settings: SettingsRepository(db));
        mastery = MasteryRepository(db);
        quizzes = QuizRepository(LearningRepository(db));
        await fill();
      });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final f = find.byKey(ValueKey(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.enterText(find.byKey(ValueKey(key)), text);
    await tester.pump();
  }

  void size(WidgetTester tester, double width, [double height = 700]) {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  for (final width in [320.0, 400.0]) {
    testWidgets('a quiz is written, taken and listed at $width px, with no AI', (tester) async {
      size(tester, width);
      await data(tester, () async {});
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, masteryLog: mastery)));
      await settle(tester);
      await tap(tester, 'hub-tab-quizzes');
      expect(find.byKey(const ValueKey('hub-no-quizzes')), findsOneWidget);
      await tap(tester, 'hub-new-quiz');
      await type(tester, 'quiz-name', 'A quiz with a rather long name about cell biology');
      await tap(tester, 'quiz-name-save');
      expect(find.byKey(const ValueKey('quiz-no-questions')), findsOneWidget);

      // an incomplete question is not kept
      await tap(tester, 'quiz-add-question');
      await tap(tester, 'quiz-question-save');
      expect(find.byKey(const ValueKey('quiz-edit-error')), findsOneWidget);
      await type(tester, 'quiz-prompt', r'What is $2^2$, **really**?');
      await type(tester, 'quiz-option-0', 'four');
      await type(tester, 'quiz-option-1', 'five');
      await tap(tester, 'quiz-option-add');
      await tap(tester, 'quiz-option-remove-2');
      expect(find.byKey(const ValueKey('quiz-preview')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, 'quiz-question-save');

      await tap(tester, 'quiz-add-question');
      await tap(tester, 'quiz-type-cloze');
      await type(tester, 'quiz-prompt', 'ATP is made in the mitochondrion');
      tester.widget<TextField>(find.byKey(const ValueKey('quiz-prompt'))).controller!.selection = const TextSelection(baseOffset: 19, extentOffset: 32);
      await tap(tester, 'quiz-hide');
      await tap(tester, 'quiz-question-save');

      await tap(tester, 'quiz-add-question');
      await tap(tester, 'quiz-type-truefalse');
      await type(tester, 'quiz-prompt', 'Water boils');
      await tap(tester, 'quiz-false');
      await tap(tester, 'quiz-question-save');
      expect(tester.takeException(), isNull);

      await tester.pageBack();
      await settle(tester);
      expect(find.text('3 questions'), findsOneWidget);
      late SavedQuiz saved;
      await tester.runAsync(() async => saved = (await quizzes.all()).single);
      expect(saved.questions[1].prompt, 'ATP is made in the {{c1::mitochondrion}}');

      // take it, answers after each
      await tap(tester, 'hub-saved-${saved.quiz.id}');
      await tap(tester, 'quiz-start');
      await tap(tester, 'quiz-choice-0');
      expect(find.byKey(const ValueKey('quiz-right')), findsOneWidget);
      await tap(tester, 'quiz-next');
      await type(tester, 'quiz-blank-0', 'nucleus');
      await tap(tester, 'quiz-check');
      expect(find.byKey(const ValueKey('quiz-wrong')), findsOneWidget);
      await tap(tester, 'quiz-next');
      await tap(tester, 'quiz-false');
      await tap(tester, 'quiz-next');
      expect(find.text('2 of 3 right'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // only the wrong one again, answers at the end
      await tap(tester, 'quiz-to-start');
      expect(find.text('2 of 3 right'), findsOneWidget, reason: 'the history');
      await tap(tester, 'quiz-feedback-end');
      await tap(tester, 'quiz-start-wrong');
      await type(tester, 'quiz-blank-0', 'Mitochondrion.');
      await tap(tester, 'quiz-check');
      expect(find.text('1 of 1 right'), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      expect(find.textContaining('1 of 1 right'), findsOneWidget);

      // rename and delete from the list
      await tap(tester, 'hub-saved-menu-${saved.quiz.id}');
      await tap(tester, 'hub-quiz-rename');
      await type(tester, 'quiz-name', 'Cells');
      await tap(tester, 'quiz-name-save');
      expect(find.text('Cells'), findsOneWidget);
      await tap(tester, 'hub-saved-menu-${saved.quiz.id}');
      await tap(tester, 'hub-quiz-delete');
      await tap(tester, 'quiz-delete-confirm');
      expect(find.byKey(const ValueKey('hub-no-quizzes')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('written answers are marked at the end, and a note question leaves evidence and a card', (tester) async {
    size(tester, 320);
    late String note, id;
    await data(tester, () async {
      note = await notes.createNote(title: 'Cells');
      id = await quizzes.create(name: 'q', questions: [
        QuizItem(type: QuizType.free, prompt: 'Why?', answer: 'Because', noteId: note, page: 1),
        const QuizItem(type: QuizType.free, prompt: 'How?', answer: 'So'),
        QuizItem(type: QuizType.choice, prompt: 'Which?', options: const ['a', 'b', 'c'], correct: const [0, 2], noteId: note),
      ]);
    });
    final asked = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: QuizRunnerScreen(
            quizzes: quizzes,
            quizId: id,
            cards: cards,
            mastery: mastery,
            noteTitles: {note: 'Cells'},
            marker: (q, expected, answer) async {
              asked.add(answer);
              return const Grade(8, true, 'nearly');
            })));
    await settle(tester);
    await tap(tester, 'quiz-feedback-end');
    await tap(tester, 'quiz-start');
    await type(tester, 'quiz-answer', 'no idea');
    await tap(tester, 'quiz-next');
    await type(tester, 'quiz-answer', 'thus');
    await tap(tester, 'quiz-next');
    await tap(tester, 'quiz-choice-0');
    await tap(tester, 'quiz-check');
    // the marking
    expect(find.byKey(const ValueKey('quiz-expected')), findsOneWidget);
    await tap(tester, 'quiz-self-wrong');
    await tap(tester, 'quiz-ai');
    expect(find.byKey(const ValueKey('quiz-grade')), findsOneWidget);
    expect(asked, ['thus']);
    await tap(tester, 'quiz-next');
    expect(find.text('1 of 3 right'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      final log = await mastery.all();
      expect([for (final e in log) (e.noteId, e.score, e.kind)], [(note, 0.0, 'quiz'), (note, 0.0, 'quiz')]);
      expect((await cards.all(source: note)).length, 2);
      expect((await quizzes.load(id))!.attempts.single.right, 1);
    });
  });

  testWidgets('the course filter takes the quiz course, else the notes of its questions', (tester) async {
    size(tester, 400, 900);
    await data(tester, () async {
      final folder = await notes.createFolder('Biology');
      final inside = await notes.createNote(title: 'Cells', folderId: folder);
      await quizzes.create(name: 'by course', courseId: folder);
      await quizzes.create(name: 'by note', questions: [QuizItem(type: QuizType.free, prompt: 'p', answer: 'a', noteId: inside)]);
      await quizzes.create(name: 'neither');
    });
    await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards)));
    await settle(tester);
    await tap(tester, 'hub-tab-quizzes');
    for (final name in ['by course', 'by note', 'neither']) {
      expect(find.text(name), findsOneWidget);
    }
  });
}
