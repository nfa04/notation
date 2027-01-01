import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/coach/coach_controller.dart';
import 'package:notes/coach/coach_lesson.dart';
import 'package:notes/coach/coach_state.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/learning_sync.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

// (forty words and more, so that pages of these are not taken together)
const _more = ' and it is written here at some length so that a page of it is not one of the sparse ones that are gone through together with their neighbours in one group';
const _cells = 'The cell is the basic unit of all living things on earth$_more';
const _dna = 'The nucleus holds the DNA that tells the cell what it does$_more';

/// A sparse page: [words] words, told apart by [name].
String _sparse(String name, [int words = 12]) => [name, for (var i = 1; i < words; i++) 'w$i'].join(' ');

const _reply = 'EXPLAIN: About cells.\nREMEMBER: Cells are units.\nQUOTE: basic unit\nQUESTION: What?\nA: yes\nB: no\nANSWER: A';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late NoteRepository notes;
  late String note;
  var asked = <String>[];

  setUp(() async {
    final dir = Directory.systemTemp.createTempSync('coach');
    addTearDown(() => deleteTreeSync(dir));
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    notes = NoteRepository(db);
    note = await notes.createNote();
    asked = [];
  });

  tearDown(() => db.close());

  CoachController coach(List<String> pages, {(int, int)? range, bool model = true, CoachStore? store}) => CoachController(
        CoachSource(
          pages: () async => pages,
          model: () => model
              ? (prompt, {cancel}) async {
                  asked.add(prompt.user);
                  return _reply;
                }
              : null,
        ),
        store ?? CoachStore(LearningRepository(db), note),
        range: range,
      );

  // (then a few questions to the database, one after the other: what is still being kept goes in between them, however slow the machine)
  Future<void> settle() async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    for (var i = 0; i < 25; i++) {
      await db.rawQuery('SELECT 1');
    }
  }

  test('teaches the page in front and the next one, and goes on where it was', () async {
    final first = coach([_cells, _dna, 'Questions?']);
    await first.load();
    await settle();
    expect(asked, hasLength(2));
    expect(first.lessonOf(0)!.explanation, 'About cells.');
    first.next();
    await settle();
    // (a title page is not asked about)
    expect(asked, hasLength(2));
    await first.answerCheck(1, 1);
    await first.addQuestion(1, 'Why DNA?', 'Because.');
    first.dispose();

    final again = coach([_cells, _dna, 'Questions?']);
    await again.load();
    await settle();
    expect(again.page, 1);
    expect(asked, hasLength(2), reason: 'what was made is kept');
    expect(again.stateOf(1).questions.single.answer, 'Because.');
    expect(again.stateOf(1).missed, isTrue);
    again.dispose();
  });

  test('a changed page is taught again, a moved one is not', () async {
    final first = coach([_cells]);
    await first.load();
    await settle();
    first.dispose();

    final moved = coach(['Questions?', _cells]);
    await moved.load(at: 1);
    await settle();
    expect(asked, hasLength(1));
    moved.dispose();

    final changed = coach(['$_cells and beyond']);
    await changed.load();
    await settle();
    expect(asked, hasLength(2));
    changed.dispose();
  });

  test('walks the pages of its range and ends in a recap whose facts put misses first', () async {
    final c = coach([_cells, _cells, _dna, _dna], range: (1, 2));
    await c.load();
    await settle();
    expect((c.page, c.pageCount), (1, 2));
    c.next();
    await settle();
    await c.answerCheck(2, 1);
    c.next();
    expect(c.finished, isTrue);
    expect(c.taught, [1, 2]);
    expect(c.facts(note).map((f) => f.page), [2, 1]);
    // (what is being kept reaches the database before the test closes it)
    await settle();
    c.dispose();
  });

  test('after stopping and finishing, earlier pages are still in the recap and the next walk starts over', () async {
    final first = coach([_cells, _dna]);
    await first.load();
    await settle();
    first.next();
    await settle();
    first.dispose();
    final again = coach([_cells, _dna]);
    await again.load();
    await settle();
    expect(again.page, 1);
    again.next();
    expect(again.taught, [0, 1]);
    await settle();
    again.dispose();
    final third = coach([_cells, _dna]);
    await third.load();
    expect(third.page, 0);
    await settle();
    third.dispose();
  });

  test('saying it again keeps the explanation', () async {
    final c = coach([_cells]);
    await c.load();
    await settle();
    await c.retell(CoachRetelling.example);
    expect(c.lessonOf(0)!.explanation, 'About cells.');
    expect(c.stateOf(0).more, hasLength(1));
    c.dispose();
  });

  test('saying it again goes to the explanation it was asked about, and a failure is told in plain words', () async {
    Future<String> Function() again = () async => _reply;
    var lessons = true;
    final c = CoachController(
      CoachSource(pages: () async => [_cells], model: () => (prompt, {cancel}) => lessons ? Future.value(_reply) : again()),
      CoachStore(LearningRepository(db), note),
    );
    await c.load();
    await settle();
    lessons = false;
    final answer = Completer<String>();
    again = () => answer.future;
    final asking = c.retell(CoachRetelling.simpler);
    lessons = true;
    c.setDepth(CoachDepth.deep);
    await settle();
    answer.complete('In short.');
    await asking;
    expect(c.stateOf(0).more, isEmpty, reason: 'the deep explanation was not asked about');
    c.setDepth(CoachDepth.standard);
    await settle();
    expect(c.stateOf(0).more, ['In short.']);
    expect(c.retellFailed(0), isNull);

    lessons = false;
    again = () async => throw const SocketException('Connection refused');
    await c.retell(CoachRetelling.example);
    expect(c.retelling, isFalse);
    expect(c.retellFailed(0), isNotEmpty);
    expect(c.retellFailed(0), isNot(contains('SocketException')));
    again = () async => 'Like a brick.';
    await c.retell(CoachRetelling.example);
    expect(c.retellFailed(0), isNull);
    expect(c.stateOf(0).more, ['In short.', 'Like a brick.']);
    c.dispose();
  });

  test('without a model nothing is explained but questions are kept', () async {
    final c = coach([_cells], model: false);
    await c.load();
    await settle();
    expect(c.gapOf(0).$1, CoachGap.noModel);
    await c.addQuestion(0, 'Why?');
    expect(c.stateOf(0).questions, hasLength(1));
    c.dispose();
  });

  test('the store of a locked note writes nothing', () async {
    final c = coach([_cells], store: CoachStore.memory(note));
    await c.load();
    await settle();
    await c.addQuestion(0, 'Why?');
    expect(await LearningRepository(db).list(LearningRepository.coachGroup(note)), isEmpty);
    c.dispose();
  });

  test('a note locked while the coach is open gets nothing written any more', () async {
    final store = CoachStore(LearningRepository(db), note);
    await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [note]);
    await store.setPlace(1);
    store.page('t1').visited = true;
    await store.save('t1');
    expect(await LearningRepository(db).list(LearningRepository.coachGroup(note)), isEmpty);
  });

  test('a note deleted while the coach is open gets nothing written any more', () async {
    final store = CoachStore(LearningRepository(db), note);
    await notes.deleteNote(note);
    store.page('t1').visited = true;
    await store.save('t1');
    expect(await LearningRepository(db).list(LearningRepository.coachGroup(note)), isEmpty);
  });

  test('goes with its note, and does not come back by sync', () async {
    final c = coach([_cells]);
    await c.load();
    await settle();
    c.dispose();
    final group = LearningRepository.coachGroup(note);
    final rows = await LearningSync(db).rows(group);
    expect(rows, isNotEmpty);
    await notes.deleteNote(note);
    expect(await LearningRepository(db).list(group), isEmpty);
    await LearningSync(db).applyRows(group, [for (final r in rows) {...r, 'hlc': (r['hlc'] as int) + (1 << 30)}]);
    expect(await LearningRepository(db).list(group), isEmpty);
  });

  test('autoSkip skips non-important slides on load, next, back, and prefetch, while goTo still opens them', () async {
    final pages = [
      'Cell Biology\nLecture 1: Introduction to Eukaryotic Cells\nDr. Smith, Fall Semester',
      'Outline\n1. Cells\n2. Membranes\n3. Transport\n4. DNA Replication',
      _cells,
      'Part 2: DNA Structure, Replication and Gene Expression',
      _dna,
      'References\nAlberts et al. Molecular Biology of the Cell, 7th edition',
    ];
    final c = CoachController(
      CoachSource(
        pages: () async => pages,
        model: () => (prompt, {cancel}) async {
          asked.add(prompt.user);
          return _reply;
        },
      ),
      CoachStore(LearningRepository(db), note),
      autoSkip: true,
    );
    await c.load();
    await settle();
    expect(c.page, 2, reason: 'skips title and outline on load');
    expect(c.lastSkipped, [0, 1]);
    expect(c.lastSkippedReasons, containsAll(['Title slide', 'Outline']));
    expect(asked, hasLength(2), reason: 'prefetches page 4, skipping divider page 3');
    expect(asked.last, contains('Page 5:'));

    c.next();
    await settle();
    expect(c.page, 4);
    expect(c.lastSkipped, [3]);

    c.back();
    await settle();
    expect(c.page, 2);
    expect(c.lastSkipped, [3]);

    c.next();
    await settle();
    c.next();
    expect(c.finished, isTrue, reason: 'skips trailing references slide');
    expect(c.lastSkipped, [5]);

    c.goTo(1);
    await settle();
    expect(c.page, 1, reason: 'goTo opens skipped slides directly');
    expect(c.finished, isFalse);
    expect(c.lastSkipped, isEmpty);
    c.dispose();
  });

  test('focusTopic, depth, focusOnlyMatching, and onCheckAnswered work cleanly', () async {
    final prompts = <String>[];
    final answered = <(int, bool)>[];
    final c = CoachController(
      CoachSource(
        pages: () async => [_cells, _dna],
        model: () => (prompt, {cancel}) async {
          prompts.add('${prompt.system}\n${prompt.user}');
          return _reply;
        },
      ),
      CoachStore(LearningRepository(db), note),
      onCheckAnswered: (page, correct) async => answered.add((page, correct)),
    );
    await c.load();
    await settle();
    await c.answerCheck(0, 0);
    await c.answerCheck(0, 1);
    expect(answered, [(0, true)], reason: 'callback fires once per check');

    c.setDepth(CoachDepth.quick);
    await settle();
    expect(c.depth, CoachDepth.quick);
    expect(prompts.last, contains('one or two concise sentences'));

    c.setFocus(topic: 'nucleus', onlyMatching: true);
    await settle();
    expect(c.focusTopic, 'nucleus');
    expect(c.focusOnlyMatching, isTrue);
    expect(c.page, 1, reason: 'only page containing nucleus matches');
    expect(prompts.last, contains('nucleus'));
    c.dispose();
  });

  test('sparse slides that follow each other are one group, up to four, with one lesson and one check', () async {
    final pages = [for (var i = 0; i < 6; i++) _sparse('slide$i'), _cells];
    final c = coach(pages);
    await c.load();
    await settle();
    expect(c.group, [0, 1, 2, 3]);
    expect((c.page, c.at, c.pageCount), (0, 0, 7));
    expect(asked, hasLength(2), reason: 'this group and the next one');
    expect(asked.first, contains('Pages 1-4:'));
    expect(asked.first, contains('[Page 3]'));
    expect(c.keyOf(2), coachPageKey(pages.sublist(0, 4).join('\n\n'), 0));
    expect(c.lessonOf(3), c.lessonOf(0));
    c.look(2);
    expect((c.page, c.viewed), (0, 2));

    c.next();
    await settle();
    expect(c.group, [4, 5]);
    expect(c.at, 4);
    c.next();
    await settle();
    expect(c.group, [6]);
    expect(c.keyOf(6), coachPageKey(_cells, 6), reason: 'a page alone goes by what it always did');
    c.back();
    expect(c.group, [4, 5]);
    c.goTo(2);
    expect(c.group, [0, 1, 2, 3]);
    expect(c.viewed, 2);

    await c.answerCheck(0, 1);
    c.goTo(6);
    c.next();
    expect(c.finished, isTrue);
    expect(c.reachedEnd, isTrue);
    expect(c.taught, [0, 4, 6]);
    expect(c.missedPages, [0]);
    expect(c.facts(note).map((f) => f.page), [0, 4, 6]);
    await settle();
    expect(await CoachStore.visitedPages(LearningRepository(db), note), {0, 1, 2, 3, 4, 5, 6});
    expect((await CoachStore.listActive(LearningRepository(db))).single.visitedCount, 7);
    c.goTo(0);
    expect(c.reachedEnd, isTrue, reason: 'looking at a page again does not undo having got to the end');
    await settle();
    c.dispose();
  });

  test('a group ends at 150 words, at a divider and at a slide that is skipped', () async {
    final long = coach([for (var i = 0; i < 5; i++) _sparse('s$i', 39)]);
    await long.load();
    expect(long.group, [0, 1, 2]);
    await settle();
    long.dispose();

    final pages = [_sparse('a'), _sparse('b'), 'Part 2: DNA Structure, Replication and Gene Expression', _sparse('c'), 'References\nAlberts et al. Molecular Biology of the Cell, 7th edition'];
    final c = coach(pages);
    await c.load();
    expect(c.group, [0, 1]);
    c.next();
    expect(c.group, [2, 3, 4], reason: 'a divider starts a group');
    c.setAutoSkip(true);
    expect([c.groupOf(2), c.groupOf(3), c.groupOf(4)], [[2], [3], [4]], reason: 'what is skipped is in no group');
    expect(c.group, [3]);
    c.setAutoSkip(false);
    expect(c.group, [2, 3, 4]);
    expect(c.viewed, 3);
    await settle();
    c.dispose();
  });

  test('a short divider starts a group too', () async {
    final c = coach([_sparse('a'), 'Part 2: Genetics', _sparse('b')], model: false);
    await c.load();
    await settle();
    expect([c.groupOf(0), c.groupOf(1)], [[0], [1, 2]]);
    c.dispose();
  });

  test('the pages of a PDF are grouped, but not one with something added on it or one that is a picture', () async {
    final pages = [_sparse('a'), _sparse('b'), _sparse('drawn'), _sparse('c'), _sparse('d'), 'diagram'];
    final c = CoachController(
      CoachSource(pages: () async => pages, model: () => null, hasVisuals: (p) async => true, hasAdditions: (p) async => p == 2),
      CoachStore.memory(note),
    );
    await c.load();
    await settle();
    expect([c.groupOf(0), c.groupOf(2), c.groupOf(3), c.groupOf(5)], [[0, 1], [2], [3, 4], [5]]);
    c.dispose();
  });

  test('pages that go by their number count as visited also without the pages being kept', () async {
    final repo = LearningRepository(db);
    final group = LearningRepository.coachGroup(note);
    await repo.putCoach(note, 'page', {'v': true}, id: '$group:p3');
    await repo.putCoach(note, 'page', {'v': true}, id: '$group:p3:dq');
    await repo.putCoach(note, 'page', {'v': true}, id: '$group:tabc');
    expect(await CoachStore.visitedPages(repo, note), {3});
  });
}
