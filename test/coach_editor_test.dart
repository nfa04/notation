import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/coach/coach_controller.dart';
import 'package:notes/coach/coach_state.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/l10n/language.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/navigation/navigation_requests.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:notes/screens/coach_panel.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/quiz_runner.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'support/fake_model.dart';
import 'support/lock_fakes.dart';
import 'support/native_libs.dart';
import 'support/temp_dir.dart';

const _area = Rect.fromLTRB(150, 300, 450, 320);

const _reply = 'EXPLAIN: About a cat.\nREMEMBER: It sat.\nQUOTE: sat on the mat\nQUESTION: Where?\nA: On the mat\nB: On the roof\nANSWER: A\nWHY: It says so.';

/// A model that does not answer while [held].
class _HeldModel extends FakeModel {
  _HeldModel(super.answer);
  bool held = false;
  final release = Completer<void>();

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    if (held) await release.future;
    return super.complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  Future<(NoteRepository, String)> open(WidgetTester tester, Size size, {FakeModel? model, bool locked = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      await repo.settings.set('index_handwriting', '0');
      await db.delete('learning_items');
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i <= 20; i++) Offset(150 + i * 15.0, 300 + (i.isEven ? 0 : 20))])];
      await repo.saveNote(note);
      await repo.text.saveInkText(id, [const InkText(key: 'k', page: 0, text: 'the cat sat on the mat and then it slept', bounds: _area)], {'k'});
      if (locked) {
        final dir = await Directory.systemTemp.createTemp('coach_lock');
        addTearDown(() => deleteTreeSync(dir));
        await NoteLockService(repo, NoteFileService(repo, supportDirectory: () async => dir), deviceAuth: NoDeviceAuth(), vault: MapVault(), iterations: 1000).lockWithPasscode(id, '1234');
      }
    });
    final nav = NavigationRequests();
    addTearDown(nav.dispose);
    nav.go(AtCoach(id));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, navigation: nav, ai: AiService(providers: [model ?? FakeModel(_reply)]))));
    await settleEditor(tester);
    await letRead(tester, 1500);
    expect(nav.pending<AtCoach>(id), isNull);
    return (repo, id);
  }

  /// Misses the check, asks a question and goes on to the recap.
  Future<void> study(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('coach-option-1')));
    await letRead(tester, 300);
    await tester.enterText(find.byKey(const ValueKey('coach-question')), 'Why the mat?');
    await tester.tap(find.byKey(const ValueKey('coach-ask')));
    await letRead(tester, 1500);
    // (the one written page is the walk: the empty one to write on after it is not part of it)
    await tester.tap(find.byKey(const ValueKey('coach-next')));
    await letRead(tester, 300);
    expect(find.byKey(const ValueKey('coach-recap-0')), findsOneWidget);
  }

  testWidgets('the quiz at the end asks the person\'s question and the missed check again', (tester) async {
    final model = FakeModel(_reply);
    final (repo, _) = await open(tester, const Size(1600, 1400), model: model);
    // (a chat left on "do things" is not what the coach asks with)
    await tester.runAsync(() => repo.settings.set('assistant_may_edit', '1'));
    final before = model.prompts.length;
    await study(tester);
    expect(model.prompts.length, before + 1);
    expect(model.prompts.last.system, AiService(providers: [model]).conversePrompt('', 'q').system);

    await tester.tap(find.byKey(const ValueKey('coach-quiz')));
    await letRead(tester, 2000);
    expect(find.byType(QuizRunnerScreen), findsOneWidget);
    final kept = (await tester.runAsync(() async => [
          for (final g in await LearningRepository(repo.database).groups(prefix: 'q:'))
            for (final q in await LearningRepository(repo.database).list(g, kind: 'question')) q.data['prompt'],
        ]))!;
    expect(kept, containsAll(['Why the mat?', 'Where?']));
    await closeEditor(tester);
  });

  testWidgets('stopping the writing of the quiz opens nothing', (tester) async {
    final model = _HeldModel(_reply);
    final (repo, _) = await open(tester, const Size(1600, 1400), model: model);
    await study(tester);
    model.held = true;
    await tester.tap(find.byKey(const ValueKey('coach-quiz')));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const ValueKey('study-stop')));
    await letRead(tester, 500);
    model.release.complete();
    await letRead(tester, 500);
    expect(find.byType(QuizRunnerScreen), findsNothing);
    expect(await tester.runAsync(() => LearningRepository(repo.database).groups(prefix: 'q:')), isEmpty);
    await closeEditor(tester);
  });

  testWidgets('a locked note leaves no quiz, card, evidence or coach row behind', (tester) async {
    final (repo, id) = await open(tester, const Size(1600, 1400), locked: true);
    await study(tester);
    await tester.tap(find.byKey(const ValueKey('coach-quiz')));
    await letRead(tester, 1500);
    final runner = tester.widget<QuizRunnerScreen>(find.byType(QuizRunnerScreen));
    expect((runner.cards, runner.mastery, runner.noteTitles.length), (null, null, 0));
    expect(runner.unsaved!.questions.every((q) => q.noteId == null), isTrue);
    expect(await tester.runAsync(() => LearningRepository(repo.database).groups(prefix: 'q:')), isEmpty);
    expect(await tester.runAsync(() => LearningRepository(repo.database).list(LearningRepository.coachGroup(id))), isEmpty);
    await closeEditor(tester);
  });

  // needs PDFium, which only a built app bundles (see pdf_highlight_test.dart)
  final pdfium = pdfiumLibrary();

  testWidgets('lights the quoted words of a PDF page, keeps them and takes that back in one step', skip: !pdfium.existsSync(), (tester) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    late Directory dir;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('coach_pdf');
      final doc = pw.Document();
      doc.addPage(pw.Page(build: (_) => pw.Text('The cell is the basic unit of all living things', style: const pw.TextStyle(fontSize: 16))));
      final file = File('${dir.path}/a.pdf')..writeAsBytesSync(await doc.save());
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.pdfName = 'a.pdf';
      note.pdfPath = file.path;
      note.pdfPageCount = 1;
      await repo.saveNote(note);
    });
    addTearDown(() => deleteTree(dir));
    final nav = NavigationRequests();
    addTearDown(nav.dispose);
    nav.go(AtCoach(id));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, navigation: nav, ai: AiService(providers: [FakeModel('EXPLAIN: Cells.\nQUOTE: basic unit of all')]))));
    final lit = find.byKey(const ValueKey('coach-lit'));
    for (var i = 0; i < 80 && lit.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(lit, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('coach-keep')));
    await letRead(tester, 2500);
    var note = (await tester.runAsync(() async => (await repo.loadNote(id))!))!;
    final marks = note.highlights[0]!;
    // (from "basic" to "all", on the one line)
    expect(marks, hasLength(1));
    expect(marks.single.rect.width, greaterThan(50));

    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await letRead(tester, 2500);
    note = (await tester.runAsync(() async => (await repo.loadNote(id))!))!;
    expect(note.highlights[0] ?? const [], isEmpty);
    await closeEditor(tester);
  });

  testWidgets('stands beside the pages, lights the quoted writing and keeps it only when asked', (tester) async {
    final (repo, id) = await open(tester, const Size(1600, 1400));
    expect(find.byKey(const ValueKey('coach-side-resize')), findsOneWidget);
    expect(find.text('About a cat.'), findsOneWidget);
    expect(find.byKey(const ValueKey('coach-lit')), findsOneWidget);
    var note = (await tester.runAsync(() async => (await repo.loadNote(id))!))!;
    expect(note.highlights[0] ?? const [], isEmpty);

    await tester.tap(find.byKey(const ValueKey('coach-option-0')));
    await letRead(tester, 300);
    expect(find.byKey(const ValueKey('coach-verdict')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('coach-keep')));
    await letRead(tester, 2500);
    note = (await tester.runAsync(() async => (await repo.loadNote(id))!))!;
    expect(note.highlights[0]!.single.rect, _area);

    await tester.tap(find.byKey(const ValueKey('coach-close')));
    // (the panel slides out)
    await letRead(tester, 1000);
    expect(find.byKey(const ValueKey('coach')), findsNothing);
    expect(find.byKey(const ValueKey('coach-lit')), findsNothing);
    await closeEditor(tester);
  });

  testWidgets('on a narrow screen it is a dock below the page, which stays in sight', (tester) async {
    await open(tester, const Size(420, 900));
    expect(find.byKey(const ValueKey('coach-resize')), findsOneWidget);
    expect(find.byKey(const ValueKey('coach-lit')), findsOneWidget);
    expect(tester.getTopLeft(find.byKey(const ValueKey('coach-panel'))).dy, greaterThan(300));
    await closeEditor(tester);
  });

  testWidgets('answering a check in the editor logs to mastery when unlocked', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late MasteryRepository mastery;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      mastery = MasteryRepository(db);
      await repo.settings.set('index_handwriting', '0');
      await db.delete('learning_items');
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i <= 20; i++) Offset(150 + i * 15.0, 300 + (i.isEven ? 0 : 20))])];
      await repo.saveNote(note);
      await repo.text.saveInkText(id, [const InkText(key: 'k', page: 0, text: 'the cat sat on the mat and then it slept', bounds: _area)], {'k'});
    });
    final nav = NavigationRequests();
    addTearDown(nav.dispose);
    nav.go(AtCoach(id, focusTopic: 'mat'));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, navigation: nav, masteryLog: mastery, ai: AiService(providers: [FakeModel(_reply)]))));
    await settleEditor(tester);
    await letRead(tester, 1500);

    expect(find.text('mat'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('coach-option-0')));
    await letRead(tester, 500);

    final rows = (await tester.runAsync(() => mastery.inNotes({id})))!;
    expect(rows, hasLength(1));
    expect(rows.single.score, 1.0);
    expect(rows.single.page, 0);
    expect(rows.single.kind, MasteryEntry.quiz);
    expect(rows.single.ref, 'coach');
    await closeEditor(tester);
  });

  testWidgets('panel supports focus topic dialog, auto-skip toggle, check callback, and flashcard saving', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prompts = <String>[];
    final answered = <(int, bool)>[];
    final autoSkipChanges = <bool>[];
    final madeCards = <(int, String, String)>[];
    final store = CoachStore.memory('n1');
    final coach = CoachController(
      CoachSource(
        pages: () async => [
          'Lecture 1\nIntroduction',
          'Gradient descent minimizes the loss function step by step using derivatives of the objective. It starts somewhere, looks at the slope where it stands, moves a little against it, and repeats this until the slope is nearly flat or the steps run out.',
        ],
        model: () => (prompt, {cancel}) async {
          prompts.add(prompt.system);
          return _reply;
        },
      ),
      store,
      autoSkip: true,
      topics: const [CoachTopicOption(title: 'Optimization', fromPage: 1, toPage: 1)],
      onCheckAnswered: (page, correct) async => answered.add((page, correct)),
    );
    addTearDown(coach.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 800,
          child: CoachPanel(
            coach: coach,
            onClose: () {},
            onShowPage: (_) {},
            ask: () => null,
            onAutoSkipChanged: autoSkipChanges.add,
            onMakeCard: (page, front, back) async {
              madeCards.add((page, front, back));
              return true;
            },
          ),
        ),
      ),
    ));
    await coach.load();
    await tester.pumpAndSettle();

    // Auto-skip skipped the title slide and shows the skipped banner.
    expect(coach.page, 1);
    expect(find.byKey(const ValueKey('coach-skipped-banner')), findsOneWidget);

    // Toggle auto-skip off.
    await tester.tap(find.byKey(const ValueKey('coach-autoskip')));
    await tester.pumpAndSettle();
    expect(coach.autoSkip, isFalse);
    expect(autoSkipChanges, [false]);

    // Open focus topic dialog and apply a custom focus topic.
    await tester.tap(find.byKey(const ValueKey('coach-focus')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('coach-focus-input')), 'derivatives');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(coach.focusTopic, 'derivatives');
    expect(prompts.last, contains('derivatives'));

    // Save lesson card.
    await tester.tap(find.byKey(const ValueKey('coach-save-card')));
    await tester.pumpAndSettle();
    expect(madeCards, hasLength(1));
    expect(madeCards.first.$1, 1);
    expect(madeCards.first.$2, 'Where?');
    expect(madeCards.first.$3, 'On the mat');

    // Answer check wrongly -> invokes onCheckAnswered and shows missed-card button.
    await tester.tap(find.byKey(const ValueKey('coach-option-1')));
    await tester.pumpAndSettle();
    expect(answered, [(1, false)]);
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('coach-missed-card')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('coach-missed-card')));
    await tester.pumpAndSettle();
    expect(madeCards, hasLength(2));
    expect(madeCards.last.$1, 1);
    expect(madeCards.last.$2, 'Where?');
    expect(madeCards.last.$3, 'On the mat\nIt says so.');
  });

  testWidgets('the way back to the session says whether the walk got to its end', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      await repo.settings.set('index_handwriting', '0');
      await db.delete('learning_items');
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i <= 20; i++) Offset(150 + i * 15.0, 300 + (i.isEven ? 0 : 20))])];
      await repo.saveNote(note);
      await repo.text.saveInkText(id, [const InkText(key: 'k', page: 0, text: 'the cat sat on the mat and then it slept', bounds: _area)], {'k'});
    });
    final told = <bool>[];
    final nav = NavigationRequests();
    addTearDown(nav.dispose);
    nav.go(AtCoach(id, autoSkip: false, back: (context, finished) => told.add(finished)));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, navigation: nav, ai: AiService(providers: [FakeModel(_reply)]))));
    await settleEditor(tester);
    await letRead(tester, 1500);

    await tester.tap(find.byKey(const ValueKey('coach-header-back')));
    await tester.tap(find.byKey(const ValueKey('coach-next')));
    await letRead(tester, 300);
    await tester.tap(find.byKey(const ValueKey('coach-session')));
    expect(told, [false, true]);
    await closeEditor(tester);
  });

  for (final language in ['en', 'de']) {
  testWidgets('sparse slides have one lesson and a chip for each, also on a narrow screen with large text ($language)', (tester) async {
    AppLanguage.instance = AppLanguage.inMemory(language);
    addTearDown(() => AppLanguage.instance = AppLanguage.inMemory());
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final shown = <int>[];
    final coach = CoachController(
      CoachSource(pages: () async => ['All cells have a thin membrane around all of them', 'Most of the cells have a nucleus deep inside of them', 'Every one of the cells makes its own proteins too'], model: () => (prompt, {cancel}) async => _reply),
      CoachStore.memory('n1'),
    );
    addTearDown(coach.dispose);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.6)), child: child!),
      home: Scaffold(body: CoachPanel(coach: coach, onClose: () {}, onShowPage: shown.add, ask: () => null, onBackToSession: () {})),
    ));
    await coach.load();
    await tester.pumpAndSettle();
    expect(find.text(tr('Slides {from}-{to}', {'from': 1, 'to': 3})), findsOneWidget);
    expect(shown.last, 0);
    for (var p = 0; p < 3; p++) {
      expect(find.byKey(ValueKey('coach-page-$p')), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('coach-page-2')));
    await tester.pumpAndSettle();
    expect(shown.last, 2);
    expect(coach.page, 0);
    await tester.tap(find.byKey(const ValueKey('coach-next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('coach-recap-0')), findsOneWidget);
    expect(find.text('1-3'), findsOneWidget);
    expect(find.byKey(const ValueKey('coach-session')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  }
}
