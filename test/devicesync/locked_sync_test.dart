import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/core/hlc.dart';
import 'package:notes/devicesync/sealed_lock.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_library.dart' show SyncManifest;
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/nativeshare/native_share_provider.dart';
import 'package:notes/nativeshare/share_model.dart';
import 'package:notes/nativeshare/shared_folder_sync.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../nativeshare/fake_share_provider.dart';
import '../support/temp_dir.dart';
import 'harness.dart';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _NoDevice implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> authenticate(String reason) async => false;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late SyncSecret secret;
  late String room;
  late Device a, b;
  late NoteLockService la, lb;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lockedsync_');
    secret = SyncSecret.create(Random(3));
    room = (await secret.roomKeys()).room;
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final o in [a, b]) {
        await d.book.add(PairedDevice(id: o.identity.id, name: o.name, publicKey: o.identity.publicKey, addedAt: 1));
      }
    }
    la = NoteLockService(a.repo, a.files, deviceAuth: _NoDevice(), vault: _Vault(), iterations: 1000);
    lb = NoteLockService(b.repo, b.files, deviceAuth: _NoDevice(), vault: _Vault(), iterations: 1000);
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  Future<void> meet() async {
    final (c1, c2) = await pipe();
    final r = await Future.wait([a.session(c1, secret, room).run(), b.session(c2, secret, room).run()]);
    expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
  }

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 5));

  /// A note with text, a stroke and a text box, synced to the other device.
  Future<String> synced() async {
    final id = await a.note('Diary', 'dear diary');
    final n = (await a.repo.loadNote(id))!;
    n.strokes = {0: [DrawingStroke(color: Colors.black, width: 2, points: [for (var i = 0; i < 6; i++) Offset(i * 4.0, i * 2.0)])]};
    await a.repo.saveNote(n);
    await meet();
    expect(await b.text(id), 'dear diary');
    return id;
  }

  Future<int> count(Device d, String table, String id) async => (await d.db.rawQuery('SELECT COUNT(*) c FROM $table WHERE note_id = ?', [id])).single['c'] as int;

  test('a note locked after it was synced is sealed on the other device: no plaintext left, the lock is there, the secret opens it', () async {
    final id = await synced();
    expect(await count(b, 'strokes', id), greaterThan(0));
    await tick();
    await la.lockEncrypted(id, 'pw');
    await meet();

    expect(await b.repo.locks.lockModeOf(id), 2);
    expect(await b.repo.locks.lockRow(id), isNotNull);
    expect((await b.repo.locks.lockRow(id))!.open, isFalse);
    final row = (await b.db.query('notes', where: 'id = ?', whereArgs: [id])).single;
    expect(row['document_text'], '');
    expect(row['title'], '');
    expect(await count(b, 'strokes', id), 0);
    expect(await count(b, 'text_boxes', id), 0);
    // the lock row is the same on both, and nothing readable travelled
    final rowA = (await a.repo.locks.lockRow(id))!, rowB = (await b.repo.locks.lockRow(id))!;
    expect(rowB.data, rowA.data);
    expect(rowB.wrappedKey, rowA.wrappedKey);
    expect(rowB.salt, rowA.salt);

    expect(await lb.unlock(id, 'wrong'), isFalse);
    expect(await lb.unlock(id, 'pw'), isTrue);
    expect(await b.text(id), 'dear diary');
    expect(await count(b, 'strokes', id), greaterThan(0));
    // opening on B sent no plaintext: A is still locked
    await lb.seal(id);
    await meet();
    expect(await a.repo.locks.lockModeOf(id), 2);
    expect((await a.db.query('notes', where: 'id = ?', whereArgs: [id])).single['document_text'], '');
  });

  test('a lock that arrives for a note readable here takes its words out of the database bytes', () async {
    // (enough different words for several pages of the search index, whose first words are also kept apart)
    final words = [for (final c in 'abcdefghij'.split('')) for (var i = 0; i < 600; i++) '${c}qzx$i'];
    final id = await a.note('Diary', words.join(' '));
    await meet();
    expect(await b.db.rawQuery("SELECT 1 FROM note_fts_idx WHERE instr(CAST(term AS TEXT), 'qzx') > 0"), isNotEmpty);
    // (what receiving it left behind in free pages is dropped, so that the bytes show what taking the lock in leaves)
    await b.db.execute('VACUUM');

    Future<List<String>> found() async {
      final bytes = StringBuffer();
      for (final f in [File('${b.dir.path}/n.db'), File('${b.dir.path}/n.db-wal')]) {
        if (await f.exists()) bytes.write(latin1.decode(await f.readAsBytes(), allowInvalid: true));
      }
      final all = bytes.toString();
      return [for (final w in words) if (all.contains(w)) w];
    }

    expect(await found(), isNotEmpty);
    await tick();
    await la.lockEncrypted(id, 'pw');
    await meet();
    expect(await b.repo.locks.lockModeOf(id), 2);
    expect(await found(), isEmpty);
  });

  test('edits made while a note is unlocked reach the other device as the sealed copy, with the note\'s version', () async {
    final id = await synced();
    await tick();
    await la.lockEncrypted(id, 'pw');
    await meet();
    await tick();
    expect(await la.unlock(id, 'pw'), isTrue);
    await a.edit(id, 'a new line');
    await tick();
    // (A is still open when it meets B: its encrypted copy is brought up to date first, and B gets no plaintext)
    await meet();
    expect((await b.db.query('notes', where: 'id = ?', whereArgs: [id])).single['document_text'], '');
    expect(await lb.unlock(id, 'pw'), isTrue);
    expect(await b.text(id), 'a new line');
    expect(await a.text(id), 'a new line');
  });

  test('a note that is open here is kept open when the other device sends a newer sealed copy; it is taken once the note is closed', () async {
    final id = await synced();
    await la.lockEncrypted(id, 'pw');
    await meet();
    expect(await lb.unlock(id, 'pw'), isTrue);
    await tick();
    expect(await la.unlock(id, 'pw'), isTrue);
    await a.edit(id, 'edited on the laptop');
    await la.seal(id);
    await meet();
    expect(await b.text(id), isNot('edited on the laptop'), reason: 'the open note is not replaced under the person');
    await lb.seal(id);
    await meet();
    expect(await lb.unlock(id, 'pw'), isTrue);
    expect(await b.text(id), 'edited on the laptop');
  });

  test('a lock taken off on the other device keeps, as a locked copy, what only the block here has of an item made from two notes', () async {
    final id = await synced();
    final other = await a.note('Other', 'other text');
    await meet();
    final data = LearningRepository.encodeData({'kind': 'summary', 'content': 'HIDDENSUMMARY', 'model': 'm', 'at': 1, 'cites': [for (final n in [id, other]) {'n': n}]})!;
    final hlc = Hlc.tick(0);
    await b.db.insert('learning_items', {'id': 'made-1', 'grp': 'mn:$id', 'kind': 'made', 'data': data, 'hlc': hlc, 'updated_at': Hlc.ms(hlc), 'removed': 0});
    await tick();
    await lb.lockEncrypted(id, 'pw');
    await lb.lockEncrypted(other, 'other pw');
    await meet();
    await tick();
    // taken off on the laptop: the other note is opened first, and put away again (the item goes into its block there)
    expect(await la.unlock(id, 'pw'), isTrue);
    expect(await la.unlock(other, 'other pw'), isTrue);
    expect(await la.removeLock(id), isTrue);
    await la.seal(other);
    await meet();

    expect(await b.repo.locks.lockModeOf(id), 0);
    final copies = (await b.db.query('note_locks', columns: ['note_id'])).map((r) => r['note_id'] as String).where((n) => n != other).toList();
    expect(copies, hasLength(1));
    expect(await lb.unlock(copies.single, 'pw'), isTrue);
    expect(await lb.unlock(other, 'other pw'), isTrue);
    expect((await b.db.query('learning_items', where: "id = 'made-1' AND removed = 0")).single['data'], contains('HIDDENSUMMARY'));
  });

  test('taking the lock off on one device brings the plain note to the other, which drops its lock', () async {
    final id = await synced();
    await tick();
    await la.lockEncrypted(id, 'pw');
    await meet();
    await tick();
    expect(await la.unlock(id, 'pw'), isTrue);
    expect(await la.removeLock(id), isTrue);
    await meet();
    expect(await b.repo.locks.lockModeOf(id), 0);
    expect(await b.repo.locks.lockRow(id), isNull);
    expect(await b.text(id), 'dear diary');
    expect(await count(b, 'strokes', id), greaterThan(0));
    // and it is a plain note again on both sides
    await tick();
    await a.edit(id, 'plain again');
    await meet();
    expect(await b.text(id), 'plain again');
  });

  test('changed on both devices: the newest wins and the other sealed copy is kept as a locked copy that opens with the same secret', () async {
    final id = await synced();
    await la.lockEncrypted(id, 'pw');
    await meet();
    expect(await la.unlock(id, 'pw'), isTrue);
    expect(await lb.unlock(id, 'pw'), isTrue);
    await tick();
    await a.edit(id, 'laptop edit');
    await la.seal(id);
    await tick();
    await b.edit(id, 'tablet edit');
    await lb.seal(id);
    await meet();
    await meet();
    for (final d in [a, b]) {
      final locked = [for (final r in await d.db.query('notes', columns: ['id'], where: 'lock_mode != 0')) r['id'] as String];
      expect(locked, hasLength(2), reason: '${d.name}: the note and the locked copy of the older one');
    }
    final svc = {a: la, b: lb};
    for (final d in [a, b]) {
      expect(await svc[d]!.unlock(id, 'pw'), isTrue);
      expect(await d.text(id), 'tablet edit', reason: 'the newest wins on ${d.name}');
      final other = [for (final r in await d.db.query('notes', columns: ['id'], where: 'lock_mode != 0 AND id != ?', whereArgs: [id])) r['id'] as String].single;
      expect(await svc[d]!.unlock(other, 'pw'), isTrue);
      expect(await d.text(other), 'laptop edit');
    }
  });

  test('a plain edit made before the lock was heard of never undoes the lock: both end locked, the edit is kept as a plain copy', () async {
    final id = await synced();
    await tick();
    await la.lockEncrypted(id, 'pw');
    await tick();
    await b.edit(id, 'tablet edit, no lock yet');
    await meet();
    await meet();
    await meet();
    for (final d in [a, b]) {
      expect(await d.repo.locks.lockModeOf(id), 2, reason: '${d.name} keeps the lock on the original');
      expect((await d.db.query('notes', where: 'id = ?', whereArgs: [id])).single['document_text'], '');
      expect(await count(d, 'strokes', id), 0);
      final copies = [for (final r in await d.db.query('notes', columns: ['id', 'title', 'document_text'], where: 'id != ?', whereArgs: [id])) r];
      expect(copies, hasLength(1), reason: d.name);
      expect(copies.single['document_text'], 'tablet edit, no lock yet');
      expect(copies.single['title'] as String, contains('from before the sync'));
      expect(await d.repo.locks.lockModeOf(copies.single['id'] as String), 0);
    }
    expect(await lb.unlock(id, 'pw'), isTrue);
    expect(await b.text(id), 'dear diary');
  });

  test('a manifest from a device that does not know locked notes still works, and its plain list never touches a locked note here', () async {
    final id = await synced();
    await tick();
    await la.lockEncrypted(id, 'pw');
    final mine = await a.library.manifest();
    expect(mine.notes.where((n) => n.id == id), isEmpty, reason: 'in the list an older device reads, a locked note is not');
    expect(mine.lockedNotes.single.id, id);
    expect(mine.lockedNotes.single.locked, isTrue);
    final json = mine.toJson();
    expect((json['locked'] as List).single['id'], id);
    // an older device's manifest: no `locked` key; its list says the note is there in plain, at an older version
    final old = SyncManifest.fromJson({
      'folders': [],
      'notes': [
        {'id': id, 'v': 1, 'c': 1, 'f': null, 'star': false, 'del': null},
      ],
      'settings': [],
      'tombs': [],
    });
    expect(old.lockedNotes, isEmpty);
    final plan = await a.library.plan('older-device', a.identity.id, old);
    expect(plan.notes, isEmpty);
    expect(plan.deleteNotes, isEmpty);
    // and a manifest with the key, read back, keeps the line as locked
    final back = SyncManifest.fromJson(jsonDecode(jsonEncode(json)) as Map);
    expect(back.lockedNotes.single.locked, isTrue);
    // a plain note at the same version as a lock never replaces it
    final same = SyncManifest.fromJson({
      'folders': [],
      'notes': [
        {'id': id, 'v': Hlc.ms(mine.lockedNotes.single.version), 'c': 1, 'f': null, 'star': false, 'del': null},
      ],
      'settings': [],
      'tombs': [],
    });
    expect((await a.library.plan('older-device', a.identity.id, same)).notes, isEmpty);
    // a sealed lock that is not sane is not taken
    expect(SealedLock.decode(Uint8List.fromList(utf8.encode('UNILOCK\u0001{"mode":2}'))), isNull);
    expect(SealedLock.decode(Uint8List.fromList([1, 2, 3])), isNull);
  });

  test('the cloud folder carries a locked note as its sealed lock only', () async {
    final cloud = MemoryCloudFolder();
    Future<void> run(Device d) async {
      final r = await FolderSync(
        folder: cloud, library: d.library, book: d.book, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, key: secret.cloudKey, encrypted: true,
      ).run();
      expect(r.problems, isEmpty);
    }

    final id = await a.note('Diary', 'dear diary');
    await run(a);
    await run(b);
    expect(await b.text(id), 'dear diary');
    await tick();
    await la.lockEncrypted(id, 'pw');
    await run(a);
    await run(b);
    expect(await b.repo.locks.lockModeOf(id), 2);
    expect((await b.db.query('notes', where: 'id = ?', whereArgs: [id])).single['document_text'], '');
    expect(await lb.unlock(id, 'pw'), isTrue);
    expect(await b.text(id), 'dear diary');
  });

  test('a share never gets a locked note in any form', () async {
    final hub = FakeShareHub();
    const place = 'Notation Shares/Physics (Notation 3fa9c1)';
    final folder = await a.repo.createFolder('Shared');
    final id = await a.note('Diary', 'private words');
    await a.repo.moveNote(id, folder);
    final open = await a.note('Optics', 'light');
    await a.repo.moveNote(open, folder);
    await la.lockEncrypted(id, 'pw');
    final out = NativeShare(id: 's1', providerId: 'fake', direction: ShareDirection.outgoing, kind: ShareKind.folder, rootId: folder, name: 'Physics', place: place, createdAt: 1);
    final inn = NativeShare(
        id: 's1', providerId: 'fake', direction: ShareDirection.incoming, kind: ShareKind.folder, rootId: folder, name: 'Physics', place: 'alice@$place', role: ShareRole.editor, owner: 'Alice', createdAt: 1);
    await hub.as('alice').share(place, SharePerson('bob', 'bob'), ShareRole.editor);
    Future<void> go(Device d, String user, NativeShare s) async {
      final r = await SharedFolderSync(
        share: s, provider: hub.as(user), library: d.library, db: d.db, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, retryDelays: const [],
      ).run();
      expect(r.sync.problems, isEmpty);
    }

    await go(a, 'alice', out);
    await go(b, 'bob', inn);
    expect({for (final n in await b.repo.listNotes()) n.id}, {open});
    for (final f in hub.folderOf('alice', place).files.values) {
      final text = utf8.decode(f, allowMalformed: true);
      expect(text.contains('UNILOCK'), isFalse);
      expect(text.contains('private words'), isFalse);
      expect(text.contains(id), isFalse, reason: 'not even the id of the locked note is told');
    }
  });
}
