import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/chat_scope.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/student_context.dart';
import 'package:notes/ai/study_makers.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/ai/tutor.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/jobs/job.dart';
import 'package:notes/jobs/job_runner.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/screens/assistant_panel.dart';
import 'package:notes/screens/job_card.dart';
import 'package:notes/screens/job_desk.dart';
import 'package:notes/screens/job_notice.dart';
import 'package:notes/screens/quiz_runner.dart';
import 'package:notes/screens/study_plan_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fake_study_calendar.dart';
import 'note_sorting_test.dart' show FakeEmbedder;
import 'support/temp_dir.dart';

/// Writes what is asked for. It takes tools only when [tools].
class _Model extends ChangeNotifier implements TextModelProvider, ContextSized {
  final sent = <AiPrompt>[];

  @override
  int get contextChars => 48000;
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
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    sent.add(prompt);
    final asked = [prompt.system, for (final t in prompt.history) t.text, prompt.user].join('\n');
    final text = asked.contains('A) first choice') ? 'Q: What is a cell?\nA) one\nB) two\nC) three\nD) four\nAnswer: A\nWhy: so' : 'Q: What is a cell?\nA: The smallest unit of life.';
    onPartial?.call(text);
    return text;
  }
}

class _ToolModel extends _Model implements ToolCalling {
  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    sent.add(prompt);
    return const AiToolReply('An answer.');
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  final now = DateTime(2026, 12, 27, 10);

  late Directory dir;
  late Database db;
  late NoteRepository repo;
  late CardRepository cards;
  late TaskRepository tasks;
  late FakeStudyCalendar calendar;
  late StudyPlanner planner;
  late CourseRepository courses;
  late _Model model;
  late AppStudyMakers makers;
  late JobRunner runner;
  late JobDesk desk;
  late String cell, diary;

  Future<String> note(String title, String text) async {
    final id = await repo.createNote(title: title);
    final n = (await repo.loadNote(id))!;
    n.textBoxes[0] = [TextBoxWidgetModel(id: '$id-b', position: const Offset(10, 10), initialText: text)];
    await repo.saveNote(n);
    return id;
  }

  /// Lets the database and the runner work, and draws.
  Future<void> real(WidgetTester tester, [int times = 8]) async {
    for (var i = 0; i < times; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Waits for something the runner or a chat does. Not with [WidgetTester.runAsync]: they are made under the clock of the test, and
  /// what they wait for among themselves only comes through while it is pumped.
  Future<T> through<T>(WidgetTester tester, Future<T> Function() what) async {
    var over = false;
    final done = what().whenComplete(() => over = true);
    // (a failure is thrown by the await below, not before)
    done.ignore();
    for (var i = 0; i < 100 && !over; i++) {
      await real(tester, 1);
    }
    if (!over) fail('It did not come to an end.');
    return done;
  }

  Future<void> press(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pump();
    await tester.tap(find.byKey(ValueKey(key)));
    await real(tester);
  }

  /// [exam]: a study plan with an exam in two weeks over the two notes; the diary is locked.
  Future<void> set(WidgetTester tester, {_Model? with_, bool exam = true}) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('job_screens_');
      db = await AppDatabase.open(path: '${dir.path}/notes.db');
      repo = NoteRepository(db);
      cards = CardRepository(db);
      tasks = TaskRepository(db);
      calendar = FakeStudyCalendar();
      courses = CourseRepository(repo.settings);
      cell = await note('Cell biology', 'A cell is the smallest unit of life and has a membrane around it. ' * 4);
      diary = await note('Secret diary', 'SECRET words that nobody else may read, written only here. ' * 4);
      planner = StudyPlanner(repo.settings, cards, tasks, calendar: calendar, readNote: (id) async => NoteShape(noteId: id, title: 'Cell biology', pdfPages: 20, pdfOutline: const [(title: 'Cells', level: 1, page: 0)], documentText: '# Cells\n${'word ' * 600}'), now: () => now);
      await planner.load();
      if (exam) {
        final units = [...await planner.unitsOf(cell), ...await planner.unitsOf(diary)];
        await repo.settings.set('${StudyPlanner.planPrefix}p1', jsonEncode(StudyPlanEntry(id: 'p1', name: 'Biology', exam: DateTime(2027, 1, 10), units: units).toJson()));
        await planner.load();
      }
      await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [diary]);
    });
    model = with_ ?? _ToolModel();
    final ai = AiService(providers: [model]);
    makers = AppStudyMakers(notes: repo, ai: ai, cards: cards, log: MasteryRepository(db), planner: planner, now: () => now);
    runner = JobRunner(makers: makers, settings: repo.settings);
    desk = JobDesk(runner: runner, makers: makers, ai: ai, notes: repo, cards: cards, planner: planner, mastery: MasteryRepository(db), courses: courses, now: () => now);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await through(tester, runner.close);
      await tester.runAsync(() async {
        planner.dispose();
        await db.close();
        deleteTreeSync(dir);
      });
    });
  }

  AssistantChat beside({void Function(String?)? save, String? Function()? load}) => AssistantChat(
      ai: desk.ai, index: () async => DocumentIndex(chunkText('Page 1', 0, 'A cell is the smallest unit of life.')), makers: makers, openNote: cell, tutorDesk: TutorDesk(noteId: cell, load: () async => false, save: (_) async {}, log: (_) async => false), settings: repo.settings, saveChat: save == null ? null : (json) async => save(json), loadChat: load == null ? null : () async => load())
    ..jobs = runner;

  Future<void> panel(WidgetTester tester, AssistantChat chat) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AssistantPanel(ai: chat.ai, chat: chat, desk: desk, flashcards: false))));
    await real(tester);
  }

  Finder ready(JobKind kind) => find.byKey(ValueKey('job-ready-${kind.name}'));

  testWidgets('beside a note: the exam with its days, the lecture, the study set and the week', (tester) async {
    await set(tester);
    await panel(tester, beside());
    expect(ready(JobKind.exam), findsOneWidget);
    expect(find.text('Biology, in 14 days'), findsOneWidget);
    expect(ready(JobKind.lecture), findsOneWidget);
    expect(ready(JobKind.studySet), findsOneWidget);
    expect(ready(JobKind.weekly), findsOneWidget);
    expect(find.textContaining('Secret'), findsNothing);
    expect(model.sent, isEmpty);
  });

  testWidgets('over all notes: no study set; without an exam ahead no exam', (tester) async {
    await set(tester, exam: false);
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    final chat = AssistantChat(ai: desk.ai, knowledge: knowledge, scoping: ScopeSource(repo, knowledge, const ScopeItem(ScopeKind.all)), makers: makers, settings: repo.settings)..jobs = runner;
    await panel(tester, chat);
    expect(ready(JobKind.exam), findsNothing);
    expect(ready(JobKind.studySet), findsNothing);
    expect(ready(JobKind.lecture), findsOneWidget);
    expect(ready(JobKind.weekly), findsOneWidget);
  });

  testWidgets('a model without tools has the old starters and one line; the tutor has its own start', (tester) async {
    await set(tester, with_: _Model());
    final chat = beside();
    await panel(tester, chat);
    expect(ready(JobKind.exam), findsNothing);
    expect(find.byKey(const ValueKey('assistant-no-jobs')), findsOneWidget);
    chat.tutor = true;
    await real(tester);
    expect(find.byKey(const ValueKey('assistant-tutor-start')), findsOneWidget);
    expect(find.byKey(const ValueKey('assistant-no-jobs')), findsNothing);
  });

  testWidgets('with "Let the tutor use this" off, the starters show nothing taken from recall', (tester) async {
    await set(tester, exam: false);
    await tester.runAsync(() async {
      await cards.addAll(cell, const [Flashcard('Q', 'A')], now: now.subtract(const Duration(days: 1)));
      await MasteryRepository(db).add(MasteryEntry.now(cell, 0, page: 0, at: now.subtract(const Duration(days: 30))));
      await repo.settings.set(StudentContextSource.settingKey, '0');
      // (not worked on this week: only recall could offer the review)
      await db.update('notes', {'updated_at': now.subtract(const Duration(days: 30)).millisecondsSinceEpoch});
    });
    await panel(tester, beside());
    expect(ready(JobKind.weekly), findsNothing);
    expect(ready(JobKind.studySet), findsOneWidget);
  });

  testWidgets('the look before it starts: what is left out, a step unticked, Cancel sends and keeps nothing, Start starts the ticked steps', (tester) async {
    await set(tester);
    final chat = beside();
    await panel(tester, chat);
    await press(tester, 'job-ready-exam');
    expect(find.textContaining('1 locked note is left out.'), findsOneWidget);
    expect(find.textContaining('Their text stays on this device.'), findsOneWidget);
    await press(tester, 'job-plan-cancel');
    expect(runner.jobs, isEmpty);
    expect(chat.messages, isEmpty);
    expect(model.sent, isEmpty);

    await press(tester, 'job-ready-studySet');
    expect(find.text('From this note'), findsOneWidget);
    await press(tester, 'job-plan-step-cards');
    await press(tester, 'job-plan-start');
    await real(tester, 15);
    expect([for (final s in runner.jobs.single.steps) s.call.kind], [MakerKind.guide, MakerKind.quiz]);
    expect(runner.jobs.single.noteIds, {cell});
    expect(chat.messages, hasLength(2));
    expect(chat.messages.last.job, runner.jobs.single.id);
    expect(chat.messages.last.drew, {cell});
    expect(chat.canReplace, isFalse);
  });

  testWidgets('the notes can be changed; without one, nothing starts', (tester) async {
    await set(tester);
    await panel(tester, beside());
    await press(tester, 'job-ready-lecture');
    await press(tester, 'job-plan-change');
    expect(find.byKey(ValueKey('pick-note-$diary')), findsNothing);
    await tester.tap(find.byKey(ValueKey('pick-note-$cell')));
    await tester.pump();
    await press(tester, 'note-picker-done');
    expect(find.text('Choose the notes'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('job-plan-start'))).onPressed, isNull);
  });

  testWidgets('the job is still there after save and load, and history never holds an empty turn', (tester) async {
    await set(tester);
    String? kept;
    final chat = beside(save: (json) => kept = json);
    await panel(tester, chat);
    await press(tester, 'job-ready-studySet');
    await press(tester, 'job-plan-start');
    await real(tester, 20);

    final again = beside(load: () => kept);
    await through(tester, again.restoreChat);
    expect(again.messages.last.job, runner.jobs.single.id);
    model.sent.clear();
    await through(tester, () => again.ask('What is a cell?'));
    final history = model.sent.first.history;
    expect(history, isNotEmpty);
    expect(history.every((t) => t.text.trim().isNotEmpty), isTrue);
    expect(history.last.text, contains('A job that makes study material'));
  });

  testWidgets('a note locked after the job: no word of it on the checklist or the notice, and Open says so', (tester) async {
    await set(tester);
    await panel(tester, beside());
    await press(tester, 'job-ready-studySet');
    await press(tester, 'job-plan-start');
    await real(tester, 20);
    // (the checklist: what hides the question over it is the chat's seal, which this chat has not)
    final onCard = find.descendant(of: find.byType(JobCard), matching: find.textContaining('Cell biology'));
    expect(onCard, findsWidgets);
    await tester.runAsync(() => db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [cell]));
    // (before the runner has looked: the tap asks afresh)
    await press(tester, 'job-open-1');
    expect(find.text('A note it is about is locked or was deleted.'), findsOneWidget);
    expect(find.byType(QuizRunnerScreen), findsNothing);
    await tester.tap(find.text('OK'));
    await through(tester, runner.check);
    await real(tester);
    expect(onCard, findsNothing);
  });

  testWidgets('the notice: not while the checklist is shown, else it says so, opens and closes', (tester) async {
    await set(tester);
    late BuildContext at;
    final checklist = ValueNotifier<String?>(null);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ValueListenableBuilder<String?>(valueListenable: checklist, builder: (context, id, _) {
      at = context;
      return id == null ? const Text('Another note') : SingleChildScrollView(child: JobCard(runner: runner, jobId: id, onOpen: (made, step) {}));
    }))));
    final notices = JobNotices(desk: desk, context: () => at);
    addTearDown(notices.dispose);
    StudyJob job(String id) => StudyJob(id: id, title: 'Study set', kind: JobKind.studySet, startedAt: now, steps: [JobStep(MakerCall(kind: MakerKind.weak, noteIds: {cell}))]);

    await through(tester, () => runner.start(job('a')));
    await real(tester, 12);
    expect(find.byKey(const ValueKey('job-notice')), findsOneWidget);
    expect(find.text('Ready: Study set'), findsOneWidget);
    await press(tester, 'job-notice-open');
    expect(find.byKey(const ValueKey('job-card-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('job-notice')), findsNothing);

    await tester.tapAt(const Offset(5, 5));
    await real(tester);

    // (its checklist is in front: nothing is said of it)
    checklist.value = 'b';
    await real(tester);
    await through(tester, () => runner.start(job('b')));
    await real(tester, 12);
    expect(find.byKey(const ValueKey('job-notice')), findsNothing);

    checklist.value = null;
    await real(tester);
    await through(tester, () => runner.start(job('c')));
    await real(tester, 12);
    await press(tester, 'job-notice-close');
    expect(find.byKey(const ValueKey('job-notice')), findsNothing);
  });

  testWidgets('the exam job from the tick list to the finished list: open the quiz, approve the sessions, undo all', (tester) async {
    await set(tester);
    await tester.runAsync(() async {
      await cards.addAll(cell, const [Flashcard('Q', 'A', page: 0)], now: now.subtract(const Duration(days: 1)));
      await MasteryRepository(db).add(MasteryEntry.now(cell, 0, page: 0, at: now.subtract(const Duration(days: 30))));
    });
    final chat = beside();
    await panel(tester, chat);
    await press(tester, 'job-ready-exam');
    await press(tester, 'job-plan-start');
    await real(tester, 40);
    final job = runner.jobs.single;
    expect([for (final s in job.steps) s.call.kind], [MakerKind.weak, MakerKind.guide, MakerKind.cards, MakerKind.quiz, MakerKind.exam, MakerKind.sessions]);
    expect([for (final s in job.steps) s.state], [for (var i = 0; i < 5; i++) JobStepState.done, JobStepState.needsApproval]);
    expect(model.sent.map((p) => '${p.system} ${p.user}').join(), isNot(contains('SECRET')));
    expect(calendar.written, isEmpty);
    expect(await tester.runAsync(tasks.listTasks), isEmpty);

    await press(tester, 'job-open-3');
    expect(find.byType(QuizRunnerScreen), findsOneWidget);
    await tester.pageBack();
    await real(tester);

    // (back from the approval without approving: the step still waits)
    await press(tester, 'job-look-5');
    expect(find.byType(StudyProposalPage), findsOneWidget);
    await tester.pageBack();
    await real(tester);
    if (find.byKey(const ValueKey('study-discard')).evaluate().isNotEmpty) await press(tester, 'study-discard');
    expect(job.steps.last.state, JobStepState.needsApproval);
    expect(calendar.written, isEmpty);

    await press(tester, 'job-look-5');
    await press(tester, 'study-approve');
    await real(tester, 15);
    expect(job.steps.last.state, JobStepState.done);

    await press(tester, 'job-undo');
    await real(tester, 15);
    expect(await tester.runAsync(() => desk.quizzes.load(job.steps[3].made?.id ?? '')), isNull);
    expect(await tester.runAsync(desk.exams.all), isEmpty);
    // (what was approved stays, and it is said)
    expect(job.steps.last.state, JobStepState.done);
    expect(find.textContaining('You approved them'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
