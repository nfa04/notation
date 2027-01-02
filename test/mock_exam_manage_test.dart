import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/card_sync.dart';
import 'package:notes/devicesync/sync_library.dart' show syncedSetting;
import 'package:notes/review/course.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

class _Device {
  final Database db;
  final NoteRepository repo;
  final CardRepository cards;
  final MockExamRepository exams;

  _Device(this.db) : repo = NoteRepository(db), cards = CardRepository(db, settings: SettingsRepository(db)), exams = MockExamRepository(SettingsRepository(db));
}

/// What a sync does with the exams and the cards: the newer value of each exam's key, then the deletions and decks of cards.
Future<void> _send(_Device from, _Device to) async {
  final values = await from.exams.settings.allWhere(syncedSetting);
  for (final e in values.entries) {
    final there = (await to.exams.settings.allWhere((k) => k == e.key))[e.key];
    if (there != null && there.hlc >= e.value.hlc) continue;
    await to.exams.settings.setFromSync(e.key, e.value.value, e.value.changedAt, hlc: e.value.hlc);
  }
  final tombs = await from.db.query('sync_tombstones', where: 'kind = ?', whereArgs: ['card']);
  await CardSync(to.db, scheduler: to.cards.scheduler).applyDeletions({for (final r in tombs) r['id'] as String: r['deleted_at'] as int});
  for (final source in (await CardSync(from.db, scheduler: from.cards.scheduler).digests()).keys) {
    await CardSync(to.db, scheduler: to.cards.scheduler).applyDeck(source, jsonDecode(jsonEncode(await CardSync(from.db, scheduler: from.cards.scheduler).deck(source))) as List);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);
  final now = DateTime(2026, 12, 11, 10);

  Future<_Device> device(String name) async {
    final dir = await Directory.systemTemp.createTemp('exam_manage_');
    final db = await AppDatabase.open(path: '${dir.path}/$name.db');
    addTearDown(() async {
      await db.close();
      await deleteTree(dir);
    });
    return _Device(db);
  }

  Future<MockExam> written(_Device d, List<String> fronts, {String? course}) async => (await composeExam(d.cards, d.exams,
      picks: [for (final f in fronts) (id: null, card: Flashcard(f, 'answer to $f'))],
      title: 'Practice exam',
      minutes: 10,
      courseId: course,
      writtenDeck: 'Practice exam questions',
      now: now))!;

  Future<MockExam> mark(_Device d, MockExam e, List<Mark> marks) async {
    final done = e.copyWith(finishedAt: now, marks: {for (final (i, m) in marks.indexed) e.cardIds[i]: m});
    await d.exams.save(done);
    await removeRightQuestions(d.cards, done);
    return done;
  }

  test('an exam as an older version wrote it loads, and a removed one is no exam', () {
    final old = MockExam.fromJson({'id': 'x', 'title': 'T', 'min': 5, 'cards': ['a'], 'made': ['a']})!;
    expect(old.inline, isEmpty);
    expect(old.named, isFalse);
    expect(MockExam.fromJson({'id': 'x', 'removed': true}), isNull);
  });

  test('written questions are cards while the exam lasts and are kept in it', () async {
    final d = await device('a');
    final e = await written(d, ['one', 'two'], course: 'f1');
    expect(e.made, e.cardIds.toSet());
    expect([for (final id in e.cardIds) e.inline[id]!.card.front], ['one', 'two']);
    expect((await d.cards.all()).length, 2);
    expect((await d.cards.handDecks()).values, ['Practice exam questions']);
    expect((await d.exams.load(e.id))!.inline[e.cardIds.first]!.card.back, 'answer to one');
    await mark(d, e, [Mark.right, Mark.right]);
    expect(await d.cards.all(), isEmpty);
    expect(await d.cards.handDecks(), isEmpty, reason: 'the deck made for them goes with the last one');
  });

  test('a retake asks the same questions with fresh ids for those taken away, and keeps the old result', () async {
    final d = await device('a');
    final first = await mark(d, await written(d, ['one', 'two']), [Mark.right, Mark.wrong]);
    final again = (await composeExam(d.cards, d.exams, from: first, picks: await examPicks(d.cards, first), title: first.title, minutes: 10, writtenDeck: 'Practice exam questions', now: now))!;
    expect(again.id, isNot(first.id));
    expect(again.marks, isEmpty);
    expect(again.answers, isEmpty);
    expect(again.cardIds[0], isNot(first.cardIds[0]), reason: 'the removed card stays deleted: this is a new one');
    expect(again.cardIds[1], first.cardIds[1], reason: 'the mistake that is being learnt is asked as it is');
    expect(again.made, {again.cardIds[0]});
    expect({for (final c in await d.cards.all()) c.card.front}, {'one', 'two'});
    expect((await d.exams.load(first.id))!.score, 0.5);
  });

  test('suspended cards are left out of a retake and of what an exam draws from', () async {
    final d = await device('a');
    final first = await mark(d, await written(d, ['one', 'two']), [Mark.wrong, Mark.wrong]);
    await d.cards.setSuspended([first.cardIds[0]], true);
    expect([for (final p in await examPicks(d.cards, first)) p.card.front], ['two']);
    expect([for (final c in await examPool(d.cards, decks: {'hand:mockq'})) c.card.front], ['two']);
  });

  test('an exam under way is changed in place and the questions taken out of it are removed', () async {
    final d = await device('a');
    final e = await written(d, ['one', 'two']);
    final changed = (await composeExam(d.cards, d.exams,
        from: e, picks: [(id: e.cardIds[1], card: const Flashcard('two', '')), (id: null, card: const Flashcard('three', '3'))], title: e.title, minutes: 20, writtenDeck: 'Practice exam questions', now: now))!;
    expect(changed.id, e.id);
    expect(changed.minutes, 20);
    expect({for (final c in await d.cards.all()) c.card.front}, {'two', 'three'});
    expect(changed.made, changed.cardIds.toSet());
  });

  test('a hand deck given to a course is part of its exams', () async {
    final d = await device('a');
    final deck = await d.cards.handDeck('Formulas', course: 'f1');
    await d.cards.createCard('hand:$deck', 'E', 'mc2');
    await d.cards.createCard('note1', 'Q', 'A');
    final decks = courseDecks(await d.cards.decks(), 'f1', const []);
    expect([for (final c in await examPool(d.cards, noteIds: ['note1'], decks: decks)) c.card.front]..sort(), ['E', 'Q']);
  });

  test('deleting an exam reaches the other device with the cards that were only there for it', () async {
    final a = await device('a'), b = await device('b');
    await a.cards.createCard('note1', 'kept', 'x');
    final abandoned = await written(a, ['one', 'two']);
    await _send(a, b);
    expect((await b.exams.all()).single.id, abandoned.id);
    expect((await b.cards.all()).length, 3);

    await deleteMockExam(a.cards, a.exams, abandoned);
    expect([for (final c in await a.cards.all()) c.card.front], ['kept']);
    await _send(a, b);
    expect(await b.exams.all(), isEmpty);
    expect(await b.exams.load(abandoned.id), isNull);
    expect([for (final c in await b.cards.all()) c.card.front], ['kept']);
  });

  test('deleting a marked exam keeps the mistakes, and a question another exam asks stays', () async {
    final d = await device('a');
    final first = await mark(d, await written(d, ['one', 'two']), [Mark.right, Mark.wrong]);
    await deleteMockExam(d.cards, d.exams, first);
    expect([for (final c in await d.cards.all()) c.card.front], ['two']);
  });

  testWidgets('an exam without a course from chosen decks, renamed, edited and deleted at 400 px', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late _Device d;
    late CourseRepository courses;
    await tester.runAsync(() async {
      d = await device('w');
      courses = CourseRepository(d.repo.settings);
      final deck = await d.cards.handDeck('Capitals');
      await d.cards.createCard('hand:$deck', 'Capital of France?', 'Paris');
      await d.cards.createCard('hand:$deck', 'Capital of Peru?', 'Lima');
    });

    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    // (what a tap set off reads and writes the database: on a slow machine that takes longer than one settle)
    Future<void> shows(String key) async {
      for (var i = 0; i < 40 && find.byKey(ValueKey(key)).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(ValueKey(key)), findsOneWidget);
    }

    Future<void> until(bool Function() there) async {
      for (var i = 0; i < 40 && !there(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> tap(String key) async {
      await shows(key);
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.pump();
      await tester.tap(find.byKey(ValueKey(key)));
      await settle();
    }

    await tester.pumpWidget(MaterialApp(home: LearningHub(repository: d.repo, cards: d.cards, courses: courses, exams: d.exams, clock: () => now)));
    await settle();
    await tap('hub-tab-exams');
    await tap('new-mock-exam');
    final deck = (await tester.runAsync(() => d.cards.handDecks()))!.keys.single;
    await tap('exam-deck-hand:$deck');
    await tap('exam-decks-confirm');
    await tap('exam-by-hand');

    // pick one card and write one question
    await tap('exam-pick-cards');
    final cards = (await tester.runAsync(() => d.cards.all()))!;
    await tap('card-${cards.first.id}');
    await tap('browser-pick-done');
    await tap('exam-write-question');
    await tester.enterText(find.byKey(const ValueKey('card-editor-front')), 'Capital of Chile?');
    await tester.enterText(find.byKey(const ValueKey('card-editor-back')), 'Santiago');
    await tester.pump();
    await tap('card-editor-save');
    await shows('exam-pick-1');
    await tap('exam-questions-save');
    await shows('exam-clock');
    var exam = (await tester.runAsync(() => d.exams.all()))!.single;
    expect(exam.courseId, isNull);
    expect(exam.cardIds.length, 2);
    expect(exam.made.length, 1);

    // (the exam page has no way back while the clock runs: the hub is shown again by taking it away)
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle();
    await tap('hub-mock-menu-${exam.id}');
    expect(find.byKey(const ValueKey('mock-retake')), findsNothing, reason: 'not marked yet');
    await tap('mock-rename');
    await tester.enterText(find.byKey(const ValueKey('exam-title')), 'South America');
    await tester.pump();
    await tap('exam-title-confirm');
    await until(() => find.byKey(const ValueKey('exam-title')).evaluate().isEmpty && find.text('South America').evaluate().length == 1);
    expect(find.text('South America'), findsOneWidget);

    await tap('hub-mock-menu-${exam.id}');
    await tap('mock-delete');
    await tap('mock-delete-confirm');
    await until(() => find.byKey(ValueKey('hub-mock-${exam.id}')).evaluate().isEmpty);
    expect(find.byKey(ValueKey('hub-mock-${exam.id}')), findsNothing);
    expect((await tester.runAsync(() => d.cards.all()))!.length, 2, reason: 'the written question went with the exam');
    expect(tester.takeException(), isNull);
  });
}
