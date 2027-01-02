import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/learning_sync.dart';
import 'package:notes/review/exam_sheet.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('a note deleted for good takes its lines off exam sheets, here and after a sync, and its quote words with it', () async {
    final dir = await Directory.systemTemp.createTemp('xs_gone');
    final db = await AppDatabase.open(path: '${dir.path}/a.db');
    addTearDown(() async {
      await db.close();
      await deleteTree(dir);
    });
    final notes = NoteRepository(db);
    final id = await notes.createNote(title: 'lecture');
    final settings = SettingsRepository(db);
    await settings.set('quote_text:$id/m1', 'words of the note');
    await settings.set('quote_headings:$id', '{}');

    final sheets = ExamSheetRepository(LearningRepository(db));
    final sheet = await sheets.open('course', 'exam', 'Exam sheet');
    final line = ExamLine(id: ExamSheetRepository.lineId(sheet.id, ExamLineKind.formula, id, 0, 'a = b'), kind: ExamLineKind.formula, text: 'a = b', noteId: id, page: 0);
    await sheets.put(sheet.id, line);
    await sheets.put(sheet.id, ExamLine(id: 'xs.${sheet.id}.own', kind: ExamLineKind.own, text: 'mine'));
    final group = ExamSheetRepository.group(sheet.id);
    final before = await LearningSync(db).rows(group);

    await notes.deleteNote(id);
    expect((await sheets.load(sheet.id))!.lines.map((l) => l.text).join(','), 'mine');
    // (as on a device that does not have the removal yet)
    await db.delete('learning_items', where: 'id = ?', whereArgs: [line.id]);
    await LearningSync(db).applyRows(group, before);
    expect((await sheets.load(sheet.id))!.lines.map((l) => l.text).join(','), 'mine');
    expect(await settings.get('quote_text:$id/m1'), isNull);
    expect(await settings.get('quote_headings:$id'), isNull);
  });
}
