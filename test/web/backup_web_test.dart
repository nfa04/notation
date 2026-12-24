@TestOn('browser')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/backup_zip.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notes/lock/lock_crypto.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notes/web/web_files.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

/// The whole-library backup in a browser: SQLite compiled to WebAssembly, files in memory. (`sqlite3.wasm` beside this file is a link to
/// the one the web build ships.)
const _quickSeal = LockKdf.argon2id(memoryKiB: 1024, iterations: 1, parallelism: 1);
const _phrase = 'Dear diary, my very secret phrase';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _Device implements DeviceAuth {
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> authenticate(String reason) async => true;
}

class _Lib {
  final Database db;
  final NoteRepository repo;
  final NoteFileService files;
  _Lib(this.db, this.repo, this.files);

  static var _n = 0;
  static Future<_Lib> make() async {
    final path = 'backup-test-${_n++}.db';
    await databaseFactory.deleteDatabase(path);
    final db = await databaseFactory.openDatabase(path,
        options: OpenDatabaseOptions(
            version: schemaVersion,
            singleInstance: false,
            onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
            onCreate: (db, _) async {
              for (final sql in createStatements) {
                await db.execute(sql);
              }
            }));
    final repo = NoteRepository(db);
    final dir = await Directory('/support/lib$_n').create(recursive: true);
    return _Lib(db, repo, NoteFileService(repo, supportDirectory: () async => dir));
  }

  Future<String> note(String title, String text) async {
    final id = await repo.createNote(title: title);
    final note = (await repo.loadNote(id))!;
    note.documentText = text;
    await repo.saveNote(note);
    return id;
  }

  Future<String> textOf(String id) async => (await repo.loadNote(id))!.documentText;

  LibraryBackup get backup => LibraryBackup(repo, files)..sealKdf = _quickSeal;
}

void main() {
  setUpAll(() {
    installWebFiles();
    databaseFactory = createDatabaseFactoryFfiWeb(noWebWorker: true, options: SqfliteFfiWebOptions(sqlite3WasmUri: Uri.parse('/web/sqlite3.wasm')));
  });

  for (final passphrase in [null, 'open sesame']) {
    test('a backup is made and restored, and nothing but it is written beside it (${passphrase == null ? 'plain' : 'sealed'})', () async {
      final a = await _Lib.make(), b = await _Lib.make();
      // (long enough to be deflated)
      final text = 'integrals and sums ' * 200;
      final id = await a.note('Algebra', text);
      final out = await Directory('/tmp/out-${passphrase == null}').create(recursive: true);
      final path = '${out.path}/x.notationbackup';
      final backup = a.backup;
      final seen = <String>{};
      backup.onEntryWritten = (_, _) => seen.addAll(out.listSync(recursive: true).map((f) => f.uri.pathSegments.last));
      final summary = await backup.write(path, passphrase: passphrase);
      expect(summary.warnings, isEmpty);
      expect(summary.notes, 1);
      expect(seen, {'x.notationbackup.part'});
      expect(out.listSync().map((f) => f.uri.pathSegments.last), ['x.notationbackup']);
      final done = await b.backup.restore(path, passphrase: passphrase);
      expect(done.warnings, isEmpty);
      expect(await b.textOf(id), text);
    });
  }

  test('a locked note that is open is not in the backup in plain', () async {
    final a = await _Lib.make();
    final id = await a.note(_phrase, 'the $_phrase text');
    final locks = NoteLockService(a.repo, a.files, deviceAuth: _Device(), vault: _Vault(), iterations: 1000);
    await locks.lockEncrypted(id, 'open sesame');
    await locks.unlock(id, 'open sesame');
    final cards = CardRepository(a.db);
    await cards.addAll(id, [const Flashcard('$_phrase front', '$_phrase back')]);
    const path = '/tmp/locked.notationbackup';
    final summary = await a.backup.write(path);
    expect(summary.lockedNotes, 1);
    for (final f in ZipDecoder().decodeBytes(await File(path).readAsBytes()).files) {
      expect(latin1.decode(f.readBytes()!).contains(_phrase), isFalse, reason: f.name);
    }
    expect(await cards.all(source: id), hasLength(1), reason: 'it is still open here');
  });

  test('a zip with a streamed entry, one that failed and places past the ZIP64 mark is read', () async {
    final out = BytesBuilder();
    final zip = StreamingZipWriter(_Memory(out), zip64At: 10);
    await zip.addStreamed('one', (sink) async {
      await sink.write(Uint8List.fromList([1, 2]));
      await sink.write(Uint8List.fromList([3]));
    });
    await expectLater(zip.addStreamed('broken', (sink) async {
      await sink.write(Uint8List.fromList([9, 9]));
      throw StateError('gone');
    }), throwsStateError);
    await zip.add('two', Uint8List.fromList(List.filled(1000, 4)));
    await zip.finish();
    final files = ZipDecoder().decodeBytes(out.takeBytes()).files;
    expect([for (final f in files) f.name], ['one', 'two']);
    expect(files.first.readBytes(), [1, 2, 3]);
    expect(files.last.readBytes(), List.filled(1000, 4));
  });
}

class _Memory implements ZipSink {
  final BytesBuilder out;
  _Memory(this.out);
  @override
  Future<void> write(Uint8List bytes) async => out.add(bytes);
}
