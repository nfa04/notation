import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/util/backup_zip.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../support/temp_dir.dart';

class _CollectingSink implements ZipSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  @override
  Future<void> write(Uint8List bytes) async => _builder.add(bytes);
  Uint8List takeBytes() => _builder.takeBytes();
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository repo;
  late NoteFileService files;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('note_file_cleanup');
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    repo = NoteRepository(db);
    files = NoteFileService(repo, supportDirectory: () async => dir);
  });

  tearDown(() async {
    await db.close();
    await deleteTree(dir);
  });

  test('importBytes deletes the orphan note row when materialise fails', () async {
    final srcId = await repo.createNote(title: 'Original');
    final bytes = await files.exportBytes(srcId);
    expect(bytes, isNotNull);

    files.beforeRestoreCommit = () async => throw StateError('simulated failure');
    await expectLater(
      files.importBytes(bytes!, id: 'new-orphan-id'),
      throwsStateError,
    );

    final rows = await db.query('notes', where: 'id = ?', whereArgs: ['new-orphan-id']);
    expect(rows, isEmpty);
  });

  test('fileNameFor guards Windows reserved names, trailing dots/spaces, and surrogate pairs', () {
    expect(NoteFileService.fileNameFor('CON', 'abcdef1234'), '_CON (cdef1234).notation');
    expect(NoteFileService.fileNameFor('nul.txt', 'abcdef1234'), '_nul.txt (cdef1234).notation');
    expect(NoteFileService.fileNameFor('COM1', 'abcdef1234'), '_COM1 (cdef1234).notation');
    expect(NoteFileService.fileNameFor('lpt9', 'abcdef1234'), '_lpt9 (cdef1234).notation');
    expect(NoteFileService.fileNameFor('Hello...   ', 'abcdef1234'), 'Hello (cdef1234).notation');

    // 79 ASCII chars + 2-unit emoji => truncating at 80 must drop the whole emoji rather than splitting its surrogate pair.
    final title = '${'a' * 79}\u{1F600}';
    final name = NoteFileService.fileNameFor(title, 'abcdef1234');
    expect(name, '${'a' * 79} (cdef1234).notation');
    for (var i = 0; i < name.length; i++) {
      final code = name.codeUnitAt(i);
      expect(code >= 0xD800 && code <= 0xDFFF, isFalse, reason: 'unpaired surrogate at index $i');
    }
  });

  test('prepareExport skips files that vanish between prepare and sink write', () async {
    final id = await repo.createNote(title: 'With missing PDF');
    final pdfFile = File('${dir.path}/sample.pdf')..writeAsBytesSync(Uint8List.fromList([1, 2, 3, 4]));
    final note = (await repo.loadNote(id))!;
    note.pdfPath = pdfFile.path;
    note.pdfName = 'sample.pdf';
    note.pdfPageCount = 1;
    await repo.saveNote(note);

    final write = await files.prepareExport(id);
    expect(write, isNotNull);

    await pdfFile.delete();
    final sink = _CollectingSink();
    await write!(sink);
    expect(sink.takeBytes(), isNotEmpty);
  });

  test('exportBytes handles withHistory true when history service is null', () async {
    final id = await repo.createNote(title: 'No history');
    expect(files.history, isNull);
    final bytes = await files.exportBytes(id, withHistory: true);
    expect(bytes, isNotNull);
  });
}
