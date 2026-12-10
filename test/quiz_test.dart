import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/devicesync/hlc.dart';
import 'package:notes/review/quiz.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late QuizRepository quizzes;

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('learning_items');
    quizzes = QuizRepository(LearningRepository(db));
  });

  QuizItem free(String prompt) => QuizItem(type: QuizType.free, prompt: prompt, answer: 'a');
  Future<List<String>> prompts(String id) async => [for (final q in (await quizzes.load(id))!.questions) q.prompt];

  test('questions keep their content, order, copies and moves', () async {
    final id = await quizzes.create(name: 'Cells', courseId: 'f', questions: [
      const QuizItem(type: QuizType.choice, prompt: r'$x^2$?', options: ['a', 'b'], correct: [1], explanation: 'why', noteId: 'n', page: 2),
      free('B'),
      free('C'),
    ]);
    var saved = (await quizzes.load(id))!;
    expect(saved.quiz.courseId, 'f');
    expect(saved.quiz.wrongToCards, isTrue);
    final first = saved.questions.first;
    expect([first.options, first.correct, first.noteId, first.page, first.explanation], [['a', 'b'], [1], 'n', 2, 'why']);

    await quizzes.move(id, 2, 0);
    expect(await prompts(id), ['C', r'$x^2$?', 'B']);
    saved = (await quizzes.load(id))!;
    await quizzes.duplicateQuestion(id, saved.questions[0].id);
    expect(await prompts(id), ['C', 'C', r'$x^2$?', 'B']);
    // (many moves into the same gap: numbered anew when there is no room left)
    for (var i = 0; i < 80; i++) {
      await quizzes.move(id, 3, 1);
    }
    expect((await prompts(id)).length, 4);
    final keys = [for (final q in (await quizzes.load(id))!.questions) q.order];
    expect(keys.toSet().length, 4);
    expect(keys, [...keys]..sort());
    await quizzes.addQuestion(id, free('Z'));
    expect((await prompts(id)).last, 'Z');
  });

  test('an edit keeps keys it does not know, and clears a note', () async {
    final id = await quizzes.create(name: 'q', questions: [const QuizItem(type: QuizType.free, prompt: 'p', answer: 'a', noteId: 'n', page: 1)]);
    var q = (await quizzes.load(id))!.questions.single;
    await quizzes.store.update(q.id, {'newer': 5});
    await quizzes.updateQuestion(QuizItem(id: q.id, type: QuizType.trueFalse, prompt: 'p2', correct: const [1]));
    final row = (await quizzes.store.get(q.id))!;
    expect(row.data['newer'], 5);
    expect(row.data.containsKey('noteId'), isFalse);
    expect(row.data.containsKey('answer'), isFalse);
    q = (await quizzes.load(id))!.questions.single;
    expect((q.type, q.prompt, q.isTrue), (QuizType.trueFalse, 'p2', false));
  });

  test('attempts are kept, newest first; deleting a quiz takes all of it', () async {
    final id = await quizzes.create(name: 'q', questions: [free('A')]);
    await quizzes.addAttempt(id, QuizAttempt(at: DateTime(2026), answers: const [QuizAnswer(questionId: 'x', correct: false)]));
    await quizzes.addAttempt(id, QuizAttempt(at: DateTime(2027), answers: [QuizAnswer(questionId: 'x', correct: true, answer: 'y' * 100000)]));
    final saved = (await quizzes.load(id))!;
    expect([for (final a in saved.attempts) a.right], [1, 0]);
    expect(saved.attempts.last.wrongIds, {'x'});
    await quizzes.delete(id);
    expect(await quizzes.load(id), isNull);
    expect(await quizzes.all(), isEmpty);
  });

  test('an import writes the same rows everywhere and never over an edit or a removal', () async {
    const quiz = Quiz(id: 'imp', name: 'Old', origin: Quiz.imported);
    final questions = [const QuizItem(id: 'imp-1', type: QuizType.free, prompt: 'A', answer: 'a'), const QuizItem(id: 'imp-2', type: QuizType.free, prompt: 'B', answer: 'b')];
    final hlc = Hlc.fromMs(1000);
    await quizzes.importIfAbsent(quiz, questions, hlc: hlc);
    expect((await quizzes.store.get('imp-1'))!.hlc, hlc);
    await quizzes.rename('imp', 'Mine');
    await quizzes.removeQuestion('imp-2');
    await quizzes.importIfAbsent(quiz, questions, hlc: hlc);
    final saved = (await quizzes.load('imp'))!;
    expect(saved.quiz.name, 'Mine');
    expect([for (final q in saved.questions) q.id], ['imp-1']);
  });

  test('marking', () {
    expect(normalizeAnswer(r'  The $x$   Axis. '), 'the x axis');
    const text = 'A {{c1::cell}} has a {{c2::nucleus::part}}.';
    expect(clozeQuestion(text), 'A **[1: ...]** has a **[2: part]**.');
    expect(clozeRight(text, ['Cell', 'nucleus ']), isTrue);
    expect(clozeRight(text, ['cell', 'wall']), isFalse);
    const q = QuizItem(type: QuizType.choice, prompt: 'p', options: ['a', 'b', 'c'], correct: [0, 2]);
    expect(choiceRight(q, {0, 2}), isTrue);
    expect(choiceRight(q, {0}), isFalse);
    expect(askable(q), isTrue);
    expect(askable(const QuizItem(type: null, prompt: 'p')), isFalse);
    expect(askable(const QuizItem(type: QuizType.cloze, prompt: 'no gap')), isFalse);
  });
}
