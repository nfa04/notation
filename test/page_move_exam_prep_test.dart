// What is kept for preparing an exam follows its pages too: the coach's rows, a plan part split by hand, and the copy a practice
// exam keeps of a card.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/coach/coach_state.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/page_move_repository.dart';
import 'package:notes/core/page_moves.dart';
import 'package:notes/review/study_edits.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('the coach\'s rows are on the pages their pages are now, also a page with no text, and after undo', () async {
    final dir = Directory.systemTemp.createTempSync('coach_moves_');
    addTearDown(() => deleteTreeSync(dir));
    final db = await AppDatabase.open(path: '${dir.path}/n.db');
    addTearDown(db.close);
    final repo = LearningRepository(db);
    final note = await NoteRepository(db).createNote();
    final moves = PageMoveStore(db);

    final first = CoachStore(repo, note);
    await first.load();
    first.page('p3')
      ..visited = true
      ..picked = 1
      ..on.add(3);
    await first.save('p3');
    await first.setPlace(3);

    await Future<void>.delayed(const Duration(milliseconds: 5));
    await moves.record(note, 6, (i) => i + 1, id: 'front');
    expect(await CoachStore.visitedPages(repo, note), {4});
    final second = CoachStore(repo, note);
    await second.load();
    expect((second.place, second.page('p4').picked), (4, 1));
    // the page that now has the old number is another one, and does not write over it
    second.page('p3')
      ..visited = true
      ..picked = 0
      ..on.add(3);
    await second.save('p3');
    await second.save('p3');
    final third = CoachStore(repo, note);
    await third.load();
    expect((third.page('p3').picked, third.page('p4').picked), (0, 1));
    expect(await CoachStore.visitedPages(repo, note), {3, 4});
    expect((await repo.list(LearningRepository.coachGroup(note), kind: 'page')).length, 2);

    await Future<void>.delayed(const Duration(milliseconds: 5));
    await moves.reverse(note, 'front');
    final back = CoachStore(repo, note);
    await back.load();
    expect((back.place, back.page('p3').picked), (3, 1));
  });

  test('a split made before pages moved cuts the same page when it is put onto a newer version of the plan', () {
    final moves = {'n': PageMoves([const PageMove(id: 'a', noteId: 'n', at: 100, to: [1, 2, 3, 4, 5, 6], delta: 1)])};
    const unit = StudyUnit(id: 'n#0', noteId: 'n', title: 'Chapter', fromPage: 3, toPage: 6, minutes: 40);
    final win = StudyPlanEntry(id: 'p', name: 'x', exam: DateTime(2026, 6, 12), units: const [unit]);
    // (the part was pages 2 to 5 when it was cut before page 4)
    final lose = win.copyWith(edits: [UnitEdit.split('k', 50, 'n#0', 'n#1', page: 4)]);
    final out = replayEdits(win, lose, moves: moves);
    expect([for (final u in out.units) (u.fromPage, u.toPage)], [(3, 4), (5, 6)]);
  });
}
