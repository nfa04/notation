import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/hlc.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/page_move_repository.dart';
import 'package:notes/data/learning_sync.dart';
import 'package:notes/pdf/question_split.dart';
import 'package:notes/pdf/slide_replace.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/problem_sheet.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _split = SheetSplit([SheetCut(page: 0, y: 0.1, label: '1', points: 6), SheetCut(page: 0, y: 0.5, label: '2'), SheetCut(page: 1, y: 0.1, label: '3')], recognised: true);

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late Directory dir;
  final open = <Database>[];
  var devices = 0;

  setUp(() async => dir = await Directory.systemTemp.createTemp('sheet'));
  tearDown(() async {
    for (final db in open) {
      await db.close();
    }
    open.clear();
    await dir.delete(recursive: true);
  });

  Future<Database> device() async {
    final db = await AppDatabase.open(path: '${dir.path}/${devices++}.db');
    open.add(db);
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('notes', {'id': 'sheet', 'title': 'Sheet 4', 'created_at': now, 'updated_at': now});
    return db;
  }

  test('two devices that mark the same sheet and work on different problems keep both', () async {
    final a = await device(), b = await device();
    final onA = ProblemSheetRepository(LearningRepository(a)), onB = ProblemSheetRepository(LearningRepository(b));
    await onA.mark('sheet', _split, 2);
    await onA.setState((await onA.of('sheet'))!.problems[0], ProblemState.done);
    // (the second marks it later, apart)
    await onB.mark('sheet', _split, 2);
    await onB.setState((await onB.of('sheet'))!.problems[1], ProblemState.stuck);
    final group = LearningRepository.sheetGroup('sheet');
    final fromA = await LearningSync(a).rows(group), fromB = await LearningSync(b).rows(group);
    await LearningSync(a).applyRows(group, fromB);
    await LearningSync(b).applyRows(group, fromA);
    for (final repo in [onA, onB]) {
      final sheet = (await repo.of('sheet'))!;
      expect([for (final p in sheet.problems) p.state], [ProblemState.done, ProblemState.stuck, ProblemState.open]);
      expect(sheet.done, 1);
    }
  });

  test('the borders follow pages that move, and dismissing is taken back by marking', () async {
    final db = await device();
    final repo = ProblemSheetRepository(LearningRepository(db));
    await repo.mark('sheet', _split, 2);
    // a page put in before the first (a moment later)
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await PageMoveStore(db).record('sheet', 2, (p) => p + 1);
    var sheet = (await repo.of('sheet'))!;
    expect([for (final p in sheet.problems) p.cut.page], [1, 1, 2]);
    expect(sheet.pages, 3);
    await repo.dismiss('sheet');
    expect((await repo.of('sheet'))!.on, isFalse);
    expect(await repo.all(), isEmpty);
    await repo.mark('sheet', _split, 3);
    sheet = (await repo.of('sheet'))!;
    expect(sheet.on, isTrue);
    expect([for (final p in sheet.problems) p.cut.page], [1, 1, 2]);
  });

  test('borders are added, moved and removed', () async {
    final db = await device();
    final repo = ProblemSheetRepository(LearningRepository(db));
    await repo.mark('sheet', _split, 2);
    await repo.addBorder((await repo.of('sheet'))!, const SheetCut(page: 1, y: 0.6));
    var sheet = (await repo.of('sheet'))!;
    expect([for (final p in sheet.problems) p.label], ['1', '2', '3', '4']);
    await repo.moveBorder(sheet, 1, 0.7);
    await repo.removeBorder((await repo.of('sheet'))!, 0);
    sheet = (await repo.of('sheet'))!;
    expect([for (final p in sheet.problems) p.label], ['2', '3', '4']);
    expect(sheet.problems.first.cut.y, 0.7);
  });

  test('a result is evidence once, and done alone is none', () async {
    final db = await device();
    final repo = ProblemSheetRepository(LearningRepository(db));
    final mastery = MasteryRepository(db);
    await repo.mark('sheet', _split, 2);
    Future<SheetProblem> problem(int i) async => (await repo.of('sheet'))!.problems[i];
    await repo.setState(await problem(0), ProblemState.done);
    expect(await mastery.all(), isEmpty);
    await repo.record('sheet', await problem(0), ProblemResult.right, mastery);
    await repo.record('sheet', await problem(0), ProblemResult.right, mastery);
    // (looking at the solution of one already solved says nothing)
    await repo.record('sheet', await problem(0), ProblemResult.shown, mastery);
    await repo.record('sheet', await problem(1), ProblemResult.wrong, mastery);
    await repo.record('sheet', await problem(1), ProblemResult.wrong, mastery);
    await repo.record('sheet', await problem(1), ProblemResult.right, mastery);
    await repo.record('sheet', await problem(2), ProblemResult.shown, mastery);
    await repo.record('sheet', await problem(2), ProblemResult.right, mastery);
    final log = await mastery.all();
    expect([for (final e in log) e.score]..sort(), [0, 0, 0.5, 1]);
    expect({for (final e in log) e.kind}, {MasteryEntry.quiz});
    expect((await problem(1)).unsolved, isFalse); // (solved in the end, set done or not)
    await repo.setState(await problem(2), ProblemState.done);
    expect((await problem(2)).unsolved, isTrue); // (done, but the solution was asked for)
  });

  test('the state of a sheet is not kept for a note that is gone', () async {
    final db = await device();
    final repo = ProblemSheetRepository(LearningRepository(db));
    await repo.mark('sheet', _split, 2);
    await NoteRepository(db).deleteNote('sheet');
    expect((await repo.of('sheet')), isNull);
    await repo.mark('sheet', _split, 2);
    expect((await repo.of('sheet')), isNull);
  });

  test('a corrected sheet that is longer keeps borders, own page and length right, also when it is taken back', () async {
    final db = await device();
    final repo = ProblemSheetRepository(LearningRepository(db));
    await repo.mark('sheet', _split, 2);
    await repo.setOwnPage('sheet', (await repo.of('sheet'))!.problems.first, 2);
    // the sheet's two pages and one of the person's, replaced by three slides
    final plan = planReplacement(count: 3, slideOf: {0: 0, 1: 1}, choice: [0, 1], stuff: {2}, slides: 3);
    expect([for (final i in plan.items) (i.slide, i.page)], [(0, null), (1, null), (2, null), (null, 2)]);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final moves = PageMoveStore(db);
    final move = PageMoveStore.newId();
    await moves.record('sheet', 3, plan.page, id: move);
    await repo.setPages('sheet', sheetPagesAfter(plan, 2));
    var sheet = (await repo.of('sheet'))!;
    expect(sheet.pages, 3);
    expect(sheet.problems.first.ownPage, 3);
    expect([for (final p in sheet.problems) p.cut.page], [0, 0, 1]);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await moves.reverse('sheet', move);
    sheet = (await repo.of('sheet'))!;
    expect(sheet.pages, 2);
    expect(sheet.problems.first.ownPage, 2);
    expect([for (final p in sheet.problems) p.cut.page], [0, 0, 1]);
  });

  test('only notes that are there and open are named', () async {
    final db = await device();
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('notes', {'id': 'locked', 'title': 'Secret', 'created_at': now, 'updated_at': now, 'lock_mode': 1});
    await db.insert('notes', {'id': 'gone', 'title': 'Old', 'created_at': now, 'updated_at': now, 'deleted_at': now});
    final repo = ProblemSheetRepository(LearningRepository(db));
    expect(await repo.titles({'sheet', 'locked', 'gone', 'missing'}), {'sheet': 'Sheet 4'});
    expect(await repo.titles({}), isEmpty);
  });

  test('the version of the rows read from a sheet is older than any change', () {
    expect(Hlc.fromMs(1000) < Hlc.tick(null), isTrue);
  });
}
