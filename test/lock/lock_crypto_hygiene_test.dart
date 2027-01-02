import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart' show DartPbkdf2;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/sealed_lock.dart';
import 'package:notes/devicesync/sync_library.dart';
import 'package:notes/core/lock_crypto.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notes/core/pbkdf2_native_io.dart';
import 'package:notes/web/web_tab_guard.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

class _RecordingAuth implements DeviceAuth {
  final List<String> events;
  bool allow = true;

  _RecordingAuth(this.events);

  @override
  Future<bool> available() async => true;

  @override
  Future<bool> authenticate(String reason) async {
    events.add('auth');
    return allow;
  }
}

class _RecordingVault implements PassphraseVault {
  final List<String> events;
  final Map<String, String> kept = {};

  _RecordingVault(this.events);

  @override
  Future<String?> read(String noteId) async {
    events.add('read');
    return kept[noteId];
  }

  @override
  Future<void> write(String noteId, String secret) async {
    events.add('write');
    kept[noteId] = secret;
  }

  @override
  Future<void> delete(String noteId) async {
    events.add('delete');
    kept.remove(noteId);
  }
}

class _RecordingPresenceVault extends _RecordingVault implements PresenceCheckableVault {
  _RecordingPresenceVault(super.events);

  @override
  Future<bool> has(String noteId) async {
    events.add('has');
    return kept.containsKey(noteId);
  }

  @override
  Future<String?> readUnprompted(String noteId) async => null;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late NoteFileService files;
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lock_crypto_hygiene');
    repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    files = NoteFileService(repo, supportDirectory: () async => dir);
  });

  tearDown(() => deleteTree(dir));

  Future<String> createSampleNote({String text = 'Secret body'}) async {
    final id = await repo.createNote(title: 'Private');
    final n = (await repo.loadNote(id))!;
    n.documentText = text;
    await repo.saveNote(n);
    return id;
  }

  group('lock_crypto AAD', () {
    test('encrypt and decrypt succeed with matching AAD and fail with mismatched or empty AAD', () async {
      final key = randomBytes(32);
      final clear = Uint8List.fromList(utf8.encode('hello world'));
      final aadA = NoteLockService.lockAad('payload', 'note-a');
      final aadB = NoteLockService.lockAad('payload', 'note-b');
      final aadWrap = NoteLockService.lockAad('wrap', 'note-a');

      final sealed = await encrypt(key, clear, aad: aadA);
      expect(await decrypt(key, sealed.nonce, sealed.data, aad: aadA), clear);
      expect(await decrypt(key, sealed.nonce, sealed.data, aad: aadB), isNull);
      expect(await decrypt(key, sealed.nonce, sealed.data, aad: aadWrap), isNull);
      expect(await decrypt(key, sealed.nonce, sealed.data), isNull);
    });

    test('default empty AAD remains backward compatible with legacy ciphertexts', () async {
      final key = randomBytes(32);
      final clear = Uint8List.fromList(utf8.encode('legacy payload'));

      final sealed = await encrypt(key, clear);
      expect(await decrypt(key, sealed.nonce, sealed.data), clear);
      expect(await decrypt(key, sealed.nonce, sealed.data, aad: const []), clear);
      expect(await decrypt(key, sealed.nonce, sealed.data, aad: NoteLockService.lockAad('payload', 'n1')), isNull);
    });
  });

  group('NoteLockService AAD enforcement, legacy upgrade, and sync origin binding', () {
    const light = LockKdf.argon2id(memoryKiB: 64, iterations: 1, parallelism: 1);

    // The app reads the bound locks but does not make them yet: 0.3.0 to 0.3.2 leave them out without a word (LockRow.writtenAad).
    test('a new lock, and an old one that is opened and put away again, stays in the format 0.3.x reads', () async {
      /// What `SealedLock.decode` of 0.3.0 to 0.3.2 takes: format 1 or 2, and its `decrypt` knows no associated data.
      Future<bool> opensOn032(Uint8List bytes, String secret) async {
        if (ascii.decode(bytes.sublist(0, 7)) != 'UNILOCK' || (bytes[7] != 1 && bytes[7] != 2)) return false;
        final j = jsonDecode(utf8.decode(bytes.sublist(8))) as Map;
        final salt = base64.decode(j['salt'] as String), wrapped = base64.decode(j['key'] as String);
        final kek = await deriveKeyWithKdf(secret, salt, LockKdf.parse(j['kdf'] as String?, j['it'] as int));
        final dataKey = await decrypt(kek, wrapped.sublist(0, 12), wrapped.sublist(12));
        return dataKey != null && await decrypt(dataKey, base64.decode(j['nonce'] as String), base64.decode(j['data'] as String)) != null;
      }

      // (as the app makes the service, but for the cheaper key derivation)
      NoteLockService service(LockKdf kdf) => NoteLockService(repo, files, deviceAuth: _RecordingAuth([]), vault: _RecordingVault([]), kdf: kdf);
      Future<Uint8List> sent(String id) async => SealedLock.encode((await repo.locks.lockRow(id))!);

      final id = await createSampleNote(text: 'Words');
      await service(light).lockEncrypted(id, 'secret');
      expect(await opensOn032(await sent(id), 'secret'), isTrue, reason: 'a new lock');

      // Opened with the same key derivation (nothing to strengthen) and with a stronger one (the key is wrapped again).
      for (final kdf in [light, const LockKdf.argon2id(memoryKiB: 128, iterations: 1, parallelism: 1)]) {
        final locks = service(kdf);
        expect(await locks.unlock(id, 'secret'), isTrue);
        expect((await repo.loadNote(id))!.documentText, 'Words');
        await locks.seal(id);
        expect((await repo.locks.lockRow(id))!.kdf, kdf.encode());
        expect(await opensOn032(await sent(id), 'secret'), isTrue, reason: 'opened and put away with ${kdf.encode()}');
      }

      // A bound lock (from a device that makes them) opens here and is not made weaker.
      final bound = await createSampleNote(text: 'Bound words');
      await NoteLockService(repo, files, deviceAuth: _RecordingAuth([]), vault: _RecordingVault([]), kdf: light, writtenAad: 1).lockEncrypted(bound, 'secret');
      final locks = service(const LockKdf.argon2id(memoryKiB: 128, iterations: 1, parallelism: 1));
      expect(await locks.unlock(bound, 'secret'), isTrue);
      expect((await repo.loadNote(bound))!.documentText, 'Bound words');
      await locks.seal(bound);
      expect((await repo.locks.lockRow(bound))!.aadVersion, 1);
      expect(await locks.unlock(bound, 'secret'), isTrue);
      expect((await repo.loadNote(bound))!.documentText, 'Bound words');
    });

    test('locks written with aadVersion 1 strictly reject swapped or empty-AAD ciphertexts', () async {
      final locks = NoteLockService(
        repo,
        files,
        deviceAuth: _RecordingAuth([]),
        vault: _RecordingVault([]),
        kdf: light,
        writtenAad: 1,
      );
      final noteA = await createSampleNote(text: 'Note A secret');
      final noteB = await createSampleNote(text: 'Note B secret');

      await locks.lockEncrypted(noteA, 'passphrase');
      await locks.lockEncrypted(noteB, 'other');

      final rowA = (await repo.locks.lockRow(noteA))!;
      expect(rowA.aadVersion, 1);
      expect(rowA.aadNoteId, isNull);
      expect(rowA.aadOriginVersion, isNull);

      // Verify ciphertexts really use note-bound AAD and cannot decrypt with empty AAD.
      final kek = await deriveKeyWithKdf('passphrase', rowA.salt, light);
      expect(
        await decrypt(kek, Uint8List.sublistView(rowA.wrappedKey!, 0, 12), Uint8List.sublistView(rowA.wrappedKey!, 12), aad: const []),
        isNull,
      );
      final unwrappedKey = await decrypt(
        kek,
        Uint8List.sublistView(rowA.wrappedKey!, 0, 12),
        Uint8List.sublistView(rowA.wrappedKey!, 12),
        aad: NoteLockService.lockAad('wrap', noteA),
      );
      expect(unwrappedKey, isNotNull);
      expect(await decrypt(unwrappedKey!, rowA.nonce!, rowA.data!, aad: const []), isNull);
      final payload = await decrypt(unwrappedKey, rowA.nonce!, rowA.data!, aad: NoteLockService.lockAad('payload', noteA));
      expect(payload, isNotNull);

      // Transplanting noteA's AAD-v1 lock row onto noteB strictly fails.
      await repo.locks.putLock(noteB, rowA.copyWith(open: false));
      expect(await locks.unlock(noteB, 'passphrase'), isFalse);
      expect(locks.isOpen(noteB), isFalse);

      // An empty-AAD ciphertext falsely marked aadVersion == 1 is strictly rejected (no fallback).
      final emptyWrapped = await encrypt(kek, unwrappedKey, aad: const []);
      final emptyPayload = await encrypt(unwrappedKey, payload!, aad: const []);
      final forgedV1 = LockRow(
        mode: rowA.mode,
        salt: rowA.salt,
        iterations: rowA.iterations,
        nonce: emptyPayload.nonce,
        data: emptyPayload.data,
        open: false,
        wrappedKey: Uint8List.fromList([...emptyWrapped.nonce, ...emptyWrapped.data]),
        kdf: rowA.kdf,
        aadVersion: 1,
      );
      await repo.locks.putLock(noteA, forgedV1);
      expect(await locks.unlock(noteA, 'passphrase'), isFalse);
      expect(locks.isOpen(noteA), isFalse);
    });

    test('legacy aadVersion 0 lock unlocks via fallback and auto-upgrades to strict aadVersion 1', () async {
      final locks = NoteLockService(
        repo,
        files,
        deviceAuth: _RecordingAuth([]),
        vault: _RecordingVault([]),
        kdf: light,
        writtenAad: 1,
      );
      final id = await createSampleNote(text: 'Compat body');
      await locks.lockEncrypted(id, 'secret');

      // Re-seal using legacy empty AAD and aadVersion 0.
      final cur = (await repo.locks.lockRow(id))!;
      final kek = await deriveKeyWithKdf('secret', cur.salt, light);
      final dk = (await decrypt(
        kek,
        Uint8List.sublistView(cur.wrappedKey!, 0, 12),
        Uint8List.sublistView(cur.wrappedKey!, 12),
        aad: NoteLockService.lockAad('wrap', id),
      ))!;
      final clear = (await decrypt(dk, cur.nonce!, cur.data!, aad: NoteLockService.lockAad('payload', id)))!;
      final legacyWrap = await encrypt(kek, dk, aad: const []);
      final legacyData = await encrypt(dk, clear, aad: const []);
      await repo.locks.putLock(
        id,
        LockRow(
          mode: cur.mode,
          salt: cur.salt,
          iterations: cur.iterations,
          nonce: legacyData.nonce,
          data: legacyData.data,
          open: false,
          wrappedKey: Uint8List.fromList([...legacyWrap.nonce, ...legacyWrap.data]),
          kdf: cur.kdf,
          aadVersion: 0,
        ),
      );

      expect(await locks.unlock(id, 'secret'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'Compat body');

      final upgraded = (await repo.locks.lockRow(id))!;
      expect(upgraded.aadVersion, 1);
      expect(upgraded.aadNoteId, isNull);
      expect(upgraded.aadOriginVersion, isNull);
      final newKek = await deriveKeyWithKdf('secret', upgraded.salt, light);
      expect(
        await decrypt(
          newKek,
          Uint8List.sublistView(upgraded.wrappedKey!, 0, 12),
          Uint8List.sublistView(upgraded.wrappedKey!, 12),
          aad: const [],
        ),
        isNull,
      );
      expect(await decrypt(dk, upgraded.nonce!, upgraded.data!, aad: const []), isNull);
      await locks.seal(id);
      expect(await locks.unlock(id, 'secret'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'Compat body');
    });

    test('conflict copy preserves aadNoteId/aadOriginVersion, decrypts cleanly, and rejects forged origin in _applySealed', () async {
      final locks = NoteLockService(
        repo,
        files,
        deviceAuth: _RecordingAuth([]),
        vault: _RecordingVault([]),
        kdf: light,
        writtenAad: 1,
      );
      final settings = SettingsRepository(repo.database);
      final library = SyncLibrary(repo.database, repo, files, settings);

      final id = await createSampleNote(text: 'Local locked version');
      await locks.lockEncrypted(id, 'secret');
      final origRow = (await repo.locks.lockRow(id))!;
      final origInfo = (await library.noteInfo(id))!;

      // Incoming conflicting sealed lock for the same note id (newer, unknown lineage).
      final incomingVersion = origInfo.version + 10000;
      final incomingRow = LockRow(
        mode: 2,
        salt: randomBytes(16),
        iterations: 1,
        nonce: randomBytes(12),
        data: randomBytes(48),
        wrappedKey: randomBytes(60),
        kdf: light.encode(),
        aadVersion: 1,
      );
      final incomingBytes = SealedLock.encode(incomingRow);
      final incomingInfo = SyncNote(id, incomingVersion, origInfo.created, null, false, null, locked: true);
      await library.applyNote('peer-1', incomingInfo, incomingBytes, data: true, meta: true);

      final copyId = SyncLibrary.copyId(id, origInfo.version);
      final copyRow = (await repo.locks.lockRow(copyId))!;
      expect(copyRow.aadVersion, 1);
      expect(copyRow.aadNoteId, id);
      expect(copyRow.aadOriginVersion, origInfo.version);
      expect(copyRow.data, origRow.data);

      // SealedLock v3 round-trips origin/originVer and decrypts on unlock, upgrading to copyId.
      final encodedCopy = SealedLock.encode(copyRow);
      expect(encodedCopy[7], SealedLock.versionAad);
      final decodedCopy = SealedLock.decode(encodedCopy)!;
      expect(decodedCopy.aadNoteId, id);
      expect(decodedCopy.aadOriginVersion, origInfo.version);

      expect(await locks.unlock(copyId, 'secret'), isTrue);
      expect((await repo.loadNote(copyId))!.documentText, 'Local locked version');
      final rebound = (await repo.locks.lockRow(copyId))!;
      expect(rebound.aadVersion, 1);
      expect(rebound.aadNoteId, isNull);
      expect(rebound.aadOriginVersion, isNull);

      // Forged origin mismatch in _applySealed is rejected without creating the note.
      final forgedId = 'forged-target-id';
      final forgedInfo = SyncNote(forgedId, incomingVersion + 1000, 1, null, false, null, locked: true);
      await library.applyNote('peer-1', forgedInfo, encodedCopy, data: true, meta: true);
      expect(await repo.locks.lockRow(forgedId), isNull);
      expect(await repo.database.query('notes', where: 'id = ?', whereArgs: [forgedId]), isEmpty);
    });

    test('v91->v93 and v92->v93 migrations add concept tables and aad columns with default 0', () async {
      final dbDir = await Directory.systemTemp.createTemp('lock_mig_v93');
      addTearDown(() => deleteTree(dbDir));

      const legacyNoteLocks = '''
        CREATE TABLE IF NOT EXISTS note_locks (
          note_id     TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE,
          mode        INTEGER NOT NULL,
          salt        BLOB NOT NULL,
          iterations  INTEGER NOT NULL,
          verifier    BLOB,
          nonce       BLOB,
          data        BLOB,
          open        INTEGER NOT NULL DEFAULT 0,
          wrapped_key BLOB,
          data_sha    TEXT,
          kdf         TEXT
        )
      ''';

      Future<void> seedAndVerify(String name, int fromVersion, {required bool omitConcepts}) async {
        final path = '${dbDir.path}/$name.db';
        final old = await databaseFactory.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: fromVersion,
            onCreate: (d, _) async {
              for (final sql in createStatements) {
                if (omitConcepts && sql.contains('concept_')) continue;
                if (sql.contains('aad_version')) {
                  await d.execute(legacyNoteLocks);
                } else {
                  await d.execute(sql);
                }
              }
              await d.insert('notes', {'id': 'legacy-n', 'title': '', 'created_at': 1, 'updated_at': 1, 'lock_mode': 2});
              await d.insert('note_locks', {
                'note_id': 'legacy-n',
                'mode': 2,
                'salt': Uint8List(16),
                'iterations': 1,
                'nonce': Uint8List(12),
                'data': Uint8List(32),
                'open': 0,
                'wrapped_key': Uint8List(60),
                'kdf': 'argon2id:64:1:1',
              });
            },
          ),
        );
        await old.close();

        final upgraded = await AppDatabase.open(path: path);
        addTearDown(upgraded.close);
        expect((await upgraded.rawQuery('PRAGMA user_version')).single.values.single, schemaVersion);
        final tables = {
          for (final r in await upgraded.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'"))
            r['name'] as String,
        };
        expect(tables, containsAll(['concept_mentions', 'concept_relations', 'concept_state', 'concept_same', 'concept_wrong']));
        final cols = {for (final r in await upgraded.rawQuery('PRAGMA table_info(note_locks)')) r['name'] as String};
        expect(cols, containsAll(['aad_version', 'aad_note_id', 'aad_origin_ver']));

        final row = (await LockRepository(upgraded).lockRow('legacy-n'))!;
        expect(row.aadVersion, 0);
        expect(row.aadNoteId, isNull);
        expect(row.aadOriginVersion, isNull);
      }

      await seedAndVerify('v91', 91, omitConcepts: true);
      await seedAndVerify('v92', 92, omitConcepts: false);
    });
  });

  group('unlockWithDevice ordering', () {
    const light = LockKdf.argon2id(memoryKiB: 64, iterations: 1, parallelism: 1);

    test('runs deviceAuth.authenticate before reading non-biometric PassphraseVault', () async {
      final events = <String>[];
      final auth = _RecordingAuth(events);
      final vault = _RecordingVault(events);
      final locks = NoteLockService(repo, files, deviceAuth: auth, vault: vault, kdf: light);
      final id = await createSampleNote();
      await locks.lockEncrypted(id, 'pw', allowDevice: true);

      // Auth denied -> vault.read must never be called.
      events.clear();
      auth.allow = false;
      expect(await locks.unlockWithDevice(id, 'Unlock'), isFalse);
      expect(events, ['auth']);

      // Auth allowed -> auth happens strictly before read.
      events.clear();
      auth.allow = true;
      expect(await locks.unlockWithDevice(id, 'Unlock'), isTrue);
      expect(events, ['auth', 'read']);
    });

    test('checks has() first on PresenceCheckableVault and skips auth when absent', () async {
      final events = <String>[];
      final auth = _RecordingAuth(events);
      final vault = _RecordingPresenceVault(events);
      final locks = NoteLockService(repo, files, deviceAuth: auth, vault: vault, kdf: light);
      final id = await createSampleNote();
      await locks.lockEncrypted(id, 'pw', allowDevice: false);

      events.clear();
      expect(await locks.unlockWithDevice(id, 'Unlock'), isFalse);
      expect(events, ['has']);
    });
  });

  group('key buffer zeroing', () {
    const light = LockKdf.argon2id(memoryKiB: 64, iterations: 1, parallelism: 1);

    bool isAllZero(Uint8List bytes) => bytes.every((b) => b == 0);

    test('zeroes cached key buffer on seal, removeLock, lockReplacedBySync, changeSecret, and dispose', () async {
      final locks = NoteLockService(
        repo,
        files,
        deviceAuth: _RecordingAuth([]),
        vault: _RecordingVault([]),
        kdf: light,
      );

      // 1. seal
      final idSeal = await createSampleNote();
      await locks.lockWithPasscode(idSeal, '1111');
      final sealKey = locks.debugKeyFor(idSeal)!;
      expect(isAllZero(sealKey), isFalse);
      await locks.seal(idSeal);
      expect(locks.debugKeyFor(idSeal), isNull);
      expect(isAllZero(sealKey), isTrue);

      // 2. removeLock
      final idRemove = await createSampleNote();
      await locks.lockWithPasscode(idRemove, '2222');
      final removeKey = locks.debugKeyFor(idRemove)!;
      expect(isAllZero(removeKey), isFalse);
      expect(await locks.removeLock(idRemove), isTrue);
      expect(locks.debugKeyFor(idRemove), isNull);
      expect(isAllZero(removeKey), isTrue);

      // 3. lockReplacedBySync
      final idSync = await createSampleNote();
      await locks.lockWithPasscode(idSync, '3333');
      final syncKey = locks.debugKeyFor(idSync)!;
      expect(isAllZero(syncKey), isFalse);
      await locks.lockReplacedBySync(idSync);
      expect(locks.debugKeyFor(idSync), isNull);
      expect(isAllZero(syncKey), isTrue);

      // 4. changeSecret zeroes the old key and caches a distinct non-zero key
      final idChange = await createSampleNote();
      await locks.lockWithPasscode(idChange, '4444');
      final oldKey = locks.debugKeyFor(idChange)!;
      expect(isAllZero(oldKey), isFalse);
      expect(await locks.changeSecret(idChange, '5555'), isTrue);
      final newKey = locks.debugKeyFor(idChange)!;
      expect(identical(oldKey, newKey), isFalse);
      expect(isAllZero(oldKey), isTrue);
      expect(isAllZero(newKey), isFalse);

      // 5. dispose zeroes all remaining cached keys
      locks.dispose();
      expect(isAllZero(newKey), isTrue);
    });
  });

  group('pbkdf2Native buffer hygiene', () {
    test(
      'returns identical RFC 6070 / PBKDF2-HMAC-SHA256 vectors after zeroing native buffers',
      () async {
        expect(
          _hex(pbkdf2Native('password', Uint8List.fromList(utf8.encode('salt')), 1, 32)!),
          '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
        );
        expect(
          _hex(pbkdf2Native('password', Uint8List.fromList(utf8.encode('salt')), 4096, 32)!),
          'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a',
        );
        final emptyDart = await DartPbkdf2(
          macAlgorithm: Hmac.sha256(),
          iterations: 1,
          bits: 256,
        ).deriveKeyFromPassword(password: '', nonce: Uint8List(0));
        expect(
          _hex(pbkdf2Native('', Uint8List(0), 1, 32)!),
          _hex(await emptyDart.extractBytes()),
        );
      },
      skip: pbkdf2IsNative ? false : 'no OpenSSL on this machine',
    );
  });

  group('WebTabGuard IO no-op', () {
    test('reports single active tab and ignores lifecycle calls on IO', () async {
      final guard = WebTabGuard();
      var notifications = 0;
      guard.addListener(() => notifications++);

      expect(guard.takenOver, isFalse);
      expect(guard.anotherTabActive, isFalse);

      await guard.start();
      expect(guard.takenOver, isFalse);
      expect(guard.anotherTabActive, isFalse);

      guard.takeOver();
      expect(guard.takenOver, isFalse);
      expect(guard.anotherTabActive, isFalse);
      expect(notifications, 0);

      guard.dispose();
    });
  });
}
