import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/study_plans_api.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

class _Api extends ExtensionApi with StudyPlansApi {
  @override
  final StudyPlanner studyPlans;
  _Api(this.studyPlans);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late StudyPlanner planner;

  String day(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  DateTime ahead(int days) => DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day + days);

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('study_plans_api_');
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    final repo = NoteRepository(db);
    final note = await repo.createNote(title: 'Cells');
    planner = StudyPlanner(repo.settings, CardRepository(db), TaskRepository(db));
    final plan = StudyPlanEntry(id: 'p1', name: 'Biology', exam: ahead(12), units: [StudyUnit(id: 'u', noteId: note, title: 'Cells', fromPage: 0, toPage: 2, minutes: 60)]);
    await repo.settings.set('${StudyPlanner.planPrefix}p1', jsonEncode(plan.toJson()));
    await planner.load();
  });
  tearDown(() async {
    planner.dispose();
    await db.close();
    deleteTreeSync(dir);
  });

  test('the exam of a study plan is put on another day, and the sessions are planned for it', () async {
    final said = await _Api(planner).replanStudyPlan('p1', exam: day(ahead(9)));
    expect(said, startsWith('The exam of "Biology" is on ${day(ahead(9))} now. Done:'));
    expect(day(planner.plans.single.exam), day(ahead(9)));
    expect(planner.plans.single.sessions.where((s) => s.session.start.isAfter(ahead(10))), isEmpty);
  });

  test('a day that is none, or is past, changes nothing', () async {
    for (final wrong in ['in 9 days', '2026-02-31', day(ahead(-1))]) {
      await expectLater(_Api(planner).replanStudyPlan('p1', exam: wrong), throwsA(isA<ExtensionError>()), reason: wrong);
    }
    expect(day(planner.plans.single.exam), day(ahead(12)));
  });
}
