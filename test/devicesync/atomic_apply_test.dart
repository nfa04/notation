import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/devicesync/sync_library.dart';

import '../support/temp_dir.dart';
import 'harness.dart';

/// A note file service whose restore breaks, as an app that is closed in the middle of taking a note over.
class _BreaksOnRestore extends NoteFileService {
  _BreaksOnRestore(super.notes, {required super.supportDirectory});
  bool breaks = true;

  @override
  Future<ImportResult> restoreInto(String noteId, Uint8List bytes) async {
    if (breaks) throw const FileSystemException('closed in the middle of it');
    return super.restoreInto(noteId, bytes);
  }
}

/// Taking a note over is all or nothing: one that did not come in completely is asked for again, not taken for agreed.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device x, b;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('atomicapply_');
    x = await Device.create('Laptop', root);
    b = await Device.create('Tablet', root);
  });
  tearDown(() async {
    for (final d in [x, b]) {
      await d.db.close();
    }
    await deleteTree(root);
  });

  test('a new note whose content did not come in is fetched again by the next sync, and ends with all of it', () async {
    final n = await x.note('Shared', 'the whole text');
    final info = (await x.library.noteInfo(n))!;
    final bytes = (await x.library.noteBytes(n))!;
    final files = _BreaksOnRestore(b.repo, supportDirectory: () async => b.dir);
    final library = SyncLibrary(b.db, b.repo, files, b.settings, busy: () => b.busy);
    await expectLater(library.applyNote(x.identity.id, info, bytes, data: true, meta: true), throwsA(isA<FileSystemException>()));
    // what is left cannot be taken for the version that was sent, and nothing was marked as agreed
    expect((await library.noteInfo(n))!.version, isNot(info.version));
    expect(await library.mark(x.identity.id, n), isNull);
    // the next meeting asks for it again, and with the content it comes in whole, without a copy of the empty note
    final plan = await library.plan(x.identity.id, b.identity.id, await x.library.manifest());
    expect(plan.notes[n]?.data, isTrue, reason: 'the half note was not asked for again');
    files.breaks = false;
    await library.applyNote(x.identity.id, info, bytes, data: true, meta: true);
    expect(await b.text(n), 'the whole text');
    expect((await library.noteInfo(n))!.version, info.version);
    expect((await b.repo.listNotes()).length, 1, reason: 'a copy of the empty note was kept');
  });

  test('a note that is here already keeps its version and its mark until the new content is in', () async {
    final n = await x.note('Shared', 'v1');
    await b.library.applyNote(x.identity.id, (await x.library.noteInfo(n))!, await x.library.noteBytes(n), data: true, meta: true);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await x.edit(n, 'v2');
    final info = (await x.library.noteInfo(n))!;
    final bytes = (await x.library.noteBytes(n))!;
    final before = (await b.library.noteInfo(n))!;
    final files = _BreaksOnRestore(b.repo, supportDirectory: () async => b.dir);
    final library = SyncLibrary(b.db, b.repo, files, b.settings, busy: () => b.busy);
    await expectLater(library.applyNote(x.identity.id, info, bytes, data: true, meta: true), throwsA(isA<FileSystemException>()));
    expect((await library.noteInfo(n))!.version, before.version);
    expect((await library.mark(x.identity.id, n))!.version, before.version);
    files.breaks = false;
    await library.applyNote(x.identity.id, info, bytes, data: true, meta: true);
    expect(await b.text(n), 'v2');
    expect((await library.mark(x.identity.id, n))!.version, info.version);
  });
}
