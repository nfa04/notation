import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/content_store.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/migration_runner.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/template_repository.dart';
import 'package:notes/export/backup_zip.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/old_tables.dart';
import 'support/quick_seal.dart';
import 'support/temp_dir.dart';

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

Uint8List _bytes(int n, [int seed = 1]) => Uint8List.fromList(List.generate(n, (i) => (i * 31 + seed) % 256));

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('content_store'));
  tearDown(() async {
    ContentStore.shared = null;
    await deleteTree(root);
  });

  Future<Database> openDb(String name) => AppDatabase.open(path: '${root.path}/$name.db');
  ContentStore storeAt(String name) => ContentStore(Directory('${root.path}/$name'));

  group('schema steps', () {
    test('a column that is there is skipped, every other error fails', () async {
      final db = await openDatabase(inMemoryDatabasePath, singleInstance: false);
      await db.execute('CREATE TABLE t (a TEXT)');
      await runMigrationStatement(db, 'ALTER TABLE t ADD COLUMN a TEXT'); // there already: skipped
      await runMigrationStatement(db, 'ALTER TABLE t ADD COLUMN b INTEGER');
      expect({for (final r in await db.rawQuery('PRAGMA table_info(t)')) r['name']}, {'a', 'b'});
      // a table that is not there is an error, as is anything else that is wrong
      await expectLater(runMigrationStatement(db, 'ALTER TABLE nope ADD COLUMN c TEXT'), throwsA(isA<DatabaseException>()));
      await expectLater(runMigrationStatement(db, 'ALTER TABLE t ADD COLUMN d NOT A TYPE ((('), throwsA(isA<DatabaseException>()));
      // the duplicate that is not looked up (a statement the runner does not read as an ADD COLUMN) is no longer swallowed
      await expectLater(runMigrationStatement(db, 'CREATE TABLE t (a TEXT)'), throwsA(isA<DatabaseException>()));
      await db.close();
    });

    test('an upgrade from version 68 adds the columns (also to a database that lacks the tables), and keeps the rows', () async {
      final path = '${root.path}/old.db';
      final old = await databaseFactory.openDatabase(path,
          options: OpenDatabaseOptions(version: 68, onCreate: (db, _) async {
            await db.execute('CREATE TABLE notes (id TEXT PRIMARY KEY)'); // (a database always has it: the steps to versions 71 and 72 add columns to these)
            await db.execute('CREATE TABLE text_boxes (id TEXT PRIMARY KEY)');
            await db.execute('CREATE TABLE strokes (id INTEGER PRIMARY KEY)'); // (the step to version 78 adds a column to it)
            await createOldTextTables(db);
            await db.execute('CREATE TABLE note_locks (note_id TEXT PRIMARY KEY, mode INTEGER NOT NULL, salt BLOB NOT NULL, iterations INTEGER NOT NULL, verifier BLOB, nonce BLOB, data BLOB, open INTEGER NOT NULL DEFAULT 0, wrapped_key BLOB)');
            await db.execute('CREATE TABLE templates (id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at INTEGER NOT NULL, data BLOB NOT NULL)');
            await db.execute('INSERT INTO templates (id, name, created_at, data) VALUES (?, ?, 1, ?)', ['t', 'T', _bytes(10)]);
          }));
      await old.close();
      final db = await AppDatabase.open(path: path);
      Future<Set<String>> cols(String t) async => {for (final r in await db.rawQuery('PRAGMA table_info($t)')) r['name'] as String};
      expect(await cols('note_locks'), contains('data_sha'));
      expect(await cols('templates'), contains('data_sha'));
      expect(await cols('card_pictures'), contains('png_sha')); // (made, as the database lacked it)
      expect((await db.query('templates')).single['data'], _bytes(10));
      expect((await db.rawQuery('PRAGMA user_version')).single.values.single, schemaVersion);
      await db.close();
    });
  });

  group('the store', () {
    test('a blob is a file named by its SHA-256, only whole files appear, a damaged one is refused', () async {
      final store = storeAt('s');
      final data = _bytes(5000);
      final sha = await store.put(data);
      expect(sha, ContentStore.hashOf(data));
      expect(store.fileOf(sha).path.replaceAll(r'\', '/'), endsWith('/${sha.substring(0, 2)}/$sha'));
      expect(await store.get(sha), data);
      expect(await store.get(ContentStore.hashOf(_bytes(3))), isNull);
      // a write that stopped halfway leaves a .part that nobody reads
      File('${store.fileOf(sha).path}.abc.part').writeAsBytesSync([1, 2, 3]);
      expect(await store.get(sha), data);
      // a file that is not what its name says
      store.fileOf(sha).writeAsBytesSync(_bytes(5000, 9));
      await expectLater(store.get(sha), throwsStateError);
      expect(() => store.fileOf('../../etc/passwd'), throwsArgumentError);
      expect(await store.put(data, force: true), sha);
      expect(await store.get(sha), data);
    });
  });

  group('rows and files', () {
    test('templates and card pictures keep only the SHA-256 in the row, and read back; the file goes with the row', () async {
      final db = await openDb('a');
      final store = ContentStore.shared = storeAt('a-blobs');
      final templates = TemplateRepository(db);
      final data = _bytes(3000, 4);
      final id = await templates.save('Weekly', data);
      final row = (await db.query('templates')).single;
      expect(row['data'], isEmpty);
      expect(row['data_sha'], ContentStore.hashOf(data));
      expect(await templates.bytes(id), data);
      await templates.delete(id);
      expect(await store.get(ContentStore.hashOf(data)), isNull);

      final cards = CardRepository(db);
      final png = _bytes(2000, 7);
      final pid = await cards.putPicture(png, width: 4, height: 4);
      expect((await db.query('card_pictures')).single['png_sha'], ContentStore.hashOf(png));
      expect((await db.query('card_pictures')).single['png'], isEmpty);
      expect(await cards.picture(pid), png);
      expect(await store.get(ContentStore.hashOf(png)), png);
      await db.close();
    });

    test('a lock: the ciphertext is in a file, the row has its SHA-256; unlock, put away, take the lock off', () async {
      final db = await openDb('l');
      final store = ContentStore.shared = storeAt('l-blobs');
      final repo = NoteRepository(db);
      final files = NoteFileService(repo, supportDirectory: () async => root);
      final service = NoteLockService(repo, files, deviceAuth: _Device(), vault: _Vault(), iterations: 1000);
      final id = await repo.createNote(title: 'Diary', id: 'n1');
      final n = (await repo.loadNote(id))!..documentText = 'a very secret sentence';
      await repo.saveNote(n);
      await service.lockEncrypted(id, 'open sesame');
      await service.seal(id);
      var row = (await db.query('note_locks')).single;
      expect(row['data'], isNull);
      final sha = row['data_sha'] as String;
      final cipher = (await store.get(sha))!;
      expect(ContentStore.hashOf(cipher), sha);
      // the secret is not in the file (nor anywhere on disk beside the encrypted copy)
      expect(String.fromCharCodes(cipher).contains('a very secret sentence'), isFalse);
      expect((await repo.locks.lockRow(id))!.data, cipher);

      expect(await service.unlock(id, 'open sesame'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'a very secret sentence');
      await service.seal(id);
      row = (await db.query('note_locks')).single;
      expect(row['data_sha'], isNot(sha)); // (a new nonce: a new file)
      expect(await store.get(sha), isNull); // and the old one is gone

      final now = row['data_sha'] as String;
      await repo.locks.removeLock(id);
      expect(await store.get(now), isNull);
      await db.close();
    });

    test('rows that are still inline move to files, are checked, and read the same; a crash halfway leaves every row readable', () async {
      final db = await openDb('m');
      final tpl = TemplateRepository(db); // (no store yet: inline, as every row was before)
      final a = await tpl.save('A', _bytes(900, 1)), b = await tpl.save('B', _bytes(900, 2)), c = await tpl.save('C', _bytes(900, 3));
      await db.insert('card_pictures', {'id': 'p', 'png': _bytes(500, 5), 'width': 1, 'height': 1});
      await NoteRepository(db).createNote(title: 'L', id: 'x');
      await db.insert('note_locks', {'note_id': 'x', 'mode': 2, 'salt': _bytes(16), 'iterations': 1, 'nonce': _bytes(12), 'data': _bytes(700, 6), 'open': 0});
      final store = ContentStore.shared = storeAt('m-blobs');

      // a crash after a file was written and before the row said so: the row still has its bytes
      await store.put(_bytes(900, 1));
      File('${store.fileOf(ContentStore.hashOf(_bytes(900, 2))).path}.zzz.part')
        ..createSync(recursive: true)
        ..writeAsBytesSync([9, 9]);
      expect(await TemplateRepository(db).bytes(a), _bytes(900, 1));
      expect(await TemplateRepository(db).bytes(b), _bytes(900, 2));

      // stopped after the first row: the others are as they were, all readable
      var asked = 0;
      final first = await BlobKeeper.moveAll(db, store, shouldStop: () => asked++ >= 1);
      expect(first, 1);
      for (final (id, seed) in [(a, 1), (b, 2), (c, 3)]) {
        expect(await TemplateRepository(db).bytes(id), _bytes(900, seed));
      }

      // a stored file that is damaged is written again before a row points to it
      store.fileOf(ContentStore.hashOf(_bytes(900, 3))).createSync(recursive: true);
      store.fileOf(ContentStore.hashOf(_bytes(900, 3))).writeAsBytesSync(_bytes(900, 99));
      expect(await BlobKeeper.moveAll(db, store), 4);
      expect(await BlobKeeper.moveAll(db, store), 0); // (nothing is left)
      for (final r in await db.query('templates')) {
        expect(r['data'], isEmpty);
        expect(r['data_sha'], isNotNull);
      }
      expect(await TemplateRepository(db).bytes(c), _bytes(900, 3));
      expect(await CardRepository(db).picture('p'), _bytes(500, 5));
      expect((await db.query('note_locks')).single['data'], isNull);
      expect((await LockRepository(db).lockRow('x'))!.data, _bytes(700, 6));

      // the sweep takes what no row points to (and the stray .part), and nothing that a row points to
      final stray = await store.put(_bytes(100, 42));
      expect(await BlobKeeper.sweep(db, store), 0); // (too new: it may be written before its row)
      final later = DateTime.now().add(const Duration(hours: 1));
      expect(await BlobKeeper.sweep(db, store, now: later), 2);
      expect(await store.get(stray), isNull);
      expect(await TemplateRepository(db).bytes(a), _bytes(900, 1));
      // a database that cannot be read deletes nothing
      await db.close();
      expect(await BlobKeeper.sweep(db, store, now: later.add(const Duration(days: 1))), 0);
      expect(await store.get(ContentStore.hashOf(_bytes(900, 1))), _bytes(900, 1));
    });
  });

  group('backup and export', () {
    test('a backup carries the bytes of blobs that live in files, and a restore puts them in files again', () async {
      final a = await openDb('ba');
      final storeA = ContentStore.shared = storeAt('ba-blobs');
      final repoA = NoteRepository(a);
      final filesA = NoteFileService(repoA, supportDirectory: () async => root);
      final svc = NoteLockService(repoA, filesA, deviceAuth: _Device(), vault: _Vault(), iterations: 1000);
      final id = await repoA.createNote(title: 'Diary', id: 'locked1');
      await repoA.saveNote((await repoA.loadNote(id))!..documentText = 'hush');
      await svc.lockEncrypted(id, 'pw');
      await svc.seal(id);
      final tplBytes = _bytes(4000, 3), pngBytes = _bytes(1500, 8);
      final tplId = await repoA.templates.save('T', tplBytes);
      final picId = await CardRepository(a).putPicture(pngBytes, width: 2, height: 2);
      final cipher = (await repoA.locks.lockRow(id))!.data!;
      expect(await storeA.get(ContentStore.hashOf(cipher)), cipher);

      final backup = LibraryBackup(repoA, filesA)..sealKdf = quickSealKdf;
      final path = '${root.path}/lib.notationbackup';
      await backup.write(path);

      final b = await openDb('bb');
      final storeB = ContentStore.shared = storeAt('bb-blobs');
      final repoB = NoteRepository(b);
      final filesB = NoteFileService(repoB, supportDirectory: () async => root);
      await LibraryBackup(repoB, filesB).restore(path);

      expect(await repoB.templates.bytes(tplId), tplBytes);
      expect(await CardRepository(b).picture(picId), pngBytes);
      expect((await b.query('templates')).single['data_sha'], ContentStore.hashOf(tplBytes));
      expect((await repoB.locks.lockRow(id))!.data, cipher);
      expect((await b.query('note_locks')).single['data_sha'], ContentStore.hashOf(cipher));
      expect(await storeB.get(ContentStore.hashOf(cipher)), cipher);
      await a.close();
      await b.close();
    });

    test('a note with a PDF streams into the same archive entries as the in-memory export', () async {
      final db = await openDb('x');
      final repo = NoteRepository(db);
      final files = NoteFileService(repo, supportDirectory: () async => root);
      final pdf = File('${root.path}/doc.pdf')..writeAsBytesSync(_bytes(200000, 5));
      final pic = File('${root.path}/pic.png')..writeAsBytesSync(_bytes(30000, 6));
      final id = await repo.createNote(title: 'With a PDF', id: 'pdfnote');
      final note = (await repo.loadNote(id))!
        ..documentText = 'text'
        ..pdfName = 'doc.pdf'
        ..pdfPath = pdf.path
        ..pdfPageCount = 1;
      await repo.saveNote(note);
      final whole = (await files.exportBytes(id))!;

      final out = File('${root.path}/streamed.notation');
      expect(await files.exportTo(id, out.path), isTrue);
      expect(File('${out.path}.part').existsSync(), isFalse);
      Map<String, Uint8List> entries(Uint8List zip) => {
            for (final f in ZipDecoder().decodeBytes(zip).files.where((f) => f.isFile)) f.name: Uint8List.fromList(f.content as List<int>),
          };
      final a = entries(whole), b = entries(out.readAsBytesSync());
      expect(b.keys.toList(), a.keys.toList());
      for (final k in a.keys.where((k) => k != 'manifest.json')) {
        // (the manifest says when the file was made)
        expect(b[k], a[k], reason: k);
      }
      expect(b['source.pdf'], pdf.readAsBytesSync());
      expect(pic.existsSync(), isTrue);

      // to a sink of our own, and for a note that is not there
      final chunks = <int>[];
      final ok = await files.exportToSink(id, _Collect(chunks));
      expect(ok, isTrue);
      expect(entries(Uint8List.fromList(chunks))['source.pdf'], pdf.readAsBytesSync());
      expect(await files.exportTo('missing', '${root.path}/none.notation'), isFalse);
      expect(File('${root.path}/none.notation').existsSync(), isFalse);
      expect(File('${root.path}/none.notation.part').existsSync(), isFalse);
      await db.close();
    });
  });
}

class _Collect implements ZipSink {
  final List<int> into;
  _Collect(this.into);
  @override
  Future<void> write(Uint8List bytes) async => into.addAll(bytes);
}
