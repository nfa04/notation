import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/locked_study.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/picture_refs.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/card_sync.dart';
import 'package:notes/ink/ink_recognizer.dart';
import 'package:notes/ink/pad_reading.dart';
import 'package:notes/ink/pad_strokes.dart';
import 'package:notes/l10n/language.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/grades.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/screens/mock_exam_screen.dart';
import 'package:notes/screens/quiz_runner.dart';
import 'package:notes/screens/review_view.dart';
import 'package:notes/screens/written_answer.dart';
import 'package:notes/widgets/writing_pad.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/temp_dir.dart';

/// A reader that says what it is told to: [says], or what [hold] is completed with.
class _Reader extends InkRecognizer {
  String says;
  Completer<String>? hold;
  int calls = 0;
  _Reader([this.says = '']);

  @override
  Future<String> recognize(List<DrawingStroke> strokes) {
    calls++;
    return hold?.future ?? Future.value(says);
  }

  @override
  HandwritingStatus get status => HandwritingStatus.installed;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  int get sizeMb => 1;
  @override
  Future<void> load() async {}
  @override
  Future<void> install() async {}
  @override
  Future<void> remove() async {}
}

const _rest = Duration(milliseconds: 50);
final _t0 = DateTime(2026, 12, 1, 10);

void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late NoteRepository notes;
  late CardRepository cards;
  late MasteryRepository mastery;
  late QuizRepository quizzes;

  Future<void> data(WidgetTester tester, Future<void> Function() fill) => tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('written_');
        addTearDown(() => deleteTree(dir));
        db = await AppDatabase.open(path: '${dir.path}/n.db');
        notes = NoteRepository(db);
        cards = CardRepository(db, settings: SettingsRepository(db));
        mastery = MasteryRepository(db);
        quizzes = QuizRepository(LearningRepository(db));
        await fill();
      });

  Future<Set<String>> pictureIds() async => {for (final r in await db.query('card_pictures', columns: ['id'])) r['id'] as String};

  /// Lets the database and the drawing of pictures, which run for real, go on: many rounds, as each step waits for the one before.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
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

  /// One short line on the pad [at] (there is one for each gap), with a pen or a finger.
  Future<void> write(WidgetTester tester, {int at = 0, PointerDeviceKind kind = PointerDeviceKind.stylus}) async {
    final pad = find.byKey(const ValueKey('writing-pad')).at(at);
    await tester.ensureVisible(pad);
    await tester.pumpAndSettle();
    final g = await tester.startGesture(tester.getCenter(pad) - const Offset(40, 0), kind: kind);
    await g.moveBy(const Offset(20, 8));
    await g.moveBy(const Offset(20, -8));
    await g.up();
    await tester.pump();
  }

  /// Past the rest after which the writing is read.
  Future<void> read(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
  }

  void size(WidgetTester tester, double width, double height) {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  VoidCallback? pressed(WidgetTester tester, String key) => tester.widget<ButtonStyleButton>(find.byKey(ValueKey(key))).onPressed;

  group('a quiz answered by hand', () {
    Future<(String, String)> quiz(WidgetTester tester, List<QuizItem> Function(String note) questions) async {
      late String note, id;
      await data(tester, () async {
        note = await notes.createNote(title: 'Cells');
        id = await quizzes.create(name: 'q', questions: questions(note));
      });
      return (note, id);
    }

    Future<void> open(WidgetTester tester, String id, String note, {PadReader? reader}) async {
      await tester.pumpWidget(MaterialApp(home: QuizRunnerScreen(quizzes: quizzes, quizId: id, cards: cards, mastery: mastery, noteTitles: {note: 'Cells'}, reader: reader)));
      await settle(tester);
      await tap(tester, 'quiz-start');
      await tap(tester, 'answer-write');
    }

    testWidgets('it is read, can be corrected, is marked and kept with its picture, and the card of a wrong one shows it', (tester) async {
      size(tester, 800, 1200);
      final (note, id) = await quiz(tester, (note) => [QuizItem(type: QuizType.free, prompt: 'Cell division?', answer: 'Mitosis', noteId: note)]);
      final text = _Reader('mitosos');
      await open(tester, id, note, reader: PadReader(text: text, rest: _rest));
      await write(tester);
      await read(tester);
      expect(find.text('mitosos'), findsOneWidget);
      await tap(tester, 'pad-edit');
      await tester.enterText(find.byKey(const ValueKey('pad-field')), 'meiosis');
      await tester.pump();
      await tap(tester, 'quiz-show');
      expect(find.byKey(const ValueKey('writing-pad')), findsOneWidget, reason: 'the writing stands beside the expected answer');
      await tap(tester, 'quiz-self-wrong');
      await tap(tester, 'quiz-next');
      expect(tester.takeException(), isNull);
      // the review shows it under the answer of the card
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(MaterialApp(home: ReviewScreen(cards: cards, source: note, clock: () => DateTime.now().add(const Duration(days: 1)))));
      await settle(tester);
      expect(find.byKey(const ValueKey('ink-picture')), findsNothing, reason: 'not on the question');
      await tap(tester, 'flashcard-flip');
      expect(find.byKey(const ValueKey('ink-picture')), findsOneWidget);
      await tester.runAsync(() async {
        final answer = (await quizzes.load(id))!.attempts.single.answers.single;
        expect(answer.answer, 'meiosis');
        expect(answer.correct, isFalse);
        expect(answer.picture, isNotNull);
        expect(await cards.picture(answer.picture!), isNotNull);
        final card = (await cards.all(source: note)).single;
        expect(card.card.media?[inkMediaKey], answer.picture);
        // the picture stays while something names it, and goes when nothing does
        await cards.prunePictures();
        expect(await pictureIds(), {answer.picture});
        await quizzes.delete(id);
        expect(await pictureIds(), {answer.picture}, reason: 'the card still shows it');
        await cards.remove(card.id);
        expect(await pictureIds(), isEmpty);
      });
    });

    testWidgets('maths goes to the formula reader', (tester) async {
      size(tester, 800, 1200);
      final (note, id) = await quiz(tester, (note) => [QuizItem(type: QuizType.free, prompt: 'Square?', answer: r'$x^2$', noteId: note)]);
      final text = _Reader(r'$x2$'), math = _Reader('x^{2}');
      await open(tester, id, note, reader: PadReader(text: text, math: math, rest: _rest));
      await write(tester);
      await read(tester);
      expect(math.calls, 1);
      await tap(tester, 'pad-edit');
      expect(tester.widget<TextField>(find.byKey(const ValueKey('pad-field'))).controller!.text, r'$x^{2}$');
    });

    testWidgets('a slow reading is waited for, never marked as an empty answer', (tester) async {
      size(tester, 800, 1200);
      final (note, id) = await quiz(tester, (note) => [QuizItem(type: QuizType.cloze, prompt: 'ATP is made in the {{c1::mitochondrion}}', noteId: note)]);
      final text = _Reader()..hold = Completer<String>();
      await open(tester, id, note, reader: PadReader(text: text, rest: _rest));
      await write(tester);
      await read(tester);
      expect(find.byKey(const ValueKey('pad-reading')), findsOneWidget);
      expect(pressed(tester, 'quiz-check'), isNull);
      expect(find.text('Reading...'), findsOneWidget);
      text.hold!.complete('mitochondrion');
      await tester.pump();
      await tester.pump();
      expect(pressed(tester, 'quiz-check'), isNotNull);
      await tap(tester, 'quiz-check');
      expect(find.byKey(const ValueKey('quiz-right')), findsOneWidget);
    });

    testWidgets('writing that could not be read is not marked as wrong', (tester) async {
      size(tester, 800, 1200);
      final (note, id) = await quiz(tester, (note) => [QuizItem(type: QuizType.cloze, prompt: 'ATP is made in the {{c1::mitochondrion}}', noteId: note)]);
      await open(tester, id, note, reader: PadReader(text: _Reader(''), rest: _rest));
      await write(tester);
      await read(tester);
      expect(find.byKey(const ValueKey('pad-failed')), findsOneWidget);
      expect(pressed(tester, 'quiz-check'), isNull);
      expect(find.byKey(const ValueKey('quiz-show')), findsOneWidget, reason: 'the person can compare and mark it themself');
    });

    testWidgets('without the handwriting model the person marks it, with the writing beside the answer', (tester) async {
      size(tester, 400, 900);
      final (note, id) = await quiz(tester, (note) => [
            QuizItem(type: QuizType.free, prompt: 'Why?', answer: 'Because', noteId: note),
            QuizItem(type: QuizType.cloze, prompt: 'ATP is made in the {{c1::mitochondrion}}', noteId: note),
          ]);
      await open(tester, id, note, reader: PadReader(rest: _rest));
      await write(tester);
      expect(find.byKey(const ValueKey('pad-no-model')), findsOneWidget);
      await tap(tester, 'quiz-show');
      expect(find.byKey(const ValueKey('quiz-expected')), findsOneWidget);
      expect(find.byKey(const ValueKey('writing-pad')), findsOneWidget);
      await tap(tester, 'quiz-self-right');
      await tap(tester, 'quiz-next');
      await write(tester);
      expect(find.byKey(const ValueKey('quiz-check')), findsNothing);
      await tap(tester, 'quiz-show');
      expect(find.byKey(const ValueKey('quiz-solution')), findsOneWidget);
      await tap(tester, 'quiz-self-wrong');
      await tap(tester, 'quiz-next');
      expect(find.text('1 of 2 right'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final answers = (await quizzes.load(id))!.attempts.single.answers;
        expect([for (final a in answers) a.picture != null], [true, true]);
      });
    });

    testWidgets('marked at the end: the writing and what it says are still there', (tester) async {
      size(tester, 800, 1200);
      final (note, id) = await quiz(tester, (note) => [QuizItem(type: QuizType.free, prompt: 'Why?', answer: 'Because', noteId: note)]);
      await tester.pumpWidget(MaterialApp(home: QuizRunnerScreen(quizzes: quizzes, quizId: id, cards: cards, noteTitles: {note: 'Cells'}, reader: PadReader(text: _Reader('because'), rest: _rest))));
      await settle(tester);
      await tap(tester, 'quiz-feedback-end');
      await tap(tester, 'quiz-start');
      await tap(tester, 'answer-write');
      await write(tester);
      await read(tester);
      await tap(tester, 'quiz-next');
      expect(find.byKey(const ValueKey('writing-pad')), findsOneWidget);
      expect(find.text('because'), findsOneWidget);
      expect(find.byKey(const ValueKey('pad-edit')), findsNothing);
      await tap(tester, 'quiz-self-right');
      expect(find.text('1 of 1 right'), findsOneWidget);
      await tester.runAsync(() async => expect((await quizzes.load(id))!.attempts.single.answers.single.answer, 'because'));
    });
  });

  testWidgets('an attempt from before answers had pictures loads', (tester) async {
    await data(tester, () async {
      final id = await quizzes.create(name: 'q', questions: const [QuizItem(type: QuizType.free, prompt: 'p', answer: 'a')]);
      await quizzes.store.put(LearningRepository.quizGroup(id), 'attempt', {
        'at': _t0.millisecondsSinceEpoch,
        'answers': [
          {'q': 'x', 'correct': true, 'score': 10, 'answer': 'typed'}
        ],
      });
      final answer = (await quizzes.load(id))!.attempts.single.answers.single;
      expect((answer.answer, answer.picture), ('typed', null));
      expect(answer.toData().containsKey('pic'), isFalse);
    });
  });

  testWidgets('the picture on a card goes with it to other devices and into a locked note', (tester) async {
    await data(tester, () async {
      await cards.addAll('n1', const [Flashcard('Why?', 'Because')], now: _t0);
      final id = (await cards.all()).single.id;
      final picture = await cards.putPicture(Uint8List.fromList(const [1, 2, 3]), width: 1, height: 1);
      await cards.setInkPicture(id, picture);
      final study = await LockedStudy(db, null).collect('n1');
      expect((study['pictures'] as Map).keys, [picture]);
      expect(CardSync.picturesOf((study['cards'] as List).cast<Map<String, Object?>>()), {picture});
    });
  });

  testWidgets('a finger writes while no pen was seen, and no longer once one was', (tester) async {
    final ink = PadStrokes();
    addTearDown(ink.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: WritingPad(ink: ink, height: 240))));
    await write(tester, kind: PointerDeviceKind.touch);
    expect(ink.strokes.length, 1);
    await write(tester);
    expect(ink.strokes.length, 2);
    await write(tester, kind: PointerDeviceKind.touch);
    expect(ink.strokes.length, 2);
    expect(find.byKey(const ValueKey('pad-pen-only')), findsNothing, reason: 'the hand that holds the pen is told nothing');
    // taking back and clearing
    await tester.tap(find.byKey(const ValueKey('pad-clear')));
    await tester.pump();
    expect(ink.strokes, isEmpty);
    await tester.tap(find.byKey(const ValueKey('pad-undo')));
    await tester.pump();
    expect(ink.strokes.length, 2);
    // the eraser takes what it crosses
    await tester.tap(find.byKey(const ValueKey('pad-eraser')));
    await tester.pump();
    await write(tester);
    expect(ink.strokes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('that a pen was seen in the editor counts on the pad too', (tester) async {
    await data(tester, () => SettingsRepository(db).set('pen_seen', '1'));
    final ink = PadStrokes();
    addTearDown(ink.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: WritingPad(ink: ink, height: 240, settings: SettingsRepository(db)))));
    await settle(tester);
    await write(tester, kind: PointerDeviceKind.touch);
    expect(ink.strokes, isEmpty);
    expect(find.byKey(const ValueKey('pad-pen-only')), findsOneWidget, reason: 'a finger is told why nothing came of it');
  });

  testWidgets('writing on the pad does not scroll what is behind it', (tester) async {
    final ink = PadStrokes();
    addTearDown(ink.dispose);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ListView(controller: scroll, children: [WritingPad(ink: ink, height: 240), const SizedBox(height: 2000)]))));
    await tester.drag(find.byKey(const ValueKey('writing-pad')), const Offset(0, -150), kind: PointerDeviceKind.touch);
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    expect(ink.strokes.length, 1);
  });

  testWidgets('the flashcard review remembers for each deck whether it is answered by hand', (tester) async {
    size(tester, 800, 1200);
    await data(tester, () async {
      await cards.addAll('one', const [Flashcard('first?', 'a')], now: _t0);
      await cards.addAll('two', const [Flashcard('second?', 'b')], now: _t0);
    });
    Future<void> review(String source) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(MaterialApp(home: ReviewScreen(cards: cards, source: source, clock: () => _t0, reader: PadReader(text: _Reader('a'), rest: _rest))));
      await settle(tester);
    }

    await review('one');
    expect(find.byKey(const ValueKey('writing-pad')), findsNothing);
    await tap(tester, 'answer-write');
    expect(find.byKey(const ValueKey('writing-pad')), findsOneWidget);
    await review('two');
    expect(find.byKey(const ValueKey('writing-pad')), findsNothing);
    await review('one');
    expect(find.byKey(const ValueKey('writing-pad')), findsOneWidget);
    await write(tester);
    await read(tester);
    await tap(tester, 'flashcard-flip');
    expect(find.byKey(const ValueKey('flashcard-back')), findsOneWidget);
    expect(find.byKey(const ValueKey('writing-pad')), findsOneWidget);
    await tap(tester, 'review-good');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a practice exam answered by hand: handing in waits for the reading, and a wrong card shows the writing', (tester) async {
    size(tester, 900, 1600);
    late MockExamRepository exams;
    late CourseRepository courses;
    late List<String> ids;
    await data(tester, () async {
      exams = MockExamRepository(notes.settings);
      courses = CourseRepository(notes.settings);
      await cards.addAll('n1', const [Flashcard('Capital of France?', 'Paris'), Flashcard('2 + 2?', '4')], now: _t0);
      await courses.save(const Course(folderId: 'f1', scale: GradeScale.swiss));
      ids = [for (final c in await cards.all()) c.id];
    });
    final exam = MockExam(id: 'e1', courseId: 'f1', title: 'Practice', minutes: 30, cardIds: ids, startedAt: _t0);
    await tester.runAsync(() => exams.save(exam));
    final text = _Reader()..hold = Completer<String>();
    await tester.pumpWidget(MaterialApp(home: MockExamScreen(exam: exam, cards: cards, exams: exams, courses: courses, clock: () => _t0, reader: PadReader(text: text, rest: _rest))));
    await settle(tester);
    await tap(tester, 'answer-write');
    await write(tester);
    await read(tester);
    expect(pressed(tester, 'exam-hand-in'), isNull);
    text.hold!.complete('London');
    await tester.pump();
    await tester.pump();
    expect(pressed(tester, 'exam-hand-in'), isNotNull);
    await tap(tester, 'exam-hand-in');
    expect(find.byKey(const ValueKey('ink-picture')), findsOneWidget);
    expect(find.text('London'), findsOneWidget);
    await tap(tester, 'exam-mark-wrong');
    await tap(tester, 'exam-mark-right');
    await settle(tester);
    await tester.runAsync(() async {
      final kept = (await exams.load('e1'))!;
      expect(kept.answers[ids.first], 'London');
      final picture = kept.pictures[ids.first]!;
      expect((await cards.byIds(ids))[ids.first]!.card.media?[inkMediaKey], picture);
      await cards.prunePictures();
      expect(await pictureIds(), {picture});
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('the pad and its switch fit a small phone, in German and with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final before = AppLanguage.instance;
    addTearDown(() => AppLanguage.instance = before);
    AppLanguage.instance = AppLanguage.inMemory('de');
    final answer = PadAnswer(PadReader(text: _Reader('die Mitochondrien'), rest: _rest));
    addTearDown(answer.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(body: SingleChildScrollView(child: Column(children: [TypeWriteSwitch(write: true, onChanged: (_) {}), WrittenAnswer(answer: answer)]))),
    ));
    expect(tester.takeException(), isNull);
    await write(tester);
    await tester.pump(_rest * 2);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pad-read')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('pad-edit')));
    await tester.tap(find.byKey(const ValueKey('pad-edit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pad-field')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
