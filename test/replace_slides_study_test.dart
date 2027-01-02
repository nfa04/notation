// Exam preparation after slides were replaced: what is known stays with its slides, so a study plan reads the same.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/page_move_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/pdf/slide_match.dart';
import 'package:notes/pdf/slide_replace.dart';
import 'package:notes/review/mastery.dart';
import 'package:notes/review/mastery_repository.dart';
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
}

void main() {
  setUpAll(AppDatabase.initFfi);
  final t0 = DateTime(2026, 6, 1, 9);

  test('a study plan keeps its readiness and weak parts when a corrected file with new slides in front replaces the old one, and after undo', () async {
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
    // the corrected file has two new slides in front of the eight
    String slide(int i) => 'title${String.fromCharCode(97 + i)} part${String.fromCharCode(97 + i)}\nbody${String.fromCharCode(97 + i)} more${String.fromCharCode(97 + i)} words${String.fromCharCode(97 + i)}';
    final old = [for (var i = 0; i < 8; i++) SlidePage(slide(i))];
    final now8 = [SlidePage(slide(20)), SlidePage(slide(21)), ...old];
    final matched = matchSlides(old, now8);
    final replaced = planReplacement(count: 8, slideOf: {for (var i = 0; i < 8; i++) i: i}, choice: [for (final m in matched.old) m.to], stuff: {0, 1, 2, 3, 4}, slides: 10);
    await a.moves.record(n, 8, replaced.page, id: 'front');
    await follows(4);
    final after = await look();
    expect(after.$4, [(2, 3), (4, 6)]);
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

  });
}
