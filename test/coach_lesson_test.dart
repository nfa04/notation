import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/coach/coach_lesson.dart';
import 'package:notes/coach/coach_quotes.dart';
import 'package:notes/coach/coach_state.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

const _reply = '''
EXPLAIN: This page is about cells.
It matters because everything is made of them.
REMEMBER: The cell is the unit of life.
QUOTE: "the basic unit of life"
QUOTE: membrane keeps the inside apart
QUESTION: What is the cell?
A: A tissue
B: The unit of life
C: An organ
ANSWER: B
WHY: Everything alive is made of cells.
''';

/// A page of lines, each word 10 wide and 10 high, the lines 20 apart.
PdfPageWords _page(List<String> lines) => PdfPageWords(pageWidth: 600, pageHeight: 800, lines: [
      for (final (l, line) in lines.indexed)
        PdfTextLine(xMin: 0, yMin: l * 20.0, xMax: 600, yMax: l * 20.0 + 10, text: line, words: [
          for (final (i, w) in line.split(' ').indexed)
            PdfTextWord(xMin: i * 10.0, yMin: l * 20.0, xMax: i * 10.0 + 9, yMax: l * 20.0 + 10, text: w, startIndex: 0, endIndex: w.length),
        ]),
    ]);

void main() {
  group('parseLesson', () {
    test('reads the labelled lines', () {
      final lesson = parseLesson(_reply)!;
      expect(lesson.explanation, 'This page is about cells. It matters because everything is made of them.');
      expect(lesson.remember, 'The cell is the unit of life.');
      expect(lesson.quotes, ['the basic unit of life', 'membrane keeps the inside apart']);
      expect(lesson.check!.options, ['A tissue', 'The unit of life', 'An organ']);
      expect(lesson.check!.answer, 1);
      expect(lesson.check!.why, 'Everything alive is made of cells.');
      expect(CoachLesson.fromJson(lesson.toJson())!.toJson(), lesson.toJson());
    });

    test('takes bold labels and thinking out', () {
      final lesson = parseLesson('<think>hm</think>**EXPLAIN:** Short.\n**QUOTE:** a few words here')!;
      expect(lesson.explanation, 'Short.');
      expect(lesson.quotes, ['a few words here']);
      expect(lesson.check, isNull);
    });

    test('leaves out a check that is not whole', () {
      expect(parseLesson('EXPLAIN: x\nQUESTION: y\nA: only one\nANSWER: A')!.check, isNull);
      expect(parseLesson('EXPLAIN: x\nQUESTION: y\nA: a\nB: b\nANSWER: D')!.check, isNull);
    });

    test('a reply without labels is the explanation; nothing is nothing', () {
      expect(parseLesson('Just some words.')!.explanation, 'Just some words.');
      expect(parseLesson(''), isNull);
      expect(parseLesson('QUESTION: without an explanation'), isNull);
    });
  });

  group('quoteRects', () {
    final page = _page(['The cell is the basic unit', 'of life. Infor-', 'mation is kept inside']);

    test('finds words across lines, one rectangle a line', () {
      expect(quoteRects(page, 'basic unit of life'), [const Rect.fromLTRB(40, 0, 59, 10), const Rect.fromLTRB(0, 20, 19, 30)]);
    });

    test('finds a word divided at the end of a line', () => expect(quoteRects(page, 'information is kept'), hasLength(2)));

    test('does not light what is not there', () {
      expect(quoteRects(page, 'the cell wall'), isEmpty);
      // (part of a word is not a word)
      expect(quoteRects(page, 'asic unit'), isEmpty);
      expect(quoteRects(page, ''), isEmpty);
    });

    test('a quote is looked for in text the same way', () {
      expect(quoteInText('Basic  unit\nof life', 'unit of life!'), isTrue);
      expect(quoteInText('Basic unit of life', 'unit of death'), isFalse);
    });
  });

  test('a title page is thin', () {
    expect(isThinPage('Chapter 2'), isTrue);
    expect(isThinPage('The cell is the basic unit of all living things'), isFalse);
  });

  group('lessonPrompt and retellPrompt focus & depth', () {
    test('adjusts EXPLAIN instruction by depth', () {
      final quick = lessonPrompt(pageText: 'Some page text', page: 0, depth: CoachDepth.quick);
      final standard = lessonPrompt(pageText: 'Some page text', page: 0);
      final deep = lessonPrompt(pageText: 'Some page text', page: 0, depth: CoachDepth.deep);

      expect(quick.system, contains('EXPLAIN: one or two concise sentences giving only the core point of this page'));
      expect(standard.system, contains('EXPLAIN: two to four short sentences, spoken to the student, saying what this page is about, what matters on it and how it connects to what came before'));
      expect(deep.system, contains('EXPLAIN: four to six clear sentences explaining the intuition, underlying reasoning, and how it connects to what came before'));
      expect(standard.system, isNot(contains('Focus your explanation')));
    });

    test('includes trimmed focusTopic in lessonPrompt and ignores whitespace', () {
      final focused = lessonPrompt(pageText: 'Some page text', page: 0, focusTopic: '  ATP synthesis  ');
      expect(focused.system, contains(' Focus your explanation, quotes, takeaway, and question specifically on: "ATP synthesis". If this page only relates indirectly to that focus, state the connection briefly.'));

      final blank = lessonPrompt(pageText: 'Some page text', page: 0, focusTopic: '   ');
      expect(blank.system, isNot(contains('Focus your explanation')));
    });

    test('appends focusTopic to retellPrompt when non-empty', () {
      final focusedSimpler = retellPrompt(CoachRetelling.simpler, pageText: 'Text', explanation: 'Expl', focusTopic: '  mitosis ');
      expect(focusedSimpler.user, endsWith(' Keep the focus on "mitosis".'));

      final focusedExample = retellPrompt(CoachRetelling.example, pageText: 'Text', explanation: 'Expl', focusTopic: 'meiosis');
      expect(focusedExample.user, endsWith(' Keep the focus on "meiosis".'));

      final plain = retellPrompt(CoachRetelling.simpler, pageText: 'Text', explanation: 'Expl', focusTopic: '  ');
      expect(plain.user, isNot(contains('Keep the focus on')));
    });
  });

  group('coachPageKey', () {
    const rich = 'The cell is the basic unit of all living things on earth';
    const thin = 'Title';

    test('preserves exact legacy key when unfocused and standard depth', () {
      expect(coachPageKey(rich, 2), 't${NoteSorter.hashOf(rich.trim()).toRadixString(36)}');
      expect(coachPageKey(rich, 2, focusTopic: '   ', depth: CoachDepth.standard), 't${NoteSorter.hashOf(rich.trim()).toRadixString(36)}');
      expect(coachPageKey(thin, 3), 'p3');
      expect(coachPageKey(thin, 3, focusTopic: '', depth: CoachDepth.standard), 'p3');
    });

    test('produces distinct keys for focusTopic and non-standard depth', () {
      final base = coachPageKey(rich, 0);
      final quick = coachPageKey(rich, 0, depth: CoachDepth.quick);
      final deep = coachPageKey(rich, 0, depth: CoachDepth.deep);
      final focused = coachPageKey(rich, 0, focusTopic: 'ATP');
      final focusedQuick = coachPageKey(rich, 0, focusTopic: '  atp  ', depth: CoachDepth.quick);
      final otherFocus = coachPageKey(rich, 0, focusTopic: 'DNA');

      expect({base, quick, deep, focused, focusedQuick, otherFocus}, hasLength(6));
      expect(quick, endsWith(':dq'));
      expect(deep, endsWith(':dd'));
      expect(focused, '$base:f${NoteSorter.hashOf('atp').toRadixString(36)}');
      expect(focusedQuick, '$base:dq:f${NoteSorter.hashOf('atp').toRadixString(36)}');
    });
  });

  group('CoachStore persistence and summaries', () {
    setUpAll(AppDatabase.initFfi);

    late Database db;
    late LearningRepository repo;
    late NoteRepository notes;

    setUp(() async {
      final dir = Directory.systemTemp.createTempSync('coach_lesson_store');
      addTearDown(() => deleteTreeSync(dir));
      db = await AppDatabase.open(path: '${dir.path}/notes.db');
      repo = LearningRepository(db);
      notes = NoteRepository(db);
    });

    tearDown(() => db.close());

    test('persists focusTopic and depth in the place row', () async {
      final note = await notes.createNote();
      final store = CoachStore(repo, note);
      await store.setPlace(2, focusTopic: '  enzymes  ', depth: CoachDepth.deep);

      final reloaded = CoachStore(repo, note);
      await reloaded.load();
      expect(reloaded.place, 2);
      expect(reloaded.focusTopic, 'enzymes');
      expect(reloaded.depth, CoachDepth.deep);

      final items = await repo.list(LearningRepository.coachGroup(note));
      expect(items, hasLength(1));
      expect(items.single.kind, 'place');
      expect(items.single.data, {'page': 2, 'f': 'enzymes', 'd': 'deep'});

      await reloaded.setPreferences(depth: CoachDepth.quick);
      final afterPref = CoachStore(repo, note);
      await afterPref.load();
      expect(afterPref.place, 2);
      expect(afterPref.focusTopic, 'enzymes');
      expect(afterPref.depth, CoachDepth.quick);

      await afterPref.setPreferences(clearFocus: true, depth: CoachDepth.standard);
      final cleared = CoachStore(repo, note);
      await cleared.load();
      expect(cleared.place, 2);
      expect(cleared.focusTopic, isNull);
      expect(cleared.depth, CoachDepth.standard);

      final clearedRow = (await repo.list(LearningRepository.coachGroup(note))).single;
      expect(clearedRow.data, {'page': 2});
    });

    test('listActive orders by updatedAt descending and counts visited and missed', () async {
      final n1 = await notes.createNote();
      final n2 = await notes.createNote();
      final n3 = await notes.createNote();

      final s1 = CoachStore(repo, n1);
      await s1.setPlace(1, focusTopic: 'cells');
      s1.page('k1')
        ..visited = true
        ..lesson = const CoachLesson(explanation: 'e', check: CoachCheck('q', ['a', 'b'], 0))
        ..picked = 1;
      await s1.save('k1');
      s1.page('k2')
        ..visited = true
        ..lesson = const CoachLesson(explanation: 'e', check: CoachCheck('q', ['a', 'b'], 0))
        ..picked = 0;
      await s1.save('k2');
      s1.page('k3').visited = false;
      await s1.save('k3');

      await Future<void>.delayed(const Duration(milliseconds: 20));

      final s2 = CoachStore(repo, n2);
      await s2.setPlace(4);

      // n3 has only an unvisited page and no place -> excluded from listActive.
      final s3 = CoachStore(repo, n3);
      s3.page('k1').visited = false;
      await s3.save('k1');

      final active = await CoachStore.listActive(repo);
      expect(active.map((p) => p.noteId).toList(), [n2, n1]);
      expect(active[0].lastPage, 4);
      expect(active[0].visitedCount, 0);
      expect(active[0].missedCount, 0);
      expect(active[0].focusTopic, isNull);

      expect(active[1].lastPage, 1);
      expect(active[1].visitedCount, 2);
      expect(active[1].missedCount, 1);
      expect(active[1].focusTopic, 'cells');
      expect(active[0].updatedAt, greaterThanOrEqualTo(active[1].updatedAt));

      final summary = await CoachStore.summaryOf(repo, n1);
      expect(summary.visited, 2);
      expect(summary.missed, 1);
      expect(summary.pages, hasLength(3));
    });
  });
}
