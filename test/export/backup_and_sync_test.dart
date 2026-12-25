import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/content_store.dart';
import 'package:notes/data/hidden_text.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/devicesync/hlc.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/export/backup_zip.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notes/lock/note_lock_service.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../devicesync/harness.dart';
import '../support/temp_dir.dart';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _Auth implements DeviceAuth {
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> authenticate(String reason) async => true;
}

/// Does something else when the first note is written out.
class _Meanwhile extends NoteFileService {
  Future<Object?> Function()? then;
  _Meanwhile(super.notes, {required super.supportDirectory});

  @override
  Future<Future<void> Function(ZipSink)?> prepareExport(String noteId, {bool locked = false}) async {
    final job = then;
    then = null;
    await job?.call();
    return super.prepareExport(noteId, locked: locked);
  }
}

/// The note file of [broken] fails half way through.
class _Breaking extends NoteFileService {
  String? broken;
  _Breaking(super.notes, {required super.supportDirectory});

  @override
  Future<Future<void> Function(ZipSink)?> prepareExport(String noteId, {bool locked = false}) async {
    final write = await super.prepareExport(noteId, locked: locked);
    if (noteId != broken) return write;
    return (sink) async {
      await sink.write(Uint8List.fromList(List.filled(5000, 7)));
      throw const FileSystemException('the picture went away');
    };
  }
}

/// Where the backup meets the rest of the app: the sync (versions, deletions), the locks and the files blobs are kept in.
void main() {
  setUpAll(AppDatabase.initFfi);

  const phrase = 'NIGHTINGALE';
  late Directory root;
  late Device a, b;
  late MemoryCloudFolder cloud;
  late SyncSecret secret;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup_sync_');
    secret = SyncSecret.create(Random(5));
    cloud = MemoryCloudFolder();
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
  });
  tearDown(() async {
    ContentStore.shared = null;
    for (final d in [a, b]) {
      await d.db.close();
    }
    await deleteTree(root);
  });

  LibraryBackup backupOf(Device d) => LibraryBackup(d.repo, d.files);

  Future<void> run(Device d) async {
    final r = await FolderSync(folder: cloud, library: d.library, book: d.book, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, key: secret.cloudKey, encrypted: true).run();
    expect(r.problems, isEmpty);
  }

  Future<void> settle() async {
    for (var i = 0; i < 3; i++) {
      await run(a);
      await run(b);
    }
  }

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 3));

  /// Makes a row look last changed [days] ago (a version that is a little past its time, as a second change in one millisecond gives).
  Future<void> age(Device d, String table, String where, List<Object?> args, {int days = 10}) async {
    final at = DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;
    await d.db.update(table, {'updated_at': at, 'hlc': Hlc.fromMs(at) + 3}, where: where, whereArgs: args);
  }

  Future<Set<String>> live(Device d) async => {for (final n in await d.repo.listNotes()) n.id};
  Future<int> hlcOf(Device d, String id) async => (await d.db.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [id])).single['hlc'] as int;

  /// The unpacked entries of the backup at [path], by name.
  Map<String, Uint8List> entries(String path) => {for (final f in ZipDecoder().decodeBytes(File(path).readAsBytesSync()).files) if (f.isFile) f.name: f.readBytes()!};

  void rewrite(String path, Map<String, Uint8List> files) {
    final z = Archive();
    for (final e in files.entries) {
      z.addFile(ArchiveFile.bytes(e.key, e.value));
    }
    File(path).writeAsBytesSync(ZipEncoder().encodeBytes(z));
  }

  group('restoring and the sync', () {
    test('a note and a folder that were deleted for good and are restored stay, on every device', () async {
      final folder = await a.repo.createFolder('Uni');
      final id = await a.note('Algebra', 'the text');
      await a.repo.moveNote(id, folder);
      await age(a, 'notes', 'id = ?', [id]);
      await age(a, 'folders', 'id = ?', [folder]);
      await settle();
      expect(await live(b), {id});
      final path = '${root.path}/x.notationbackup';
      await backupOf(a).write(path);
      await tick();
      await a.repo.deleteNote(id);
      await a.repo.deleteFolder(folder);
      await settle();
      expect(await live(b), isEmpty);

      await tick();
      await backupOf(a).restore(path, mode: RestoreMode.merge);
      expect(await live(a), {id});
      await settle();
      for (final d in [a, b]) {
        expect(await live(d), {id}, reason: d.name);
        expect(await d.text(id), 'the text', reason: d.name);
        expect({for (final f in await d.repo.listFolders()) f.id}, {folder}, reason: d.name);
      }
    });

    test('a restored note has the version it had, so a device that still has it makes no copy, and a later edit there wins', () async {
      final id = await a.note('Algebra', 'the text');
      await age(a, 'notes', 'id = ?', [id]);
      final path = '${root.path}/x.notationbackup';
      await backupOf(a).write(path);
      final version = await hlcOf(a, id);
      await run(a); // (the version of the backup was published once: what follows is known to have grown from it)
      await a.edit(id, 'edited after the backup');

      await backupOf(b).restore(path);
      expect(await hlcOf(b, id), version);
      await settle();
      for (final d in [a, b]) {
        expect(await live(d), {id}, reason: '${d.name}: no copies');
        expect(await d.text(id), 'edited after the backup', reason: d.name);
      }
    });

    test('one note that cannot be read costs that note only', () async {
      final bad = await a.note('Bad', 'lost'), good = await a.note('Good', 'kept');
      await TagRepository(a.db).setTags(bad, ['one']);
      await TagRepository(a.db).setTags(good, ['two']);
      final path = '${root.path}/x.notationbackup';
      await backupOf(a).write(path);
      final files = entries(path);
      final entry = files.keys.singleWhere((k) => k.startsWith('notes/') && k.contains(bad));
      rewrite(path, {...files, entry: Uint8List.fromList([1, 2, 3, 4])});

      final done = await backupOf(b).restore(path);
      expect(done.notes, 1);
      expect(done.warnings, isNotEmpty);
      expect(done.warnings.join(), isNot(matches(RegExp('Exception|Bad state|Error'))));
      expect(await live(b), {good});
      expect(await b.text(good), 'kept');
      expect([for (final r in await b.db.query('note_tags')) r['tag']], ['two']);
    });
  });

  group('writing', () {
    for (final passphrase in [null, 'pw']) {
      test('nothing but the backup itself is written beside it (${passphrase == null ? 'plain' : 'sealed'})', () async {
        await a.note('Algebra', 'the text');
        await a.note('Biology', 'more text');
        final out = await Directory('${root.path}/out').create();
        final backup = backupOf(a);
        final seen = <String>{};
        var notes = 0;
        backup.onEntryWritten = (entry, _) {
          if (entry.endsWith('.notation')) notes++;
          seen.addAll(out.listSync(recursive: true).map((f) => f.uri.pathSegments.last));
        };
        await backup.write('${out.path}/x.notationbackup', passphrase: passphrase);
        expect(notes, 2);
        expect(seen, {'x.notationbackup.part'});
        expect(out.listSync().map((f) => f.uri.pathSegments.last), ['x.notationbackup']);
      });
    }

    test('a note whose file fails half way through is left out, and the backup is read like any other', () async {
      final bad = await a.note('Bad', 'lost'), good = await a.note('Good', 'kept');
      final files = _Breaking(a.repo, supportDirectory: () async => a.dir)..broken = bad;
      final path = '${root.path}/x.notationbackup';
      final summary = await LibraryBackup(a.repo, files).write(path);
      expect(summary.notes, 1);
      expect(summary.warnings.single, startsWith('Bad: it was left out'));
      expect(summary.warnings.single, isNot(matches(RegExp('Exception|Bad state|Error'))), reason: 'a sentence, not the raw error');
      expect(entries(path).keys.where((k) => k.endsWith('.notation')), ['notes/$good.notation']);
      await backupOf(b).restore(path);
      expect(await live(b), {good});
    });

    test('a stored file that is missing costs that row only, and an incomplete backup pushes no complete one out', () async {
      final store = ContentStore.shared = ContentStore(Directory('${root.path}/blobs'));
      final id = await a.note('Algebra', 'the text');
      final cards = CardRepository(a.db);
      final lost = Uint8List.fromList(List.generate(300, (i) => i % 7)), kept = Uint8List.fromList(List.generate(300, (i) => i % 11));
      await cards.putPicture(lost, width: 1, height: 1);
      await cards.putPicture(kept, width: 1, height: 1);

      final dir = '${root.path}/backups';
      var now = DateTime(2026, 12, 1);
      LibraryBackup at() => LibraryBackup(a.repo, a.files, now: () => now);
      final whole = await at().writeInto(dir, keep: 1);
      expect(whole.warnings, isEmpty);

      await store.delete(ContentStore.hashOf(lost));
      for (var day = 2; day < 5; day++) {
        now = DateTime(2026, 12, day);
        final part = await at().writeInto(dir, keep: 1);
        expect(part.warnings, hasLength(1));
        expect(part.warnings.single, isNot(contains('Bad state')));
        expect(part.notes, 1, reason: 'the note is in it');
        expect(File(part.path).existsSync(), isTrue);
      }
      expect(File(whole.path).existsSync(), isTrue, reason: 'the last complete backup stays');
      expect(Directory(dir).listSync(), hasLength(2), reason: 'and the incomplete ones do not pile up');

      final last = Directory(dir).listSync().map((f) => f.path).firstWhere((f) => f != whole.path);
      final done = await backupOf(b).restore(last);
      expect(done.notes, 1);
      expect(await b.text(id), 'the text');
      expect(await b.db.query('card_pictures'), hasLength(1));
    });

    test('a copy that was left when the app stopped is deleted at the next start', () async {
      final left = File('${a.dir.path}/backup_tmp/open-notes-1.db')..createSync(recursive: true);
      left.writeAsStringSync(phrase);
      await NoteLockService(a.repo, a.files, deviceAuth: _Auth(), vault: _Vault(), iterations: 1000).startup();
      expect(left.existsSync(), isFalse);
    });

    test('a locked note that is opened while the backup runs: nothing of it is in the backup in plain', () async {
      final id = await a.note(phrase, 'the $phrase text');
      await a.note('Other', 'nothing');
      final locks = NoteLockService(a.repo, a.files, deviceAuth: _Auth(), vault: _Vault(), iterations: 1000);
      await locks.lockEncrypted(id, 'open sesame');
      await locks.unlock(id, 'open sesame');
      await CardRepository(a.db).addAll(id, [const Flashcard('$phrase front', '$phrase back')]);
      await locks.seal(id);
      expect(await CardRepository(a.db).all(source: id), isEmpty);
      final files = _Meanwhile(a.repo, supportDirectory: () async => a.dir)..then = () => locks.unlock(id, 'open sesame');
      final path = '${root.path}/x.notationbackup';
      await LibraryBackup(a.repo, files).write(path);
      expect(await CardRepository(a.db).all(source: id), hasLength(1), reason: 'it was opened, and is still');
      for (final e in entries(path).entries) {
        expect(latin1.decode(e.value).contains(phrase), isFalse, reason: e.key);
      }
    });

    test('a lost picture of a card made from an open locked note does not stop the backup, nor the note from being put away', () async {
      final store = ContentStore.shared = ContentStore(Directory('${root.path}/blobs'));
      final id = await a.note(phrase, 'the $phrase text');
      final locks = NoteLockService(a.repo, a.files, deviceAuth: _Auth(), vault: _Vault(), iterations: 1000);
      await locks.lockEncrypted(id, 'open sesame');
      await locks.unlock(id, 'open sesame');
      final cards = CardRepository(a.db);
      await cards.addAll(id, [const Flashcard('$phrase front', '$phrase back')]);
      final picture = Uint8List.fromList([1, 2, 3, 4]);
      final pid = await cards.putPicture(picture, width: 1, height: 1);
      await a.db.update('review_cards', {'media': jsonEncode({'picture': pid})}, where: 'source = ?', whereArgs: [id]);
      await store.delete(ContentStore.hashOf(picture));
      final summary = await backupOf(a).write('${root.path}/x.notationbackup');
      expect(summary.warnings, hasLength(1));
      expect(summary.notes, 1);
      await locks.seal(id);
      expect(await cards.all(source: id), isEmpty);
      expect(locks.isOpen(id), isFalse);
    });

    for (final keystore in [true, false]) {
      test('a locked note that is open: nothing made from it is in the backup in plain (${keystore ? 'with' : 'without'} a keystore)', () async {
        final deviceKey = HiddenText.deviceKey;
        addTearDown(() => HiddenText.deviceKey = deviceKey);
        HiddenText.deviceKey = () async => keystore ? (Uint8List(32)..fillRange(0, 32, 7)) : null;
        final store = ContentStore.shared = ContentStore(Directory('${root.path}/blobs'));
        final id = await a.note(phrase, 'the $phrase text'), other = await a.note('Other', 'nothing');
        final locks = NoteLockService(a.repo, a.files, deviceAuth: _Auth(), vault: _Vault(), iterations: 1000);
        await locks.lockEncrypted(id, 'open sesame');
        expect(await locks.unlock(id, 'open sesame'), isTrue);
        // (made after the last save of the note: the encrypted copy does not have them yet)
        final cards = CardRepository(a.db);
        await cards.addAll(id, [const Flashcard('$phrase front', '$phrase back')]);
        await cards.addAll(other, [const Flashcard('open front', 'open back')]);
        final picture = Uint8List.fromList(utf8.encode('$phrase picture'));
        final pid = await cards.putPicture(picture, width: 1, height: 1);
        await a.db.update('review_cards', {'media': jsonEncode({'picture': pid})}, where: 'source = ?', whereArgs: [id]);
        final now = DateTime.now().millisecondsSinceEpoch;
        await a.db.insert('mastery_log', {'id': 'm1', 'note_id': id, 'at': now, 'score': 1.0, 'kind': 'quiz', 'ref': 'What is $phrase'});
        final chat = jsonEncode({
          'm': [
            {'u': true, 't': 'asked $phrase'},
            {'u': false, 't': 'told $phrase', 'r': [id, other]},
          ],
        });
        await a.repo.settings.set('assistant_chat:$other', chat);
        await a.repo.settings.set('assistant_chat:$id', chat);
        final exam = jsonEncode({'q': {'c9': {'f': '$phrase question', 'src': id}, 'c8': {'f': 'open question', 'src': other}}});
        await a.repo.settings.set('mock_exam:e1', exam);
        final before = {for (final t in ['review_cards', 'learning_items', 'settings', 'mastery_log', 'card_pictures']) t: await a.db.query(t)};

        final path = '${root.path}/x.notationbackup';
        final summary = await backupOf(a).write(path);
        expect(summary.warnings, keystore ? isEmpty : hasLength(1));
        for (final e in entries(path).entries) {
          final text = latin1.decode(e.value);
          expect(text.contains(phrase), isFalse, reason: e.key);
          expect(text.contains(base64Encode(picture)), isFalse, reason: e.key);
        }
        expect(latin1.decode(entries(path)['tables/review_cards/00000.jsonl']!), contains('open front'));
        expect(latin1.decode(entries(path)['tables/settings/00000.jsonl']!), contains('open question'));

        expect(Directory('${a.dir.path}/backup_tmp').listSync(), isEmpty, reason: 'the copy it was read from is gone');

        // the library itself is as it was, with the file of the picture
        for (final t in before.keys) {
          expect(await a.db.query(t), before[t], reason: t);
        }
        expect(await store.get(ContentStore.hashOf(picture)), picture);
        // and putting the backup back beside it takes nothing away
        await backupOf(a).restore(path, mode: RestoreMode.merge);
        expect(await a.repo.settings.get('mock_exam:e1'), exam);
        expect(await a.repo.settings.get('assistant_chat:$other'), chat);
        expect(await cards.all(source: id), hasLength(1));

        // what is not in the open is in the encrypted block: another device has it back once the note is opened
        await backupOf(b).restore(path);
        final there = NoteLockService(b.repo, b.files, deviceAuth: _Auth(), vault: _Vault(), iterations: 1000);
        expect(await CardRepository(b.db).all(source: id), isEmpty);
        expect(await there.unlock(id, 'open sesame'), isTrue);
        expect(await b.text(id), 'the $phrase text');
        expect([for (final c in await CardRepository(b.db).all(source: id)) c.card.front], ['$phrase front']);
      });
    }
  });
}
