// Study data follows its pages, against real databases: cards, evidence, cited places, quiz questions and study plans, and the sync of the
// moves between two devices.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/cited_places_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/page_move_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/devicesync/card_sync.dart';
import 'package:notes/devicesync/mastery_sync.dart';
import 'package:notes/devicesync/page_move_sync.dart';
import 'package:notes/devicesync/sync_library.dart';
import 'package:notes/review/mastery.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/core/page_moves.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_progress.dart';
import 'package:notes/review/study_schedule.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fake_study_calendar.dart';
import 'support/temp_dir.dart';

class _Device {
  final Database db;
  final NoteRepository notes;
  final CardRepository cards;
  final MasteryRepository mastery;
  final PageMoveStore moves;
  _Device(this.db) : notes = NoteRepository(db), cards = CardRepository(db), mastery = MasteryRepository(db), moves = PageMoveStore(db);

  static Future<_Device> open() async {
    final dir = Directory.systemTemp.createTempSync('page_moves_');
    addTearDown(() => deleteTreeSync(dir));
    final db = await AppDatabase.open(path: '${dir.path}/notes.db');
    addTearDown(db.close);
    return _Device(db);
  }

  /// Page [page] put in front of page [page] of a note of 10 pages.
  Future<void> insert(String note, int page, {String? id}) => moves.record(note, 10, (i) => i >= page ? i + 1 : i, id: id);

  Future<void> delete(String note, int page, {String? id}) => moves.record(note, 10, (i) => i == page ? null : (i > page ? i - 1 : i), id: id);

  Future<List<int?>> cardPages() async => [for (final c in await cards.all()) c.card.page];
  Future<List<int?>> logPages() async => [for (final e in await mastery.all()) e.page];

  Future<void> take(_Device other) async {
    final sync = PageMoveSync(db), theirs = PageMoveSync(other.db);
    final mine = await sync.digests();
    for (final e in (await theirs.digests()).entries) {
      if (mine[e.key] != e.value) await sync.applyRows(e.key, await theirs.rows(e.key));
    }
    final log = MasterySync(db), theirLog = MasterySync(other.db);
    for (final note in (await theirLog.digests()).keys) {
      await log.applyRows(note, await theirLog.rows(note));
    }
    final decks = CardSync(db, scheduler: () async => cards.fsrs), theirDecks = CardSync(other.db, scheduler: () async => other.cards.fsrs);
    for (final source in (await theirDecks.digests()).keys) {
      await decks.applyDeck(source, await theirDecks.deck(source));
    }
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);
  final t0 = DateTime(2026, 6, 1, 9);

  test('cards and evidence made before and after a move are on their pages, and a deleted page counts for the note', () async {
    final a = await _Device.open();
    final n = await a.notes.createNote();
    await a.cards.addAll(n, const [Flashcard('before', 'x', page: 2)], now: t0);
    await a.mastery.add(MasteryEntry.now(n, 1, page: 2, at: t0));
    await a.insert(n, 0);
    await a.cards.addAll(n, const [Flashcard('after', 'x', page: 2)]);
    await a.mastery.add(MasteryEntry.now(n, 1, page: 2));
    expect(await a.cardPages(), [3, 2]);
    expect(await a.logPages(), [3, 2]);
    expect((await CitedPlacesRepository(a.db).citing(n)).map((r) => r.place.page).toSet(), {3, 2});
    // (the rows themselves are as they were written)
    expect((await a.db.query('mastery_log', orderBy: 'at')).map((r) => r['page']), [2, 2]);

    // (a card written by hand, or a new one for a cloze text, is on the page it says)
    final byHand = await a.cards.createCard(n, 'by hand', 'x', page: 5, now: t0);
    expect((await a.cards.byIds([byHand]))[byHand]!.card.page, 5);
    await a.cards.remove(byHand);

    await a.delete(n, 3, id: 'gone');
    expect(await a.cardPages(), [null, 2]);
    expect(await a.logPages(), [null, 2]);
    await a.moves.reverse(n, 'gone');
    expect(await a.cardPages(), [3, 2]);
    expect(await a.logPages(), [3, 2]);
  });

  test('what was made with a clock that was ahead is still told from what came after a move', () async {
    final a = await _Device.open();
    final n = await a.notes.createNote();
    final ahead = DateTime.now().add(const Duration(hours: 1));
    await a.mastery.add(MasteryEntry.now(n, 1, page: 1, at: ahead));
    await a.insert(n, 0);
    await a.mastery.add(MasteryEntry.now(n, 0.5, page: 1));
    expect({for (final e in await a.mastery.all()) e.score: e.page}, {1.0: 2, 0.5: 1});
  });

  test('two devices are equal whichever syncs first, and syncing again changes nothing', () async {
    for (final aFirst in [true, false]) {
      final a = await _Device.open(), b = await _Device.open();
      const n = 'n1';
      await a.cards.addAll(n, const [Flashcard('q', 'x', page: 4)], now: t0);
      await a.mastery.add(MasteryEntry.now(n, 1, page: 4, at: t0));
      await b.take(a);
      await a.insert(n, 0);
      final (first, second) = aFirst ? (a, b) : (b, a);
      await first.take(second);
      await second.take(first);
      for (final d in [a, b]) {
        expect(await d.cardPages(), [5]);
        expect(await d.logPages(), [5]);
      }
      final before = await PageMoveSync(a.db).digests();
      expect(await PageMoveSync(b.db).digests(), before);
      await a.take(b);
      await b.take(a);
      expect(await PageMoveSync(a.db).digests(), before);
      expect(await b.cardPages(), [5]);
      expect((await a.db.query('page_moves')).length, 1);
    }
  });

  test('a manifest of a device without moves is taken, and says nothing of them', () {
    final old = SyncManifest.fromJson(const {'folders': [], 'notes': [], 'settings': [], 'tombs': []});
    expect(old.moves, isNull);
    expect(old.toJson().containsKey('moves'), isFalse);
  });

  test('a move told in a live session is kept under its id, so that sync brings it once, and undo there undoes it here', () async {
    final a = await _Device.open();
    const n = 'n1';
    await a.mastery.add(MasteryEntry.now(n, 1, page: 2, at: t0));
    final move = PageMove.of(id: 'm', noteId: n, at: 0, count: 10, page: (i) => i == 2 ? null : (i > 2 ? i - 1 : i));
    await a.moves.take(n, 'm', move.dataJson());
    await a.moves.take(n, 'm', move.dataJson());
    await a.moves.take(n, 'bad', const {'to': 'no'});
    expect(await a.logPages(), [null]);
    await a.moves.take(n, 'u', const {'u': 'm'});
    expect(await a.logPages(), [2]);
    expect((await a.db.query('page_moves')).length, 2);
  });

  test('the moves of a note go with it', () async {
    final a = await _Device.open();
    final n = await a.notes.createNote();
    await a.insert(n, 0);
    await a.notes.deleteNote(n);
    expect(await a.db.query('page_moves'), isEmpty);
  });

  test('a quiz question follows its page, also after it was changed, and comes back with a deleted page', () async {
    final a = await _Device.open();
    final n = await a.notes.createNote();
    final quizzes = QuizRepository(LearningRepository(a.db));
    final id = await quizzes.create(name: 'q', questions: [QuizItem(type: QuizType.free, prompt: 'p', answer: 'a', noteId: n, page: 3)]);
    Future<QuizItem> question() async => (await quizzes.load(id))!.questions.single;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await a.insert(n, 0);
    expect((await question()).page, 4);
    await quizzes.updateQuestion(QuizItem(id: (await question()).id, type: QuizType.free, prompt: 'changed', answer: 'a', noteId: n, page: 4));
    expect((await question()).page, 4);
    expect((await a.db.query('cited_places')).single['page'], 3);

    await a.delete(n, 4, id: 'gone');
    final gone = await question();
    expect(gone.page, isNull);
    await quizzes.updateQuestion(QuizItem(id: gone.id, type: QuizType.free, prompt: 'changed again', answer: 'a', noteId: n));
    await a.moves.reverse(n, 'gone');
    expect((await question()).page, 4);
    expect((await CitedPlacesRepository(a.db).citing(n)).where((r) => r.madeKind == CitedPlacesRepository.quiz).single.place.page, 4);
  });

  test('a study plan over pages 3 to 5 keeps its readiness and its weak parts when a page is put in front, and after undo', () async {
    final a = await _Device.open();
    final n = await a.notes.createNote(title: 'Biology');
    var now = t0;
    final settings = SettingsRepository(a.db);
    final planner = StudyPlanner(settings, a.cards, TaskRepository(a.db),
        calendar: FakeStudyCalendar(), readNote: (id) async => NoteShape(noteId: id, title: 'Biology', notebookPages: 8), now: () => now);
    addTearDown(planner.dispose);
    await planner.load();
    // known: pages 1 and 2 well, pages 3 to 5 badly
    await a.cards.addAll(n, [for (var p = 0; p < 5; p++) Flashcard('q$p', 'x', page: p)], now: t0);
    for (final c in await a.cards.all()) {
      await a.cards.review(c, c.card.page! < 2 ? Recall.easy : Recall.again, now: t0);
      await a.mastery.add(MasteryEntry.now(n, c.card.page! < 2 ? 1 : 0, page: c.card.page, at: t0));
    }
    final units = [
      StudyUnit(id: '$n#0', noteId: n, title: 'Start', fromPage: 0, toPage: 1, minutes: 20),
      StudyUnit(id: '$n#1', noteId: n, title: 'Chapter', fromPage: 2, toPage: 4, minutes: 30),
    ];
    final draft = planner.draft(name: 'Exam', exam: DateTime(2026, 6, 12)).copyWith(units: units, cardSources: () => {n});
    final id = (await planner.approve(await planner.propose(draft))).id;
    StudyPlanEntry plan() => planner.plans.singleWhere((p) => p.id == id);

    Future<(double, double?, Map<String, double?>, List<(int?, int?)>)> look() async {
      final index = MasteryIndex.of(await a.cards.all(), await a.mastery.all(), fsrs: a.cards.fsrs);
      final progress = PlanProgress.of(plan(), now, index: index);
      return (
        progress.readiness,
        progress.recallAtExam,
        {for (final u in plan().units) u.id: index.recallAt(MasteryIndex.placesOfUnit(u), plan().exam).recall},
        [for (final u in plan().units) (u.fromPage, u.toPage)],
      );
    }

    /// The plan follows a move a moment after it was written.
    Future<void> follows(int from) async {
      for (var i = 0; i < 200 && plan().units.last.fromPage != from; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(plan().units.last.fromPage, from);
    }

    // parts are learnt in finished sessions: readiness is what was covered times what is remembered
    for (var i = 0; i < 10; i++) {
      final s = plan().sessions.where((s) => s.report == null && !s.gone && s.session.items.any((x) => x.kind == WorkKind.learn)).firstOrNull;
      if (s == null) break;
      await planner.finish(id, s.key, SessionReport(spent: s.session.minutes, done: {for (var k = 0; k < s.session.items.length; k++) k}));
    }

    final before = await look();
    expect(before.$1, greaterThan(0));
    expect(before.$4, [(0, 1), (2, 4)]);
    await a.moves.record(n, 9, (i) => i + 1, id: 'front');
    await follows(3);
    final after = await look();
    expect(after.$4, [(1, 2), (3, 5)]);
    expect(after.$1, before.$1);
    expect(after.$2, before.$2);
    expect(after.$3, before.$3);

    await a.moves.reverse(n, 'front');
    await follows(2);
    final back = await look();
    expect(back.$1, before.$1);
    expect(back.$2, before.$2);
    expect(back.$3, before.$3);
    expect(back.$4, before.$4);

    // a part made after the moves is where it says it is
    final made = plan().copyWith(units: [...plan().units, StudyUnit(id: '$n#2', noteId: n, title: 'More', fromPage: 6, toPage: 7, minutes: 10)]);
    await planner.approve(await planner.propose(made));
    expect((plan().unit('$n#2')!.fromPage, plan().unit('$n#2')!.toPage), (6, 7));
  });
}
