import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/grades.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/review/mock_paper.dart';
import 'package:notes/review/study_generate.dart';
import 'package:notes/screens/mock_exam_screen.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_model.dart';
import 'support/native_libs.dart';
import 'support/temp_dir.dart';

const _reply = 'Q: Why do cells need a membrane?\nA: It keeps the inside apart from the outside and controls what passes.\nPage: 2\n\n'
    'Q: Compare the two kinds of transport.\nA: Passive needs no energy; active does.\n\n'
    'Q: What does the nucleus hold?\nA: The DNA.\n';

void main() {
  setUpAll(AppDatabase.initFfi);
  final pdfium = pdfiumLibrary();

  test('the assistant is asked for exam questions with model answers, spread over the notes that have text', () async {
    final model = FakeModel(_reply);
    final maker = StudyMaterialMaker(
      pageTexts: (id) async => id == 'bio' ? {0: 'Cells have membranes. ' * 20, 1: 'Transport across membranes. ' * 20} : const {},
      documentText: (id) async => id == 'chem' ? 'Atoms and bonds. ' * 40 : '',
      model: () => model,
      enabled: () => true,
    );
    final got = await maker.makeExamQuestions(['bio', 'chem', 'empty'], 3);
    expect(got.length, 3, reason: 'one note gave three, the other would give the rest');
    expect(model.prompts.length, 2, reason: 'a request for each note with text, none for the one without');
    expect(model.prompts.first.system, contains('exam questions'));
    expect(model.prompts.first.user, contains('[Page 1]'));
    expect({for (final q in got) q.noteId}, {'bio', 'chem'});
    expect(got.first.card.back, startsWith('It keeps the inside apart'));
    model.current = ProviderStateForTest.notReady;
    await expectLater(maker.makeExamQuestions(['bio'], 2), throwsA(isA<StateError>()));
  });

  test('how weak a note is, from the marks: under 60 % of the points', () {
    const exam = MockExam(
      id: 'e',
      title: 't',
      minutes: 10,
      cardIds: ['a', 'b', 'c', 'd'],
      marks: {'a': Mark.right, 'b': Mark.right, 'c': Mark.wrong, 'd': Mark.partly},
    );
    expect(weakSources(exam, {'a': 'n1', 'b': 'n1', 'c': 'n2', 'd': 'n2'}), {'n2'}, reason: 'n1 earned all its points, n2 a quarter');
    expect(weakSources(exam, {'a': 'n1', 'b': 'n1', 'c': 'n1', 'd': 'n1'}), isEmpty, reason: '2.5 of 4 points is 62 %');
  });

  Future<void> wait(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 60 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
  }

  Future<(NoteRepository, CardRepository, MockExamRepository, CourseRepository, Database)> open(WidgetTester tester) async {
    late NoteRepository repo;
    late CardRepository cards;
    late Database db;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('exam_sources_');
      addTearDown(() => deleteTree(dir));
      db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
      cards = CardRepository(db);
    });
    final courses = CourseRepository(repo.settings);
    await tester.runAsync(() => courses.save(const Course(folderId: 'f1', scale: GradeScale.swiss)));
    return (repo, cards, MockExamRepository(repo.settings), courses, db);
  }

  Future<void> start(WidgetTester tester, CardRepository cards, MockExamRepository exams, CourseRepository courses, List<String> notes, ExamTools tools, DateTime now) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            key: const ValueKey('go'),
            onPressed: () => startMockExam(context,
                course: courses.of('f1')!, title: 'Practice exam', noteIds: notes, cards: cards, exams: exams, courses: courses, tools: tools, clock: () => now),
            child: const Text('go'),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('go')));
    // (the cards and the notes are read first: the dialog comes when the database answered)
    await wait(tester, () => find.byKey(const ValueKey('exam-start')).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
  }

  testWidgets('an exam the assistant wrote: the questions are cards while it lasts, and only the ones missed stay', (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime(2026, 11, 27, 10);
    final (_, cards, exams, courses, _) = await open(tester);
    final model = FakeModel(_reply);
    final maker = StudyMaterialMaker(pageTexts: (id) async => {0: 'Cells have membranes. ' * 30}, documentText: (_) async => '', model: () => model, enabled: () => true);
    await start(tester, cards, exams, courses, ['bio'], ExamTools(maker: maker), now);

    // (no cards and no paper: the assistant is the only way, so there is nothing to choose)
    expect(find.byKey(const ValueKey('exam-source')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('exam-start')));
    await wait(tester, () => find.byKey(const ValueKey('exam-clock')).evaluate().isNotEmpty);
    await tester.pump(const Duration(seconds: 1)); // (the page slides in)
    expect(find.byKey(const ValueKey('exam-clock')), findsOneWidget);
    expect((await tester.runAsync(() => cards.all(source: 'bio')))!.length, 3);
    final saved = (await tester.runAsync(() => exams.all()))!.single;
    expect(saved.made.length, 3);

    await tester.tap(find.byKey(const ValueKey('exam-hand-in')));
    await wait(tester, () => find.byKey(const ValueKey('exam-solution')).evaluate().isNotEmpty);
    expect(find.textContaining('It keeps the inside apart'), findsOneWidget, reason: 'the model answer is shown when marking');
    for (final key in ['exam-mark-right', 'exam-mark-wrong', 'exam-mark-right']) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pump();
    }
    await wait(tester, () => find.byKey(const ValueKey('exam-score')).evaluate().isNotEmpty);
    expect(find.text('67 %'), findsOneWidget);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    expect((await tester.runAsync(() => cards.all(source: 'bio')))!.length, 1, reason: 'the two right ones are not kept as cards, the wrong one is');
  });

  testWidgets('an exam from a past paper: each page is a question, drawn from the PDF note', skip: !pdfium.existsSync(), timeout: const Timeout(Duration(minutes: 2)), (tester) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime(2026, 11, 27, 10);
    final (repo, cards, exams, courses, db) = await open(tester);
    late String note;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('paper_');
      addTearDown(() => deleteTree(dir));
      final doc = pw.Document();
      for (final t in ['Question 1', 'Question 2', 'Question 3']) {
        doc.addPage(pw.Page(build: (_) => pw.Center(child: pw.Text(t, style: const pw.TextStyle(fontSize: 40)))));
      }
      final path = (File('${dir.path}/paper.pdf')..writeAsBytesSync(await doc.save())).path;
      note = await repo.createNote(title: 'Exam 2025');
      await db.update('notes', {'pdf_path': path, 'pdf_name': 'paper.pdf', 'pdf_page_count': 3}, where: 'id = ?', whereArgs: [note]);
    });
    final reader = PaperReader(db);
    final found = (await tester.runAsync(() => reader.pdfNotes([note, 'someone-else'])))!;
    expect([for (final p in found) (p.title, p.pages)], [('Exam 2025', 3)]);

    await start(tester, cards, exams, courses, [note], ExamTools(papers: reader), now);
    expect(find.byKey(const ValueKey('exam-paper')), findsOneWidget);
    expect(find.text('Pages 1 to 3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('exam-start')));
    await wait(tester, () => find.byKey(const ValueKey('exam-clock')).evaluate().isNotEmpty);
    await tester.pump(const Duration(seconds: 1)); // (the page slides in)
    expect(find.byKey(const ValueKey('exam-clock')), findsOneWidget);

    final made = (await tester.runAsync(() => cards.all(source: note)))!;
    expect(made.length, 3);
    final regions = [for (final c in made) RegionCard.of(c.card)!]..sort((a, b) => a.page!.compareTo(b.page!));
    expect([for (final r in regions) r.page], [0, 1, 2]);
    expect(regions.first.width, greaterThan(500));
    expect(await tester.runAsync(() => cards.picture(regions.first.picture)), isNotNull);
    await wait(tester, () => find.byKey(const ValueKey('card-picture')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('card-picture')), findsOneWidget, reason: 'the page is the question');

    await tester.tap(find.byKey(const ValueKey('exam-hand-in')));
    await wait(tester, () => find.byKey(const ValueKey('exam-solution')).evaluate().isNotEmpty);
    for (final key in ['exam-mark-right', 'exam-mark-right', 'exam-mark-wrong']) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pump();
    }
    await wait(tester, () => find.byKey(const ValueKey('exam-score')).evaluate().isNotEmpty);
    // (removing a card that was right also lets go of its picture in the content store, so this waits for the count rather than a set time)
    var left = (await tester.runAsync(() => cards.all(source: note)))!;
    for (var i = 0; i < 50 && left.length > 1; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      left = (await tester.runAsync(() => cards.all(source: note)))!;
    }
    expect(left.length, 1, reason: 'only the page that was missed stays as a card');
    expect(RegionCard.of(left.single.card)!.page, 2);
    expect(left.single.schedule.lastReview, isNotNull, reason: 'it was answered again');
  });
}
