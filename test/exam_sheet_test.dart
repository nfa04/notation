import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/page_move_repository.dart';
import 'package:notes/data/learning_sync.dart';
import 'package:notes/review/exam_sheet.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late Directory dir;
  final open = <Database>[];
  var devices = 0;

  setUp(() async => dir = await Directory.systemTemp.createTemp('xsheet'));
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
    for (final id in ['lecture', 'diary']) {
      await db.insert('notes', {'id': id, 'title': id, 'created_at': now, 'updated_at': now});
    }
    return db;
  }

  ExamLine line(String sheet, String text, {String note = 'lecture', double order = 1}) =>
      ExamLine(id: ExamSheetRepository.lineId(sheet, ExamLineKind.formula, note, 0, text), kind: ExamLineKind.formula, text: text, noteId: note, page: 0, order: order);

  test('rules and lines are kept, two devices choosing different lines keep both, and a locked note shows nothing', () async {
    final a = await device(), b = await device();
    final onA = ExamSheetRepository(LearningRepository(a)), onB = ExamSheetRepository(LearningRepository(b));
    final sheet = await onA.open('course', 'exam', 'Exam sheet');
    expect((await onB.open('course', 'exam', 'Exam sheet')).id, sheet.id);
    await onA.setRules(sheet.id, const SheetRules(sides: 2, marginMm: 20, minPt: 8, textPt: 6));
    await onA.put(sheet.id, line(sheet.id, 'a = b'));
    await onB.put(sheet.id, line(sheet.id, 'c = d', note: 'diary', order: 2));
    await onB.put(sheet.id, line(sheet.id, 'a = b'));
    final group = ExamSheetRepository.group(sheet.id);
    final fromB = await LearningSync(b).rows(group);
    await LearningSync(a).applyRows(group, fromB);
    var now = (await onA.load(sheet.id))!;
    expect([for (final l in now.lines) l.text], ['a = b', 'c = d']);
    expect(now.rules.textPt, 8); // (never below the smallest allowed)

    await a.update('notes', {'lock_mode': 1}, where: "id = 'diary'");
    now = (await onA.load(sheet.id))!;
    expect([for (final l in now.lines) l.text], ['a = b']);
  });

  test('the page of a line follows moved pages, a deleted page shows none, and a chosen line is still known as chosen', () async {
    final db = await device();
    final sheets = ExamSheetRepository(LearningRepository(db));
    final sheet = await sheets.open('course', 'exam', 'Exam sheet');
    await sheets.put(sheet.id, line(sheet.id, 'a = b'));
    // a page is put in front
    final moves = PageMoveStore(db);
    await moves.record('lecture', 3, (page) => page + 1);
    var now = (await sheets.load(sheet.id))!;
    expect(now.lines.single.page, 1);
    expect(now.lineOf(ExamLineKind.formula, 'lecture', 'a = b')!.id, now.lines.single.id);
    // and that page is taken away
    await moves.record('lecture', 4, (page) => page == 1 ? null : (page > 1 ? page - 1 : page));
    now = (await sheets.load(sheet.id))!;
    expect(now.lines.single.text, 'a = b');
    expect(now.lines.single.page, isNull);
  });

  test('lines are never cut, a column that is full passes on, and what does not fit is named', () {
    const rules = SheetRules(marginMm: 20);
    final h = rules.columnHeightPt;
    final packed = packSheet([
      (width: 10, height: h * 0.6),
      (width: 10, height: h * 0.6), // (second column)
      (width: rules.columnWidthPt + 5, height: 10), // (too wide for any)
      (width: 10, height: h * 2), // (too tall)
      (width: 10, height: h * 0.6), // (the sheet is full here)
      (width: 10, height: 10),
    ], rules);
    expect([for (final s in packed.spots) (s.index, s.side, s.column)], [(0, 0, 0), (1, 0, 1)]);
    expect(packed.left, [2, 3, 4, 5]);
    expect(packed.fill.single, greaterThan(0.55));
    // with a back side the fifth goes there
    expect(packSheet([(width: 10, height: h), (width: 10, height: h), (width: 10, height: h)], rules.copyWith(sides: 2)).spots.last.side, 1);
  });

  test('writing below two millimetres on paper is counted', () {
    // (800 units across an A4 sheet: 1 unit is 0.26 mm)
    expect(smallLines([30, 7, 5, 1], 800, ExamPaper.a4), 2);
  });
}
