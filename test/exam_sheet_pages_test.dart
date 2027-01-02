import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/exact_pdf.dart';
import 'package:notes/export/note_export_service.dart';
import 'package:notation_content/models/canvas_models.dart';

import 'support/temp_dir.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(AppDatabase.initFfi);

  test('a text box on the second side is printed, and one on a third page is told of', () async {
    final dir = await Directory.systemTemp.createTemp('xs_pages');
    final db = await AppDatabase.open(path: '${dir.path}/a.db');
    addTearDown(() async {
      await db.close();
      await deleteTree(dir);
    });
    final notes = NoteRepository(db);
    final id = await notes.createNote(title: 'sheet');
    final service = NoteExportService(notes);

    Future<void> box(int page) async {
      final data = (await notes.loadNote(id))!;
      data.textBoxes[page] = [TextBoxWidgetModel(id: 'box$page', position: const Offset(80, 80), initialText: 'F = ma')];
      await notes.saveNote(data);
    }

    await box(1);
    var written = await writtenSides(service, id, 2);
    expect(written.pages.join(','), '0,1');
    expect(written.more, isFalse);
    expect((await writtenSides(service, id, 1)).more, isTrue);

    await box(2);
    written = await writtenSides(service, id, 2);
    expect(written.pages.join(','), '0,1');
    expect(written.more, isTrue);
  });
}
