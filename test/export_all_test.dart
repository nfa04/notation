import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/bulk_export.dart';
import 'package:notes/export/note_export_service.dart';
import 'package:notes/l10n/text.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/export_all_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late Directory dir;
  late BulkExporter bulk;

  setUp(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['notes', 'folders', 'text_boxes', 'strokes']) {
      await db.delete(t);
    }
    repo = NoteRepository(db);
    dir = await Directory.systemTemp.createTemp('export_all_');
    bulk = BulkExporter(repo, NoteExportService(repo), files: NoteFileService(repo, supportDirectory: () async => dir));
  });
  tearDown(() => deleteTree(dir));

  Future<String> notebook(String title, String text, {String? folder}) async {
    final id = await repo.createNote(title: title, folderId: folder);
    final note = (await repo.loadNote(id))!;
    note.textBoxes[0] = [TextBoxWidgetModel(id: 'b-$id', position: const Offset(40, 100), size: const Size(300, 60), initialText: text)];
    await repo.saveNote(note);
    return id;
  }

  /// A library with one note outside any folder and two in a folder tree, and a locked one.
  Future<void> library() async {
    final course = await repo.createFolder('Course');
    final week = await repo.createFolder('Week 1', parentId: course);
    await notebook('Loose', 'outside');
    await notebook('Syllabus', 'syllabus', folder: course);
    await notebook('Lab', 'lab text', folder: week);
    final locked = await notebook('Secret', 'hidden');
    await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [locked]);
  }

  test('the whole library goes into one ZIP in folders that mirror the app, and the temporary files are gone', () async {
    await library();
    final before = Directory.systemTemp.listSync().whereType<Directory>().where((d) => d.path.contains('notation_export_')).length;
    final zipPath = '${dir.path}/all.zip';
    final result = await bulk.runIntoZip(await bulk.itemsOfLibrary(), BulkFormat.markdown, zipPath);
    expect(result.written.length, 3);
    expect(result.skippedLocked, 1);
    final names = [for (final f in ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync()).files) if (f.isFile) f.name]..sort();
    expect(names, ['Course/Syllabus.md', 'Course/Week 1/Lab.md', 'Loose.md']);
    expect(Directory.systemTemp.listSync().whereType<Directory>().where((d) => d.path.contains('notation_export_')).length, before);
  });

  test('Notation files go into the ZIP too, and a cancelled export writes no ZIP', () async {
    await library();
    final zipPath = '${dir.path}/files.zip';
    await bulk.runIntoZip(await bulk.itemsOfLibrary(), BulkFormat.notation, zipPath);
    final names = [for (final f in ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync()).files) if (f.isFile) f.name];
    expect(names.where((n) => n.endsWith('.notation')).length, 3);

    final cut = '${dir.path}/cut.zip';
    final result = await bulk.runIntoZip(await bulk.itemsOfLibrary(), BulkFormat.markdown, cut, cancelled: () => true);
    expect(result.cancelled, isTrue);
    expect(File(cut).existsSync(), isFalse);
  });

  testWidgets('the settings section writes a ZIP into the chosen folder and says so', (tester) async {
    await tester.runAsync(library);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: ExportAllSettings(exporter: bulk, pickZip: () async => dir.path)))));
    await tester.tap(find.byKey(const ValueKey('export-all-zip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('export-kind-markdown')));
    for (var i = 0; i < 50; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      if (!tester.widget<Text>(find.byKey(const ValueKey('export-all-message'))).data!.startsWith('Writing')) break;
    }
    final message = tester.widget<Text>(find.byKey(const ValueKey('export-all-message'))).data!;
    expect(message, contains('Exported 3 notes'));
    expect(dir.listSync().any((e) => e.path.endsWith('.zip')), isTrue);
  });
}
