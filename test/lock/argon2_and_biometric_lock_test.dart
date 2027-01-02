import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/sealed_lock.dart';
import 'package:notes/core/lock_crypto.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

class _LegacyVault implements PassphraseVault {
  final Map<String, String> kept = {};
  int reads = 0;

  @override
  Future<String?> read(String id) async {
    reads++;
    return kept[id];
  }

  @override
  Future<void> write(String id, String s) async => kept[id] = s;

  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _PresenceVault implements PassphraseVault, PresenceCheckableVault {
  final Map<String, String> kept = {};
  int reads = 0;
  int hasCalls = 0;

  @override
  Future<bool> has(String noteId) async {
    hasCalls++;
    return kept.containsKey(noteId);
  }

  @override
  Future<String?> readUnprompted(String noteId) async => null;

  @override
  Future<String?> read(String noteId) async {
    reads++;
    return kept[noteId];
  }

  @override
  Future<void> write(String noteId, String secret) async => kept[noteId] = secret;

  @override
  Future<void> delete(String noteId) async => kept.remove(noteId);
}

class _Device implements DeviceAuth {
  @override
  Future<bool> available() async => true;

  @override
  Future<bool> authenticate(String reason) async => true;
}

class _FakeSecureStorage implements FlutterSecureStorage {
  final Map<String, String> data = {};
  bool throwOnRead = false;
  bool throwOnWrite = false;
  bool throwOnDelete = false;
  int readCalls = 0;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    readCalls++;
    if (throwOnRead) throw StateError('biometric read blocked');
    return data[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (throwOnWrite) throw StateError('biometric write blocked');
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<bool> containsKey({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      data.containsKey(key);

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (throwOnDelete) throw StateError('biometric delete blocked');
    data.remove(key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late NoteFileService files;
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('argon2_lock');
    repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    files = NoteFileService(repo, supportDirectory: () async => dir);
  });

  tearDown(() => deleteTree(dir));

  Future<String> createSampleNote() async {
    final id = await repo.createNote(title: 'Private');
    final n = (await repo.loadNote(id))!;
    n.documentText = 'Argon2id protected body';
    await repo.saveNote(n);
    return id;
  }

  group('LockKdf', () {
    test('encode and tryParse round-trip PBKDF2 and Argon2id', () {
      const pbkdf2 = LockKdf.pbkdf2(250000);
      expect(pbkdf2.encode(), 'pbkdf2');
      expect(LockKdf.tryParse(null, 250000), pbkdf2);
      expect(LockKdf.tryParse('pbkdf2', 250000), pbkdf2);

      expect(LockKdf.standardArgon2id.encode(), 'argon2id:19456:2:1');
      expect(LockKdf.tryParse('argon2id:19456:2:1', 1), LockKdf.standardArgon2id);
      expect(LockKdf.tryParse('argon2id:64:1:1', 1), const LockKdf.argon2id(memoryKiB: 64, iterations: 1, parallelism: 1));
      expect(LockKdf.tryParse('argon2id:262144:20:8', 1), const LockKdf.argon2id(memoryKiB: 262144, iterations: 20, parallelism: 8));
    });

    test('tryParse rejects malformed or out-of-bounds DoS parameters', () {
      // PBKDF2 bounds
      expect(LockKdf.tryParse(null, 0), isNull);
      expect(LockKdf.tryParse('pbkdf2', 0), isNull);
      expect(LockKdf.tryParse('pbkdf2', 100000001), isNull);

      // Argon2id structure
      expect(LockKdf.tryParse('argon2id', 1000), isNull);
      expect(LockKdf.tryParse('argon2id:64:1', 1000), isNull);
      expect(LockKdf.tryParse('argon2id:64:1:1:1', 1000), isNull);
      expect(LockKdf.tryParse('argon2id:x:1:1', 1000), isNull);
      expect(LockKdf.tryParse('scrypt:16384:8:1', 1000), isNull);

      // Argon2id DoS / min bounds
      expect(LockKdf.tryParse('argon2id:63:1:1', 1000), isNull);
      expect(LockKdf.tryParse('argon2id:262145:1:1', 1000), isNull);
      expect(LockKdf.tryParse('argon2id:64:0:1', 1000), isNull);
      expect(LockKdf.tryParse('argon2id:64:21:1', 1000), isNull);
      expect(LockKdf.tryParse('argon2id:64:1:0', 1000), isNull);
      expect(LockKdf.tryParse('argon2id:64:1:9', 1000), isNull);
    });

    test('isWeakerThan compares PBKDF2 and Argon2id properly', () {
      const pb1k = LockKdf.pbkdf2(1000);
      const pb2k = LockKdf.pbkdf2(2000);
      const aLow = LockKdf.argon2id(memoryKiB: 64, iterations: 1, parallelism: 1);
      const aMoreMem = LockKdf.argon2id(memoryKiB: 128, iterations: 1, parallelism: 1);
      const aMoreIt = LockKdf.argon2id(memoryKiB: 64, iterations: 2, parallelism: 1);

      expect(pb1k.isWeakerThan(pb2k), isTrue);
      expect(pb2k.isWeakerThan(pb1k), isFalse);
      expect(pb1k.isWeakerThan(pb1k), isFalse);
      expect(pb2k.isWeakerThan(aLow), isTrue);
      expect(aLow.isWeakerThan(pb2k), isFalse);
      expect(aLow.isWeakerThan(aMoreMem), isTrue);
      expect(aLow.isWeakerThan(aMoreIt), isTrue);
      expect(aMoreMem.isWeakerThan(aLow), isFalse);
      expect(aLow.isWeakerThan(aLow), isFalse);
    });
  });

  group('Argon2id locking and upgrade', () {
    const lightArgon2 = LockKdf.argon2id(memoryKiB: 64, iterations: 1, parallelism: 1);

    test('locks and unlocks a note with lightweight Argon2id', () async {
      final vault = _PresenceVault();
      final locks = NoteLockService(repo, files, deviceAuth: _Device(), vault: vault, kdf: lightArgon2);
      final id = await createSampleNote();

      await locks.lockEncrypted(id, 'correct horse');
      expect(locks.isOpen(id), isFalse);
      final row = (await repo.locks.lockRow(id))!;
      expect(row.kdf, 'argon2id:64:1:1');
      expect(row.iterations, 1);
      expect((await repo.loadNote(id))!.documentText, '');

      expect(await locks.unlock(id, 'wrong'), isFalse);
      expect(await locks.unlock(id, 'correct horse'), isTrue);
      expect(locks.isOpen(id), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'Argon2id protected body');
    });

    test('a lock with the baseline parameters opens and is raised, keeping its data key; a wrong secret raises nothing', () async {
      final vault = _PresenceVault();
      final before = NoteLockService(repo, files, deviceAuth: _Device(), vault: vault, kdf: LockKdf.standardArgon2id);
      final id = await createSampleNote();
      await before.lockEncrypted(id, 'correct horse', allowDevice: true);
      final kept = vault.kept[id];

      final now = NoteLockService(repo, files, deviceAuth: _Device(), vault: vault);
      expect(await now.unlock(id, 'wrong horse'), isFalse);
      expect((await repo.locks.lockRow(id))!.kdf, 'argon2id:19456:2:1');
      expect(await now.unlock(id, 'correct horse'), isTrue);
      expect((await repo.locks.lockRow(id))!.kdf, 'argon2id:47104:2:1');
      expect('${NoteLockService.keyPrefix}${base64.encode(now.debugKeyFor(id)!)}', kept);
      await now.seal(id);
      final sealed = SealedLock.decode(SealedLock.encode((await repo.locks.lockRow(id))!))!;
      expect(sealed.kdf, 'argon2id:47104:2:1');
      expect(await now.unlock(id, 'correct horse'), isTrue);
    });

    test('a browser stays at the baseline and lowers no stronger lock', () {
      expect(LockKdf.forNewLocks(web: true), LockKdf.standardArgon2id);
      expect(LockKdf.forNewLocks(web: false), LockKdf.strongArgon2id);
      expect(LockKdf.strongArgon2id.isWeakerThan(LockKdf.forNewLocks(web: true)), isFalse);
      // (and within what 0.3.x reads)
      expect(LockKdf.tryParse(LockKdf.strongArgon2id.encode(), 2), LockKdf.strongArgon2id);
    });

    test('transparently upgrades legacy PBKDF2 lock to Argon2id on unlock', () async {
      final vault = _PresenceVault();
      final legacyService = NoteLockService(repo, files, deviceAuth: _Device(), vault: vault, iterations: 1000);
      final id = await createSampleNote();
      await legacyService.lockEncrypted(id, 'legacy secret');

      // Force legacy schema representation (kdf: null, iterations: 1000).
      final initial = (await repo.locks.lockRow(id))!;
      await repo.locks.putLock(
        id,
        LockRow(
          mode: initial.mode,
          salt: initial.salt,
          iterations: 1000,
          nonce: initial.nonce,
          data: initial.data,
          open: false,
          wrappedKey: initial.wrappedKey,
          kdf: null,
        ),
      );
      expect((await repo.locks.lockRow(id))!.kdf, isNull);

      final argonService = NoteLockService(repo, files, deviceAuth: _Device(), vault: vault, kdf: lightArgon2);
      expect(await argonService.unlock(id, 'legacy secret'), isTrue);
      final upgraded = (await repo.locks.lockRow(id))!;
      expect(upgraded.kdf, 'argon2id:64:1:1');
      expect(upgraded.iterations, 1);
      expect(upgraded.salt, isNot(initial.salt));
      expect((await repo.loadNote(id))!.documentText, 'Argon2id protected body');

      // Subsequent seal & unlock uses Argon2id parameters cleanly.
      await argonService.seal(id);
      expect((await repo.loadNote(id))!.documentText, '');
      expect(await argonService.unlock(id, 'legacy secret'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'Argon2id protected body');
    });
  });

  group('SealedLock versioning', () {
    LockRow makeLock({
      required int iterations,
      String? kdf,
      int aadVersion = 0,
      String? aadNoteId,
      int? aadOriginVersion,
    }) =>
        LockRow(
          mode: 2,
          salt: Uint8List.fromList(List.filled(16, 7)),
          iterations: iterations,
          nonce: Uint8List.fromList(List.filled(12, 3)),
          data: Uint8List.fromList(List.filled(32, 9)),
          wrappedKey: Uint8List.fromList(List.filled(60, 5)),
          kdf: kdf,
          aadVersion: aadVersion,
          aadNoteId: aadNoteId,
          aadOriginVersion: aadOriginVersion,
        );

    test('round-trips v1 (PBKDF2), v2 (Argon2id), and v3 (AAD-bound)', () {
      final v1Legacy = makeLock(iterations: 1000, kdf: null);
      final v1Encoded = SealedLock.encode(v1Legacy);
      expect(v1Encoded[7], SealedLock.version);
      final v1Decoded = SealedLock.decode(v1Encoded)!;
      expect(v1Decoded.iterations, 1000);
      expect(v1Decoded.kdf, isNull);
      expect(v1Decoded.aadVersion, 0);
      expect(v1Decoded.aadNoteId, isNull);
      expect(v1Decoded.aadOriginVersion, isNull);

      final v1Explicit = makeLock(iterations: 250000, kdf: 'pbkdf2');
      final v1ExpEncoded = SealedLock.encode(v1Explicit);
      expect(v1ExpEncoded[7], SealedLock.version);
      expect(SealedLock.decode(v1ExpEncoded)!.kdf, 'pbkdf2');

      final v2Lock = makeLock(iterations: 2, kdf: 'argon2id:19456:2:1');
      final v2Encoded = SealedLock.encode(v2Lock);
      expect(v2Encoded[7], SealedLock.versionArgon2);
      final v2Decoded = SealedLock.decode(v2Encoded)!;
      expect(v2Decoded.iterations, 2);
      expect(v2Decoded.kdf, 'argon2id:19456:2:1');
      expect(v2Decoded.aadVersion, 0);

      final v3Pbkdf2 = makeLock(iterations: 250000, kdf: 'pbkdf2', aadVersion: 1);
      final v3Pbkdf2Encoded = SealedLock.encode(v3Pbkdf2);
      expect(v3Pbkdf2Encoded[7], SealedLock.versionAad);
      final v3Pbkdf2Decoded = SealedLock.decode(v3Pbkdf2Encoded)!;
      expect(v3Pbkdf2Decoded.iterations, 250000);
      expect(v3Pbkdf2Decoded.kdf, 'pbkdf2');
      expect(v3Pbkdf2Decoded.aadVersion, 1);
      expect(v3Pbkdf2Decoded.aadNoteId, isNull);
      expect(v3Pbkdf2Decoded.aadOriginVersion, isNull);

      final v3Argon2 = makeLock(iterations: 2, kdf: 'argon2id:19456:2:1', aadVersion: 1);
      final v3Argon2Encoded = SealedLock.encode(v3Argon2);
      expect(v3Argon2Encoded[7], SealedLock.versionAad);
      final v3Argon2Decoded = SealedLock.decode(v3Argon2Encoded)!;
      expect(v3Argon2Decoded.iterations, 2);
      expect(v3Argon2Decoded.kdf, 'argon2id:19456:2:1');
      expect(v3Argon2Decoded.aadVersion, 1);

      final v3Origin = makeLock(
        iterations: 2,
        kdf: 'argon2id:19456:2:1',
        aadVersion: 1,
        aadNoteId: 'origin-note-1',
        aadOriginVersion: 42000,
      );
      final v3OriginEncoded = SealedLock.encode(v3Origin);
      expect(v3OriginEncoded[7], SealedLock.versionAad);
      final v3OriginDecoded = SealedLock.decode(v3OriginEncoded)!;
      expect(v3OriginDecoded.aadVersion, 1);
      expect(v3OriginDecoded.aadNoteId, 'origin-note-1');
      expect(v3OriginDecoded.aadOriginVersion, 42000);
    });

    test('rejects invalid v1/v2/v3 fields and unknown v4 version', () {
      Uint8List raw(int ver, Map<String, Object?> extra) => Uint8List.fromList([
            ...ascii.encode('UNILOCK'),
            ver,
            ...utf8.encode(jsonEncode({
              'mode': 2,
              'salt': base64.encode(Uint8List(16)),
              'it': 2,
              'nonce': base64.encode(Uint8List(12)),
              'data': base64.encode(Uint8List(32)),
              'key': base64.encode(Uint8List(60)),
              ...extra,
            })),
          ]);

      expect(SealedLock.decode(raw(2, {})), isNull);
      expect(SealedLock.decode(raw(2, {'kdf': null})), isNull);
      expect(SealedLock.decode(raw(2, {'kdf': 'pbkdf2'})), isNull);
      expect(SealedLock.decode(raw(2, {'kdf': 123})), isNull);
      expect(SealedLock.decode(raw(2, {'kdf': 'argon2id:999999:2:1'})), isNull);
      expect(SealedLock.decode(raw(2, {'kdf': 'argon2id:64:0:1'})), isNull);
      expect(SealedLock.decode(raw(2, {'kdf': 'argon2id:64:2:9'})), isNull);
      expect(SealedLock.decode(raw(1, {'kdf': 42})), isNull);
      expect(SealedLock.decode(raw(1, {'kdf': 'argon2id:999999:2:1'})), isNull);
      // v1/v2 must reject AAD / origin fields
      expect(SealedLock.decode(raw(1, {'aad': 1})), isNull);
      expect(SealedLock.decode(raw(1, {'origin': 'n1', 'originVer': 10})), isNull);
      expect(SealedLock.decode(raw(2, {'kdf': 'argon2id:19456:2:1', 'aad': 1})), isNull);
      expect(SealedLock.decode(raw(2, {'kdf': 'argon2id:19456:2:1', 'origin': 'n1', 'originVer': 10})), isNull);
      // v3 requires aad == 1 and paired valid origin/originVer
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1'})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1', 'aad': 0})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1', 'aad': 2})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1', 'aad': '1'})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1', 'aad': 1, 'kdf_bad': true})), isNotNull);
      expect(SealedLock.decode(raw(3, {'kdf': 123, 'aad': 1})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:999999:2:1', 'aad': 1})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1', 'aad': 1, 'origin': 'n1'})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1', 'aad': 1, 'originVer': 10})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1', 'aad': 1, 'origin': '', 'originVer': 10})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1', 'aad': 1, 'origin': 123, 'originVer': 10})), isNull);
      expect(SealedLock.decode(raw(3, {'kdf': 'argon2id:19456:2:1', 'aad': 1, 'origin': 'n1', 'originVer': '10'})), isNull);
      // v4 is unknown and rejected
      expect(SealedLock.decode(raw(4, {'kdf': 'argon2id:19456:2:1', 'aad': 1})), isNull);
    });
  });

  group('PresenceCheckableVault and KeystoreVault', () {
    test('deviceUnlockAllowed uses has() rather than read() when PresenceCheckableVault is implemented', () async {
      final presenceVault = _PresenceVault();
      final svcWithPresence = NoteLockService(
        repo,
        files,
        deviceAuth: _Device(),
        vault: presenceVault,
        kdf: const LockKdf.argon2id(memoryKiB: 64, iterations: 1, parallelism: 1),
      );
      final id = await createSampleNote();
      await svcWithPresence.lockEncrypted(id, 'pw', allowDevice: true);

      expect(await svcWithPresence.deviceUnlockAllowed(id), isTrue);
      expect(presenceVault.hasCalls, 1);
      expect(presenceVault.reads, 0);

      // Legacy PassphraseVault without PresenceCheckableVault still falls back to read().
      final legacyVault = _LegacyVault()..kept[id] = 'dk1:dummy';
      final svcLegacy = NoteLockService(repo, files, deviceAuth: _Device(), vault: legacyVault, iterations: 1000);
      expect(await svcLegacy.deviceUnlockAllowed(id), isTrue);
      expect(legacyVault.reads, 1);
    });

    test('KeystoreVault checks presence without reading biometric storage and migrates legacy entries', () async {
      final storage = _FakeSecureStorage();
      final bio = _FakeSecureStorage();
      final vault = KeystoreVault(storage, bio);

      // Write goes to biometric storage + presence marker in standard storage.
      await vault.write('n1', 'dk1:abc');
      expect(bio.data['note_lock_bio_n1'], 'dk1:abc');
      expect(storage.data['note_lock_has_n1'], '1');
      expect(storage.data.containsKey('note_lock_n1'), isFalse);

      // has() must NOT touch biometric storage.
      final bioReadsBefore = bio.readCalls;
      expect(await vault.has('n1'), isTrue);
      expect(bio.readCalls, bioReadsBefore);

      // Legacy entry in standard storage is detected by has() and migrated on read().
      storage.data['note_lock_n2'] = 'dk1:legacy';
      expect(await vault.has('n2'), isTrue);
      expect(bio.readCalls, bioReadsBefore);
      expect(await vault.read('n2'), 'dk1:legacy');
      expect(bio.data['note_lock_bio_n2'], 'dk1:legacy');
      expect(storage.data['note_lock_has_n2'], '1');
      expect(storage.data.containsKey('note_lock_n2'), isFalse);

      // Delete removes from biometric and standard storage even if biometric throws.
      bio.throwOnDelete = true;
      await vault.delete('n1');
      expect(storage.data.containsKey('note_lock_has_n1'), isFalse);
      expect(storage.data.containsKey('note_lock_n1'), isFalse);
    });

    const light = LockKdf.argon2id(memoryKiB: 64, iterations: 1, parallelism: 1);

    test('a new passcode whose key the biometric storage refuses still opens with the device', () async {
      final storage = _FakeSecureStorage();
      final bio = _FakeSecureStorage();
      final locks = NoteLockService(repo, files, deviceAuth: _Device(), vault: KeystoreVault(storage, bio), kdf: light);
      final id = await createSampleNote();
      await locks.lockWithPasscode(id, '1111', allowDevice: true);

      // (the prompt was dismissed; the old entry cannot even be deleted)
      bio
        ..throwOnWrite = true
        ..throwOnDelete = true;
      expect(await locks.changeSecret(id, '2222', allowDevice: true), isTrue);
      await locks.seal(id);
      expect(await locks.unlockWithDevice(id, 'open'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'Argon2id protected body');

      // once the storage takes it, the key is there and nowhere else
      await locks.seal(id);
      bio
        ..throwOnWrite = false
        ..throwOnDelete = false;
      expect(await locks.unlockWithDevice(id, 'open'), isTrue);
      expect(storage.data.containsKey('note_lock_$id'), isFalse);
      await locks.seal(id);
      expect(await locks.unlockWithDevice(id, 'open'), isTrue);
    });

    test('a refused write takes the older key out of the biometric storage', () async {
      final storage = _FakeSecureStorage();
      final bio = _FakeSecureStorage();
      final vault = KeystoreVault(storage, bio);
      await vault.write('n', 'dk1:old');
      bio.throwOnWrite = true;
      await vault.write('n', 'dk1:new');
      expect(bio.data, isEmpty);
      expect(await vault.read('n'), 'dk1:new');
    });

    test('opening with the passcode does not read the biometric storage, which would ask for a finger', () async {
      final storage = _FakeSecureStorage();
      final bio = _FakeSecureStorage();
      final locks = NoteLockService(repo, files, deviceAuth: _Device(), vault: KeystoreVault(storage, bio), kdf: light);
      final id = await createSampleNote();
      await locks.lockWithPasscode(id, '1111', allowDevice: true);
      await locks.seal(id);
      expect(await locks.unlock(id, '1111'), isTrue);
      expect(bio.readCalls, 0);
    });

    test('a passphrase kept by an older build is replaced by the data key and never gets into the biometric storage', () async {
      final storage = _FakeSecureStorage();
      final bio = _FakeSecureStorage();
      final locks = NoteLockService(repo, files, deviceAuth: _Device(), vault: KeystoreVault(storage, bio), kdf: light);
      final id = await createSampleNote();
      await locks.lockEncrypted(id, 'old passphrase');
      storage.data['note_lock_$id'] = 'old passphrase';
      expect(await locks.unlockWithDevice(id, 'open'), isTrue);
      expect(storage.data.containsKey('note_lock_$id'), isFalse);
      expect(bio.data['note_lock_bio_$id'], startsWith(NoteLockService.keyPrefix));
    });
  });
}
