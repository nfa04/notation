import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/exam_collect.dart';
import 'package:notes/review/mastery.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('formulas and definitions of the notes come weakest first; a locked note gives none', () async {
    final dir = await Directory.systemTemp.createTemp('xcollect');
    final db = await AppDatabase.open(path: '${dir.path}/a.db');
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    final repo = NoteRepository(db);
    Future<String> note(String title, String text) async {
      final id = await repo.createNote(title: title);
      final data = (await repo.loadNote(id))!;
      data.textBoxes[0] = [TextBoxWidgetModel(id: 't$title', position: Offset.zero, initialText: text)];
      await repo.saveNote(data);
      return id;
    }

    final known = await note('known', 'Trace: the sum of the diagonal entries of a matrix');
    final weak = await note('weak', r'$$\det(A - \lambda I) = 0$$');
    final secret = await note('secret', 'Rank: the number of independent columns of a matrix');
    await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [secret]);
    final now = DateTime.now();
    final index = MasteryIndex.of(const [], [
      MasteryEntry(id: '1', noteId: known, page: 0, at: now, score: 1, kind: MasteryEntry.mock),
      MasteryEntry(id: '2', noteId: weak, page: 0, at: now, score: 0, kind: MasteryEntry.mock),
    ]);
    final found = await examCandidates(repo, [known, weak, secret], index, now.add(const Duration(minutes: 1)));
    expect([for (final c in found) c.noteId], [weak, known]);
    expect(found.last.term, 'Trace');
  });
}
