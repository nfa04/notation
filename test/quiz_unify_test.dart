import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/note_ai.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/graph/study.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/review/quiz_generate.dart';
import 'package:notes/review/quiz_import.dart';
import 'package:notes/screens/graph_study.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:notes/screens/note_ai_sheet.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _noteQuiz = 'Q: What makes ATP?\nA) The mitochondrion\nB) The nucleus\nAnswer: A\nWhy: it does.\n\nQ: What holds the DNA?\nA) The membrane\nB) The nucleus\nAnswer: B';

String _answer(AiPrompt p) {
  if (p.system.contains('multiple-choice')) return _noteQuiz;
  return 'Q: Why does a cell need mitochondria?\nA: They make ATP. [1]\n\nQ: Where is the DNA kept?\nA: In the nucleus. [1]';
}

class _Service extends GraphService {
  var asked = 0;
  var ready = true;
  _Service(super.notes);

  @override
  bool get canStudy => ready;

  @override
  Future<String> studyComplete(AiPrompt prompt, {int maxTokens = 900, AiCancel? cancel}) async {
    asked++;
    return _answer(prompt);
  }
}

class _Model extends ChangeNotifier implements TextModelProvider {
  @override
  String get id => 'fake';
  @override
  String get label => 'Fake';
  @override
  String get description => '';
  @override
  ProviderState get state => ProviderState.ready;
  @override
  String? get reason => null;
  @override
  Future<void> prepare() async {}
  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async => _answer(prompt);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository notes;
  late QuizRepository quizzes;

  Future<void> open() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['settings', 'notes', 'folders', 'note_ai', 'learning_items', 'review_cards', 'mastery_log']) {
      await db.delete(t);
    }
    notes = NoteRepository(db);
    quizzes = QuizRepository(LearningRepository(db));
  }

  Future<NoteAiRow> keep(String noteId, [String content = _noteQuiz]) async {
    final row = NoteAiRow(noteId: noteId, kind: 'quiz', content: content, createdAt: DateTime(2026, 3, 4));
    await notes.ai.put(row);
    return row;
  }

  Future<List<String>> rows() async => [for (final r in await notes.database.query('learning_items', orderBy: 'id')) '${r['id']} ${r['hlc']} ${r['data']} ${r['removed']}'];

  test('a quiz of a note is taken over the same way every time, and edits and removals win over taking it again', () async {
    await open();
    final note = await notes.createNote(title: 'Cells');
    await keep(note);
    await importNoteQuizzes(quizzes, notes);
    final id = noteQuizId(note, _noteQuiz);
    final first = await rows();
    final saved = (await quizzes.load(id))!;
    expect((saved.quiz.name, saved.quiz.origin), ('Cells', Quiz.fromNote));
    expect([for (final q in saved.questions) q.id], ['$id#1', '$id#2']);
    expect(saved.questions.first.correct, [0]);
    expect((saved.questions.first.type, saved.questions.first.noteId, saved.questions.first.explanation), (QuizType.choice, note, 'it does.'));
    expect(await notes.ai.get(note, 'quiz'), isNotNull, reason: 'older versions read it');

    // another device, with the same rows of the note, makes the same rows
    await notes.database.delete('learning_items');
    await importNoteQuizzes(quizzes, notes);
    expect(await rows(), first);

    await quizzes.rename(id, 'Mine');
    await quizzes.removeQuestion('$id#2');
    await importNoteQuizzes(quizzes, notes);
    final edited = (await quizzes.load(id))!;
    expect(edited.quiz.name, 'Mine');
    expect(edited.questions, hasLength(1));

    await quizzes.delete(id);
    await importNoteQuizzes(quizzes, notes);
    expect(await quizzes.load(id), isNull);
    // asking for the quiz of the note brings it back
    await importNoteQuiz(quizzes, notes, (await notes.ai.get(note, 'quiz'))!, revive: true);
    expect((await quizzes.load(id))!.questions, hasLength(2));
  });

  test('nothing is taken from a locked note, neither its quiz nor its facts', () async {
    await open();
    final note = await notes.createNote(title: 'Secret');
    final row = await keep(note);
    await notes.database.update('notes', {'lock_mode': 2}, where: 'id = ?', whereArgs: [note]);
    await importNoteQuizzes(quizzes, notes);
    expect(await importNoteQuiz(quizzes, notes, row), isNull);
    expect(await quizzes.all(), isEmpty);
    expect(await unlockedFacts(notes, [StudyFact('', 'x', noteId: note), const StudyFact('', 'y')]), hasLength(1));
  });

  test('questions of both kinds are made from facts, with the note of the fact', () async {
    final made = await generateQuestions((p, {maxTokens = 0, cancel}) async => _answer(p), const [StudyFact('Cell', 'Mitochondria make ATP.', noteId: 'n', page: 3)], 4,
        const {QuizType.choice, QuizType.free}, AiCancel());
    expect(made.map((q) => q.type), [QuizType.choice, QuizType.choice, QuizType.free, QuizType.free]);
    expect(made.every(askable), isTrue);
    expect((made.first.noteId, made.last.noteId, made.last.page), ('n', 'n', 3));
  });

  Future<void> settle(WidgetTester tester) async {
    // (what is made of a note now also reads and keeps the places it cites: more steps of the database, one after the other, than five rounds let through)
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 100));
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

  void size(WidgetTester tester, [double width = 400]) {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('a step of a study session makes its quiz once and takes the same one again, also without a model', (tester) async {
    size(tester);
    late _Service service;
    late GraphStudyFacts source;
    await tester.runAsync(() async {
      await open();
      await notes.createNote(id: 'n1', title: 'Cells');
      service = _Service(notes);
      source = GraphStudyFacts(service);
    });
    const facts = [StudyFact('Cell', 'Mitochondria make ATP.', noteId: 'n1'), StudyFact('Cell', 'The nucleus holds DNA.', noteId: 'n1'), StudyFact('Cell', 'Membranes close it.', noteId: 'n1')];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: Builder(builder: (context) => TextButton(key: const ValueKey('go'), onPressed: () => source.quiz(context, 'Quiz yourself: Cells', facts, key: 'plan:p:u'), child: const Text('go'))))));
    await tap(tester, 'go');
    expect(find.byKey(const ValueKey('quiz-start')), findsOneWidget);
    expect(service.asked, 1);
    final made = (await tester.runAsync(() => quizzes.all()))!.single;
    expect((made.quiz.origin, made.quiz.key), (Quiz.plan, 'plan:p:u'));
    await tester.pageBack();
    await settle(tester);
    service.ready = false;
    await tap(tester, 'go');
    expect(find.byKey(const ValueKey('quiz-start')), findsOneWidget);
    expect(service.asked, 1, reason: 'not written again');
    expect(await tester.runAsync(() => quizzes.all()), hasLength(1));
    expect(await tester.runAsync(() => source.kept('plan:p:u')), isTrue);
  });

  testWidgets('a quiz is generated from a note in the hub, and ones made for sessions are folded away', (tester) async {
    size(tester);
    late _Service service;
    late String note;
    await tester.runAsync(() async {
      await open();
      note = await notes.createNote(title: 'Cells');
      final data = (await notes.loadNote(note))!;
      data.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: 'Mitochondria make ATP. The nucleus holds the DNA.')];
      await notes.saveNote(data);
      service = _Service(notes);
      await quizzes.create(name: 'From a session', origin: Quiz.plan, questions: const [QuizItem(type: QuizType.free, prompt: 'p', answer: 'a')]);
    });
    await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, graphs: service)));
    await settle(tester);
    await tap(tester, 'hub-tab-quizzes');
    expect(find.text('From a session'), findsNothing);
    expect(find.text('From study sessions and maps (1)'), findsOneWidget);
    await tap(tester, 'hub-new-quizzes');
    await tap(tester, 'hub-generate-quiz');
    await tap(tester, 'generate-note');
    await tap(tester, 'pick-note-$note');
    await tap(tester, 'generate-go');
    expect(find.byKey(const ValueKey('quiz-add-question')), findsOneWidget, reason: 'the editor of the made quiz');
    final made = (await tester.runAsync(() => quizzes.all()))!.where((q) => q.quiz.origin == Quiz.generated).single;
    expect(made.quiz.name, 'Cells');
    expect(made.questions.map((q) => (q.type, q.noteId)), [(QuizType.choice, note), (QuizType.choice, note)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without a model there is nothing to generate', (tester) async {
    size(tester, 320);
    late _Service service;
    await tester.runAsync(() async {
      await open();
      service = _Service(notes)..ready = false;
    });
    await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, graphs: service)));
    await settle(tester);
    await tap(tester, 'hub-tab-quizzes');
    expect(find.byKey(const ValueKey('hub-new-quiz')), findsOneWidget);
    expect(find.byKey(const ValueKey('hub-generate-quiz')), findsNothing);
  });

  testWidgets('Quiz in the assistant of a note keeps its row, takes it over and opens the runner', (tester) async {
    size(tester);
    late String note;
    await tester.runAsync(() async {
      await open();
      note = await notes.createNote(title: 'Cells');
      final data = (await notes.loadNote(note))!;
      data.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: 'Mitochondria make ATP.')];
      await notes.saveNote(data);
    });
    final noteAi = NoteAi(notes, AiService(providers: [_Model()]));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    key: const ValueKey('go'),
                    onPressed: () => showNoteAiSheet(context, noteAi: noteAi, noteId: note, title: 'Cells', initial: NoteAiKind.quiz, prepare: () async {}),
                    child: const Text('go'))))));
    await tap(tester, 'go');
    expect(find.byKey(const ValueKey('quiz-start')), findsOneWidget);
    expect(await tester.runAsync(() => notes.ai.get(note, 'quiz')), isNotNull);
    expect((await tester.runAsync(() => quizzes.all()))!.single.quiz.id, noteQuizId(note, _noteQuiz));
  });
}
