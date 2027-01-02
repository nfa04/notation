import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/student_context.dart';
import 'package:notes/ai/note_ai.dart';
import 'package:notes/ai/study_makers.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fake_study_calendar.dart';
import 'support/fake_model.dart';
import 'support/temp_dir.dart';

/// Writes what is asked for about the words it finds, and runs [before] while it "writes".
class _Writer extends FakeModel {
  Future<void> Function(String prompt)? before;
  String all = '';

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    final asked = [prompt.system, for (final t in prompt.history) t.text, prompt.user].join('\n');
    all += '$asked\n';
    await before?.call(asked);
    final word = asked.contains('SECRET') ? 'SECRET' : 'APPLE';
    final text = asked.contains('A) first choice') ? 'Q: What is $word?\nA) one\nB) two\nC) three\nD) four\nAnswer: A\nWhy: so' : 'Q: What is $word?\nA: A thing called $word.';
    onPartial?.call(text);
    return text;
  }
}

/// The locks cannot be looked at once [fail] is set.
class _Failing extends AppStudyMakers {
  bool fail = false;

  _Failing(NoteRepository notes, AiService ai, CardRepository cards, DateTime now) : super(notes: notes, ai: ai, cards: cards, now: () => now);

  @override
  Future<Set<String>> readable(Set<String> noteIds) async => fail ? throw StateError('no locks') : super.readable(noteIds);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  final now = DateTime(2026, 12, 26, 10);

  late Directory dir;
  late Database db;
  late NoteRepository repo;
  late CardRepository cards;
  late QuizRepository quizzes;
  late MockExamRepository exams;
  late TaskRepository tasks;
  late FakeStudyCalendar calendar;
  late StudyPlanner planner;
  late _Writer model;
  late AppStudyMakers makers;
  late String open, secret;

  Future<String> note(String title, String text) async {
    final id = await repo.createNote(title: title);
    final n = (await repo.loadNote(id))!;
    n.textBoxes[0] = [TextBoxWidgetModel(id: '$id-b', position: const Offset(10, 10), initialText: text)];
    await repo.saveNote(n);
    return id;
  }

  Future<void> lock(String id) => db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('study_makers_');
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    repo = NoteRepository(db);
    cards = CardRepository(db);
    tasks = TaskRepository(db);
    calendar = FakeStudyCalendar();
    planner = StudyPlanner(repo.settings, cards, tasks,
        calendar: calendar,
        readNote: (id) async => NoteShape(noteId: id, title: 'Biology', pdfPages: 20, pdfOutline: const [(title: 'Cells', level: 1, page: 0)], documentText: '# Cells\n${'word ' * 600}'),
        now: () => now);
    await planner.load();
    model = _Writer();
    makers = AppStudyMakers(notes: repo, ai: AiService(providers: [model]), cards: cards, planner: planner, now: () => now);
    quizzes = makers.quizzes;
    exams = makers.exams;
    open = await note('Fruit', 'APPLE is a fruit that grows on trees and is eaten in autumn by many people. ' * 3);
    secret = await note('Diary', 'SECRET is what nobody else may ever read, and it is written down only here. ' * 3);
  });
  tearDown(() async {
    planner.dispose();
    await db.close();
    deleteTreeSync(dir);
  });

  const writing = [MakerKind.quiz, MakerKind.exam, MakerKind.cards, MakerKind.summary];

  /// Everything kept unencrypted that study material goes into.
  Future<String> kept() async => [for (final t in ['review_cards', 'learning_items', 'settings']) '${await db.query(t)}'].join('\n');

  MakerCall call(MakerKind kind, Set<String> notes) => MakerCall(kind: kind, noteIds: notes);

  test('a call is read back from JSON, and bad values are no call', () {
    final c = MakerCall(kind: MakerKind.sessions, noteIds: const {'a'}, count: 3, minutes: 40, title: 'T', day: DateTime(2027, 1, 5));
    final back = MakerCall.fromJson(c.toJson())!;
    expect([back.kind, back.noteIds, back.count, back.minutes, back.title, back.day], [c.kind, c.noteIds, 3, 40, 'T', DateTime(2027, 1, 5)]);
    for (final bad in <Map<String, Object?>>[
      {'kind': 'delete'},
      {'kind': 'quiz', 'count': 0},
      {'kind': 'quiz', 'count': 999},
      {'kind': 'quiz', 'notes': 'a'},
      {'kind': 'exam', 'minutes': -1},
      {'kind': 'sessions', 'day': '2027-02-30'},
    ]) {
      expect(MakerCall.fromJson(bad), isNull, reason: '$bad');
    }
    const made = Made(kind: MadeKind.quiz, id: 'q', title: 'T', count: 2, noteIds: {'a'}, madeIds: ['r@1'], text: 'x');
    expect(Made.fromJson(made.toJson())!.toJson(), made.toJson());
  });

  for (final kind in writing) {
    test('${kind.name}: a locked note is neither sent nor kept', () async {
      await lock(secret);
      final made = await makers.make(call(kind, {open, secret}));
      expect(made.noteIds, {open});
      expect(model.all, isNot(contains('SECRET')));
      expect(await kept(), isNot(contains('SECRET')));
    });

    test('${kind.name}: a note locked while the model writes leaves nothing behind', () async {
      model.before = (asked) async {
        if (asked.contains('SECRET')) await lock(secret);
      };
      try {
        final made = await makers.make(call(kind, {open, secret}));
        expect(made.noteIds, isNot(contains(secret)));
      } on StateError {
        // (a text of several notes is given up as a whole)
      }
      expect(await kept(), isNot(contains('SECRET')));
    });

    test('${kind.name}: cancelled, nothing is kept', () async {
      final cancel = AiCancel();
      model.before = (_) async => cancel.cancel();
      await expectLater(makers.make(call(kind, {open}), cancel: cancel), throwsStateError);
      expect(await cards.all(), isEmpty);
      expect(await exams.all(), isEmpty);
      expect(await NoteAi(repo, makers.ai).saved(open, NoteAiKind.summary), isNull);
    });
  }

  test('only locked notes: it says so and asks nothing', () async {
    await lock(secret);
    for (final kind in MakerKind.values) {
      await expectLater(makers.make(call(kind, {secret})), throwsStateError, reason: kind.name);
    }
    expect(model.prompts, isEmpty);
    expect(model.all, isEmpty);
    expect(await makers.readable({open, secret, 'gone'}), {open});
  });

  test('closed, it takes no more', () async {
    makers.close();
    await expectLater(makers.make(call(MakerKind.quiz, {open})), throwsStateError);
    expect(model.all, isEmpty);
  });

  test('a guide changed by hand stays, and is not undone as made', () async {
    final first = await makers.make(call(MakerKind.guide, {open}));
    final noteAi = NoteAi(repo, makers.ai);
    await noteAi.edit((await noteAi.saved(open, NoteAiKind.studyGuide))!, 'My own words.');
    final asked = model.all;
    final again = await makers.make(call(MakerKind.guide, {open}));
    expect(again.madeIds, isEmpty);
    expect(model.all, asked, reason: 'the model is not asked over a text that is there');
    expect(await makers.undo(again), isTrue);
    expect(await makers.undo(first), isFalse);
    expect((await NoteAi(repo, makers.ai).saved(open, NoteAiKind.studyGuide))!.content, 'My own words.');
  });

  test('undo takes an unused quiz, and leaves one that was answered', () async {
    final unused = await makers.make(call(MakerKind.quiz, {open}));
    expect(await makers.undo(unused), isTrue);
    expect(await quizzes.load(unused.id!), isNull);

    final used = await makers.make(call(MakerKind.quiz, {open}));
    await quizzes.addAttempt(used.id!, QuizAttempt(at: now, answers: const []));
    expect(await makers.undo(used), isFalse);
    expect(await quizzes.load(used.id!), isNotNull);
  });

  test('undo takes new cards, but not one that was changed since, nor one that was there before', () async {
    final made = await makers.make(call(MakerKind.cards, {open}));
    expect(made.madeIds, hasLength(1));
    final again = await makers.make(call(MakerKind.cards, {open}));
    expect(again.madeIds, isEmpty);
    expect(await makers.undo(again), isTrue);
    expect(await cards.all(), hasLength(1));
    await cards.learning.setSuspended(made.madeIds, true);
    expect(await makers.undo(made), isFalse);
    expect(await cards.all(), hasLength(1));
    await cards.learning.setSuspended(made.madeIds, false);
    expect(await makers.undo(made), isTrue);
    expect(await cards.all(), isEmpty);
  });

  test('an exam is not started when made; undo leaves a started one', () async {
    final made = await makers.make(call(MakerKind.exam, {open}));
    final exam = (await exams.load(made.id!))!;
    expect(exam.started, isFalse);
    await exams.save(exam.copyWith(startedAt: now));
    expect(await makers.undo(made), isFalse);
    expect(await exams.load(made.id!), isNotNull);
    // (an exam that was started stays so, see DocumentShape.writeOnce: here as if it never was)
    await exams.settings.remove('${MockExamRepository.keyPrefix}${exam.id}');
    await exams.save(exam);
    expect(await makers.undo(made), isTrue);
    expect(await cards.all(), isEmpty);
  });

  test('sessions are only proposed: no plan, no to-do, no event', () async {
    final made = await makers.make(MakerCall(kind: MakerKind.sessions, noteIds: {open}, day: DateTime(2027, 1, 10)));
    expect(made.kind, MadeKind.sessions);
    expect(made.id, isNull);
    expect(made.count, greaterThan(0));
    final proposal = await makers.proposalOf(made);
    expect(proposal!.sessions, hasLength(made.count));
    expect(planner.plans, isEmpty);
    expect(await tasks.listTasks(), isEmpty);
    expect(calendar.written, isEmpty);
    expect(calendar.made, isEmpty);
    await expectLater(makers.make(call(MakerKind.sessions, {open})), throwsStateError);
  });

  test('weak places are read also with the tutor\'s switch off: the result goes to no model here', () async {
    await cards.addAll(open, [const Flashcard('Q', 'A')], now: now.subtract(const Duration(days: 1)));
    await MasteryRepository(db).add(MasteryEntry.now(open, 0, page: 0, at: now.subtract(const Duration(days: 12))));
    await repo.settings.set(StudentContextSource.settingKey, '0');
    final watching = AppStudyMakers(notes: repo, ai: makers.ai, cards: cards, log: MasteryRepository(db), now: () => now);
    final made = await watching.make(const MakerCall(kind: MakerKind.weak));
    expect(made.noteIds, {open});
  });

  for (final kind in writing) {
    test('${kind.name}: when the locks cannot be looked at, the request stops and nothing is kept', () async {
      final failing = _Failing(repo, makers.ai, cards, now);
      model.before = (_) async {
        failing.fail = true;
        repo.locks.hidden.announce();
      };
      await expectLater(failing.make(call(kind, {open})), throwsA(anything));
      expect(await cards.all(), isEmpty);
      expect(await exams.all(), isEmpty);
      expect(await NoteAi(repo, makers.ai).saved(open, NoteAiKind.summary), isNull);
      expect(await kept(), isNot(contains('What is APPLE')));
    });
  }

  test('a chosen title goes when a note it may speak of is locked meanwhile', () async {
    model.before = (asked) async {
      if (asked.contains('SECRET')) await lock(secret);
    };
    final made = await makers.make(MakerCall(kind: MakerKind.cards, noteIds: {open, secret}, title: 'Fruit and the diary'));
    expect(made.title, isNot(contains('diary')));
    expect(made.noteIds, {open});
    expect(made.text, contains('1 of the 2 notes'));
  });

  test('an exam takes a question from every note, and says how many it used', () async {
    final all = {open, secret, for (var i = 0; i < 5; i++) await note('Note $i', 'APPLE number $i grows in the garden behind the house. ' * 3)};
    final made = await makers.make(call(MakerKind.exam, all));
    expect(made.noteIds, all);
    expect(made.count, 7);
    expect(made.text, contains('from 7 notes'));
    // (what stands in text boxes is read too)
    expect(model.all, contains('SECRET is what nobody else'));
    expect(model.all, contains('APPLE number 4 grows'));
    final empty = await repo.createNote(title: 'Empty');
    final quiz = await makers.make(call(MakerKind.quiz, {open, empty}));
    expect(quiz.text, contains('1 of the 2 notes'));
  });

  test('undo says that a note is locked, not that it was used', () async {
    final made = await makers.make(call(MakerKind.quiz, {open}));
    await lock(open);
    await expectLater(makers.undo(made), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('locked'))));
    expect(await quizzes.load(made.id!), isNotNull);
  });

  test('sessions wait for the plans to be read, so an exam that has one gets no second', () async {
    final entry = StudyPlanEntry(id: 'p1', name: 'Biology', exam: DateTime(2027, 1, 10), units: await planner.unitsOf(open));
    await repo.settings.set('${StudyPlanner.planPrefix}p1', jsonEncode(entry.toJson()));
    final late = StudyPlanner(repo.settings, cards, tasks, calendar: calendar, now: () => now);
    addTearDown(late.dispose);
    final watching = AppStudyMakers(notes: repo, ai: makers.ai, cards: cards, planner: late, now: () => now);
    expect((await watching.make(call(MakerKind.sessions, {open}))).id, 'p1');
  });

  test('weak places are read and nothing is written', () async {
    final before = await kept();
    final made = await makers.make(const MakerCall(kind: MakerKind.weak));
    expect(made.kind, MadeKind.weak);
    expect(made.madeIds, isEmpty);
    expect(await kept(), before);
  });
}
