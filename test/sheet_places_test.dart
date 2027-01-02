import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/learning_sync.dart';
import 'package:notes/pdf/question_split.dart';
import 'package:notes/review/mastery.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/problem_sheet.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/screens/problem_strip.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _unit = StudyUnit(id: 'u', noteId: 'lecture', title: 'Eigenvalues', fromPage: 2, toPage: 2, minutes: 20);
const _other = StudyUnit(id: 'v', noteId: 'lecture', title: 'Traces', fromPage: 4, toPage: 4, minutes: 20);

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('a result of a sheet counts for the lecture page its problem is about, and follows a change of it', () async {
    final dir = await Directory.systemTemp.createTemp('places');
    final open = <Database>[];
    addTearDown(() async {
      for (final db in open) {
        await db.close();
      }
      await dir.delete(recursive: true);
    });
    Future<Database> device(String name) async {
      final db = await AppDatabase.open(path: '${dir.path}/$name.db');
      open.add(db);
      final now = DateTime.now().millisecondsSinceEpoch;
      final folder = await NoteRepository(db).createFolder('Algebra');
      for (final (id, title) in [('sheet', 'Sheet 4'), ('lecture', 'Lecture 3')]) {
        await db.insert('notes', {'id': id, 'title': title, 'folder_id': folder, 'created_at': now, 'updated_at': now});
      }
      return db;
    }

    final db = await device('a');
    final sheets = ProblemSheetRepository(LearningRepository(db)), log = MasteryRepository(db);
    await sheets.mark('sheet', const SheetSplit([SheetCut(page: 0, y: 0.1, label: '1'), SheetCut(page: 0, y: 0.5, label: '2')], recognised: true), 1);
    Future<SheetProblem> problem() async => (await sheets.of('sheet'))!.problems.first;
    Future<(double?, double?)> recall(MasteryRepository of) async {
      final index = MasteryIndex.of(const [], await of.all());
      final when = DateTime.now().add(const Duration(minutes: 1));
      return (index.forUnit(_unit, when).recall, index.forUnit(_other, when).recall);
    }

    // (checked before anything was found: it counts for the sheet)
    await sheets.record('sheet', await problem(), ProblemResult.right, log);
    expect((await recall(log)).$1, isNull);

    final controller = SheetController(
        notes: NoteRepository(db),
        noteId: 'sheet',
        readLines: () async => const [],
        find: (text, only) async => only.contains('lecture') ? const [Place('lecture', 2)] : const []);
    addTearDown(controller.dispose);
    await controller.load();
    await controller.suggest();
    expect((await problem()).places.single.page, 2);
    expect((await recall(log)).$1, isNotNull);
    expect((await recall(log)).$2, isNull);
    expect((await log.inNotes({'lecture'})).length, 1);
    expect(await log.inNotes({'sheet'}), hasLength(0));

    // changed by hand: nothing stays at the old place, and nothing counts twice after checking again
    await sheets.setPlaces('sheet', await problem(), const [Place('lecture', 4)], byHand: true);
    await sheets.record('sheet', await problem(), ProblemResult.right, log);
    expect((await recall(log)).$1, isNull);
    expect((await recall(log)).$2, isNotNull);
    expect(await log.all(), hasLength(1));

    // the other device, after a sync of both
    final there = await device('b');
    await LearningSync(there).applyRows(LearningRepository.sheetGroup('sheet'), await LearningSync(db).rows(LearningRepository.sheetGroup('sheet')));
    for (final row in await db.query('mastery_log')) {
      await there.insert('mastery_log', row);
    }
    final far = await recall(MasteryRepository(there));
    expect(far.$1, isNull);
    expect(far.$2, isNotNull);
  });
}
