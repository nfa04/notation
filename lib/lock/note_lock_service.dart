import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path/path.dart' as p;

import 'package:notation_content/data/note_file.dart';
import '../data/note_file_service.dart';
import '../data/lock_repository.dart' show LockRepository, LockRow;
import '../data/note_repository.dart';
import '../data/open_notes_copy.dart';
import '../core/lock_crypto.dart';
import '../data/app_secure_storage.dart';

/// How a note is locked.
enum LockMode {
  none,

  /// A short passcode to open it, and it is kept out of sight (no title shown in the lists, not searched, no preview). It is
  /// encrypted exactly like an [encrypted] note; a short passcode is only easier to guess.
  passcode,

  /// Its content (and title) is encrypted under a passphrase and is not in the database until it is opened, and put away again
  /// when it is closed. Forgetting the passphrase loses the note.
  encrypted;

  static LockMode of(int i) => i >= 0 && i < values.length ? values[i] : none;
}

/// Taking a lock off was refused: it would delete the items [ids], made from several notes, that only this note's block holds while
/// another of their notes is locked.
class HeldItemsException implements Exception {
  final Set<String> ids;
  const HeldItemsException(this.ids);
  @override
  String toString() => 'HeldItemsException: ${ids.length} items would be deleted';
}

/// The device's own way to unlock: fingerprint, face or the screen lock. [available] says whether there is one.
abstract class DeviceAuth {
  Future<bool> available();
  Future<bool> authenticate(String reason);
}

/// [DeviceAuth] with the system dialog (fingerprint, face, device PIN) of Android, iOS, macOS and Windows.
class LocalDeviceAuth implements DeviceAuth {
  final LocalAuthentication _auth = LocalAuthentication();

  @override
  Future<bool> available() async {
    try {
      if (kIsWeb || !(Platform.isAndroid || Platform.isIOS || Platform.isMacOS || Platform.isWindows)) return false;
      return await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> authenticate(String reason) async {
    try {
      return await _auth.authenticate(localizedReason: reason);
    } catch (_) {
      return false;
    }
  }
}

/// Where what lets the device open a note is kept (the platform keystore): the note's data key, with the prefix
/// [NoteLockService.keyPrefix]. Builds before data keys kept the passphrase here; such an entry is replaced by the data key the next
/// time the note is opened.
abstract class PassphraseVault {
  Future<String?> read(String noteId);
  Future<void> write(String noteId, String secret);
  Future<void> delete(String noteId);
}

/// Optional companion interface for [PassphraseVault] implementations that can check whether a key exists without triggering
/// a hardware biometric prompt.
abstract interface class PresenceCheckableVault {
  Future<bool> has(String noteId);

  /// What is kept for the note where reading it asks for nothing; null: nothing, or it is where the system asks for a finger or a face.
  /// Only a data key is ever kept there, so a passphrase of an older build is always found by this.
  Future<String?> readUnprompted(String noteId);
}

/// [PassphraseVault] in the secure storage of the system (Keystore, Keychain), so the device can unlock a note without asking.
class KeystoreVault implements PassphraseVault, PresenceCheckableVault {
  final FlutterSecureStorage _storage;
  final FlutterSecureStorage _biometric;
  const KeystoreVault([this._storage = appSecureStorage, this._biometric = biometricSecureStorage]);

  String _key(String id) => 'note_lock_$id';
  String _bioKey(String id) => 'note_lock_bio_$id';
  String _presenceKey(String id) => 'note_lock_has_$id';

  @override
  Future<bool> has(String noteId) async {
    if (await _storage.read(key: _presenceKey(noteId)) == '1') return true;
    return _storage.containsKey(key: _key(noteId));
  }

  @override
  Future<String?> readUnprompted(String noteId) => _storage.read(key: _key(noteId));

  /// Whether [read] for [noteId] triggers a hardware biometric/user-presence prompt itself.
  /// Only Android and iOS configure [biometricSecureStorage] with per-operation user-presence enforcement,
  /// and legacy fallback entries live in standard [_storage] which never prompts.
  Future<bool> readPromptsUser(String noteId) async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return false;
    if (await _storage.containsKey(key: _key(noteId))) return false;
    return await _storage.read(key: _presenceKey(noteId)) == '1';
  }

  @override
  Future<String?> read(String noteId) async {
    // (an entry here is the newer one: it is only made when the other place refused, and taken away once that has the key)
    final legacy = await _storage.read(key: _key(noteId));
    if (legacy == null) {
      try {
        return await _biometric.read(key: _bioKey(noteId));
      } catch (_) {
        return null; // (the person said no, or the system lost the entry)
      }
    }
    // (a passphrase stays until opening the note with it puts the data key in its place)
    if (legacy.startsWith(NoteLockService.keyPrefix)) {
      try {
        await _biometric.write(key: _bioKey(noteId), value: legacy);
        await _storage.write(key: _presenceKey(noteId), value: '1');
        await _storage.delete(key: _key(noteId));
      } catch (_) {}
    }
    return legacy;
  }

  @override
  Future<void> write(String noteId, String secret) async {
    var bioWritten = false;
    try {
      await _biometric.write(key: _bioKey(noteId), value: secret);
      bioWritten = true;
    } catch (_) {
      await _storage.write(key: _key(noteId), value: secret);
      // (what is there is an older key, which opens nothing any more)
      try {
        await _biometric.delete(key: _bioKey(noteId));
      } catch (_) {}
    }
    if (bioWritten) {
      await _storage.delete(key: _key(noteId));
    }
    await _storage.write(key: _presenceKey(noteId), value: '1');
  }

  @override
  Future<void> delete(String noteId) async {
    try {
      await _biometric.delete(key: _bioKey(noteId));
    } catch (_) {}
    await _storage.delete(key: _key(noteId));
    await _storage.delete(key: _presenceKey(noteId));
  }
}

/// Locks notes, opens them and puts them away again.
///
/// A note is [locked] in one of two ways ([LockMode]), and both encrypt it the same way. Each locked note has a random 256-bit data
/// key that encrypts it (AES-256-GCM). The secret (passcode or passphrase) is stretched into a key (PBKDF2-HMAC-SHA256) that only
/// wraps the data key (AES-256-GCM again; the row's `wrapped_key` is 12 bytes of nonce, then the wrapped key with its tag). A wrong
/// secret is found out by the wrap not opening, and a new secret makes a new data key. "Unlock with the device" keeps the data key
/// (never the secret) in the keystore.
///
/// Opening one ([unlock]) makes it readable until it is put away ([seal]): when the person leaves it, the app goes out of sight or
/// closes. While it is open it is in the database in plain, like any note, but every save of it writes the encrypted copy again, so
/// that the copy is current whenever the app stops; [startup] takes what an earlier run left in plain out of the database.
class NoteLockService extends ChangeNotifier {
  /// What the data key in the keystore starts with (an entry without it is a passphrase kept by an older build).
  static const keyPrefix = 'dk1:';

  final NoteRepository repository;
  final NoteFileService files;
  final DeviceAuth deviceAuth;
  final PassphraseVault vault;

  /// Told when an encrypted note is put away (its earlier versions in the history are removed, for one).
  final Future<void> Function(String noteId)? onSealed;

  /// Key derivation configuration for newly created or strengthened locks.
  final LockKdf _kdf;

  /// The [LockRow.aadVersion] new and strengthened locks get ([LockRow.writtenAad]; tests of the newer kind give another).
  final int _writtenAad;

  /// Wrong secrets in a row for each note, and when the next try is allowed: each one after the third doubles the wait (up to 15 minutes).
  /// Kept in the settings too (on this device only, they do not sync), so that closing the app does not start the count again; this
  /// map is what is read, and [startup] and each try load what was kept.
  final Map<String, ({int failures, DateTime until})> _guesses = {};
  final Set<String> _guessesRead = {};
  final DateTime Function() _clock;

  static const _guessKey = 'lock_guess:';

  /// How long until [noteId] may be tried again (zero when it may). Knows what [startup] or an earlier try loaded.
  Duration waitFor(String noteId) {
    final g = _guesses[noteId];
    if (g == null) return Duration.zero;
    final left = g.until.difference(_clock());
    return left.isNegative ? Duration.zero : left;
  }

  Future<void> _loadGuess(String noteId) async {
    if (!_guessesRead.add(noteId)) return;
    try {
      final g = _decodeGuess(await repository.settings.get('$_guessKey$noteId'));
      if (g != null) _guesses.putIfAbsent(noteId, () => g);
    } catch (e) {
      debugPrint('NoteLockService._loadGuess($noteId) failed: $e');
    }
  }

  static ({int failures, DateTime until})? _decodeGuess(String? v) {
    final parts = v?.split(',');
    if (parts == null || parts.length != 2) return null;
    final n = int.tryParse(parts[0]), at = int.tryParse(parts[1]);
    return n == null || at == null ? null : (failures: n, until: DateTime.fromMillisecondsSinceEpoch(at));
  }

  Future<void> _failed(String noteId) async {
    final n = (_guesses[noteId]?.failures ?? 0) + 1;
    final seconds = n <= 3 ? 0 : (1 << (n - 3).clamp(1, 10)).clamp(2, 900); // (the shift is capped: it would wrap to 0)
    final until = _clock().add(Duration(seconds: seconds));
    _guesses[noteId] = (failures: n, until: until);
    try {
      await repository.settings.set('$_guessKey$noteId', '$n,${until.millisecondsSinceEpoch}');
    } catch (e) {
      // (the count still holds for this run)
      debugPrint('NoteLockService._failed($noteId) failed: $e');
    }
  }

  Future<void> _cleared(String noteId) async {
    if (_guesses.remove(noteId) == null) return;
    try {
      await repository.settings.remove('$_guessKey$noteId');
    } catch (e) {
      debugPrint('NoteLockService._cleared($noteId) failed: $e');
    }
  }

  /// The names of the person's other devices that may run a version of the app that cannot read a lock made here (set where the sync is made).
  List<String> Function() devicesWithoutLocks = () => const [];

  /// The data key of each locked note that is open, kept in memory only.
  final Map<String, Uint8List> _keys = {};

  /// Zeroes and removes any cached data key for [noteId].
  void _dropKey(String noteId) {
    final old = _keys.remove(noteId);
    if (old != null) old.fillRange(0, old.length, 0);
  }

  /// Stores [key] for [noteId], zeroing any previously cached distinct buffer.
  void _setKey(String noteId, Uint8List key) {
    final old = _keys[noteId];
    if (old != null && !identical(old, key)) old.fillRange(0, old.length, 0);
    _keys[noteId] = key;
  }

  /// Zeroes all cached data keys in memory and cancels pending refresh timers.
  void clearKeys() {
    for (final timer in _refreshTimers.values) {
      timer.cancel();
    }
    _refreshTimers.clear();
    _refreshedAt.clear();
    for (final key in _keys.values) {
      key.fillRange(0, key.length, 0);
    }
    _keys.clear();
    _held.clear();
  }

  @override
  void dispose() {
    clearKeys();
    super.dispose();
  }

  /// Exposes the live key buffer for [noteId] in tests so zeroing can be verified directly.
  @visibleForTesting
  Uint8List? debugKeyFor(String noteId) => _keys[noteId];

  /// Work on one note that must not overlap (a save writing the encrypted copy, putting the note away).
  final Map<String, Future<void>> _chain = {};
  final Map<String, Future<void>> _queuedRefresh = {};

  NoteLockService(this.repository, this.files, {DeviceAuth? deviceAuth, PassphraseVault? vault, this.onSealed, int? iterations, LockKdf? kdf, int writtenAad = LockRow.writtenAad, DateTime Function()? clock, this.refreshEvery = const Duration(seconds: 20)})
      : _kdf = kdf ?? (iterations != null ? LockKdf.pbkdf2(iterations) : LockKdf.forNewLocks(web: kIsWeb)),
        _writtenAad = writtenAad,
        _clock = clock ?? DateTime.now,
        deviceAuth = deviceAuth ?? LocalDeviceAuth(),
        vault = vault ?? const KeystoreVault() {
    repository.locks.afterSave = _refresh;
    repository.locks.flushSealed = _flushOne;
    repository.locks.sealNow = _sealNow;
  }

  /// To be run once when the app starts, before any note is opened: notes that were open when the app stopped have their content
  /// taken out of the database (their encrypted copy is current, so nothing is lost; the files of their pictures and PDFs are zeroed and
  /// deleted), and the waits after wrong secrets are read. A lock made before data keys that was left open is not touched: its copy
  /// may be older than what is in the database, so that is put away when the note is opened with its secret.
  Future<void> startup() async {
    try {
      await OpenNotesCopy.sweep(await files.supportDirectory());
    } catch (e) {
      debugPrint('NoteLockService.startup failed deleting a copy that was left: $e');
    }
    final gone = await repository.locks.purgeLeftOpen(extraPurge: onSealed);
    for (final e in gone.entries) {
      await wipePurged(repository, files, e.value);
    }
    try {
      await repository.locks.hidden.startup();
    } catch (e) {
      debugPrint('NoteLockService.startup failed putting away what was left of locked notes: $e');
    }
    try {
      await repository.locks.finishCheckpoint();
    } catch (e) {
      debugPrint('NoteLockService.startup failed cutting off the log: $e');
    }
    try {
      final rows = await repository.settings.under(_guessKey);
      for (final e in rows.entries) {
        final id = e.key.substring(_guessKey.length);
        final g = _decodeGuess(e.value.value);
        if (g != null) _guesses.putIfAbsent(id, () => g);
        _guessesRead.add(id);
      }
    } catch (e) {
      debugPrint('NoteLockService.startup failed reading lock guesses: $e');
    }
  }

  /// Overwrites a file with zeros and deletes it. Flash storage gives no guarantee that the blocks overwritten are the ones that held
  /// the file (it remaps writes), so this only makes the content harder to get back, as `secure_delete` does for the database.
  static Future<void> wipeFile(String path) => LockRepository.wipeFile(path);

  /// Wipes the files returned by [LockRepository.purgeContent], resolving `image:<file>` targets to `<support>/images/<basename>` and
  /// sparing any file that another note in the database still references.
  static Future<void> wipePurged(NoteRepository repository, NoteFileService files, List<String> gone) async {
    if (gone.isEmpty) return;
    String? imagesDir;
    for (final raw in gone) {
      final path = raw.startsWith('image:')
          ? p.join(imagesDir ??= p.join((await files.supportDirectory()).path, 'images'), p.basename(raw.substring(6)))
          : raw;
      if (await repository.fileInUse(path)) continue;
      await LockRepository.wipeFile(path);
    }
  }

  /// The sync replaced the lock of [noteId] (or took it off): what this device kept to open the old one is dropped.
  Future<void> lockReplacedBySync(String noteId) async {
    await vault.delete(noteId);
    await _cleared(noteId);
    _dropKey(noteId);
    _forgetRefresh(noteId);
    repository.locks.unlocked.remove(noteId);
    notifyListeners();
  }

  /// What is being done with the lock of [noteId], which completes without an error when it is through; null when it is nothing. Who
  /// leaves a note waits for it before asking [isOpen]: a lock may just be being set.
  Future<void>? underWay(String noteId) => _chain[noteId];

  Future<T> _serial<T>(String noteId, Future<T> Function() work) {
    final previous = _chain[noteId] ?? Future<void>.value();
    final result = previous.then((_) => work());
    final mine = result.then((_) {}, onError: (_) {});
    _chain[noteId] = mine;
    mine.whenComplete(() {
      if (identical(_chain[noteId], mine)) _chain.remove(noteId);
    });
    return result;
  }

  /// How often the encrypted copy of an open note is written again at most: that is a whole note (PDFs and pictures too) read, encrypted
  /// and written, too much to do at each save on a slow device. A save inside the window is covered by one refresh at its end. So an
  /// app that stops without warning (a crash, the battery) loses up to this long of the edits of an open locked note, never more and
  /// never the whole note. Going out of sight, closing or putting the note away writes it at once ([flushAll], [seal]).
  final Duration refreshEvery;
  final Map<String, DateTime> _refreshedAt = {};
  final Map<String, Timer> _refreshTimers = {};

  /// Set while the app is out of sight: nothing is held back then (it may be stopped at any moment).
  bool _outOfSight = false;

  /// Called after each save of an open note: writes its encrypted copy again now, or at the end of the window since the last time.
  Future<void> _refresh(String noteId) {
    if (!_keys.containsKey(noteId)) return Future<void>.value();
    final last = _refreshedAt[noteId];
    final wait = last == null || _outOfSight ? Duration.zero : refreshEvery - _clock().difference(last);
    if (wait <= Duration.zero) return _refreshNow(noteId);
    _refreshTimers[noteId] ??= Timer(wait, () => _refreshNow(noteId));
    return Future<void>.value();
  }

  /// Has the encrypted copy of [noteId] as current as its last save (for the sync, which sends the copy with the note's version).
  Future<void> _flushOne(String noteId) async {
    if (!_keys.containsKey(noteId)) return;
    if (_refreshTimers.containsKey(noteId)) {
      await _refreshNow(noteId);
    } else {
      await (_queuedRefresh[noteId] ?? Future<void>.value());
    }
  }

  /// Writes what is waiting for the end of its window now, for every open note. [outOfSight] (the app left the screen) also lets later
  /// saves through at once, until [resumed].
  Future<void> flushAll({bool outOfSight = true}) async {
    if (outOfSight) _outOfSight = true;
    for (final id in _refreshTimers.keys.toList()) {
      await _refreshNow(id);
    }
  }

  /// The app is in front again: refreshes are spaced as usual.
  void resumed() => _outOfSight = false;

  Future<void> _refreshNow(String noteId) {
    _refreshTimers.remove(noteId)?.cancel();
    final queued = _queuedRefresh[noteId];
    if (queued != null) return queued; // (the one waiting reads the note when it runs, so it covers this save too)
    _refreshedAt[noteId] = _clock();
    final f = _serial(noteId, () async {
      _queuedRefresh.remove(noteId);
      await _writeCopy(noteId);
    });
    _queuedRefresh[noteId] = f;
    return f;
  }

  /// Writes the encrypted copy of an open note; says whether it could, and whether the study content in it is other than before.
  Future<({bool written, bool study})> _writeCopy(String noteId) async {
    const not = (written: false, study: false);
    final key = _keys[noteId];
    if (key == null || !repository.locks.unlocked.contains(noteId)) return not;
    try {
      final lock = await repository.locks.lockRow(noteId);
      if (lock == null) return not;
      final aadId = lock.aadNoteId ?? noteId;
      final packed = await _pack(noteId);
      if (packed == null) return not;
      // (a big note is encrypted on another isolate by [encrypt] itself)
      final sealed = await encrypt(key, packed.bytes, aad: lock.aadVersion >= 1 ? lockAad('payload', aadId) : const []);
      if (!identical(_keys[noteId], key)) return not; // (put away or given a new key meanwhile)
      await repository.locks.putSealed(noteId, sealed.nonce, sealed.data);
      return (written: true, study: await repository.locks.study.record(noteId, packed.study));
    } catch (e) {
      debugPrint('The encrypted copy of a locked note could not be written: $e');
      return not;
    }
  }

  /// See [LockRepository.sealNow].
  Future<bool> _sealNow(String noteId) => _serial(noteId, () async {
        final done = await _writeCopy(noteId);
        // (as when it is put away: new cards or quizzes count as an edit, so that the other devices take the new block)
        if (done.study) await repository.locks.touch(noteId);
        return done.written;
      });

  void _forgetRefresh(String noteId) {
    _refreshTimers.remove(noteId)?.cancel();
    _refreshedAt.remove(noteId);
  }

  /// The note as the encrypted block keeps it, with the flashcards and quizzes made from it ([LockedStudy.record] them once the block is
  /// written); null: there is no such note.
  Future<({Uint8List bytes, Map<String, Object?> study})?> _pack(String noteId) async {
    final study = await repository.locks.study.collect(noteId);
    await repository.locks.study.keepHeld(study, _held[noteId] ?? const {});
    final bytes = await files.exportBytes(noteId, locked: true, study: study);
    return bytes == null ? null : (bytes: bytes, study: study);
  }

  Future<LockMode> modeOf(String noteId) async => LockMode.of(await repository.locks.lockModeOf(noteId));

  /// Whether the note can be read now (it is not locked, or it is open).
  bool isOpen(String noteId) => repository.locks.unlocked.contains(noteId);

  Future<bool> deviceCanUnlock() => deviceAuth.available();

  /// Whether the device may unlock this note (the person allowed it when locking).
  Future<bool> deviceUnlockAllowed(String noteId) async {
    if (vault case final PresenceCheckableVault v) return v.has(noteId);
    return await vault.read(noteId) != null;
  }

  // ---- keys

  /// Versioned AES-GCM associated data binding a ciphertext to its purpose (`'wrap'` or `'payload'`) and [noteId].
  ///
  /// Locks with `aadVersion >= 1` (SealedLock v3) strictly encrypt and decrypt with this AAD and never fall back to empty AAD.
  /// Locks with `aadVersion == 0` try this AAD first on decrypt and fall back to empty AAD; they are made again as strict ones on unlock
  /// once those are written ([LockRow.writtenAad]).
  static Uint8List lockAad(String purpose, String noteId) => Uint8List.fromList(utf8.encode('notation-lock-v2:$purpose:$noteId'));

  static String _vaultValue(Uint8List dataKey) => '$keyPrefix${base64.encode(dataKey)}';

  /// The data key [wrapped] holds, opened with the key a secret makes; null if that key is wrong.
  /// Strictly requires note-bound AAD when [aadVersion] >= 1; for legacy [aadVersion] == 0 tries AAD first then empty AAD.
  static Future<Uint8List?> _unwrap(Uint8List kek, Uint8List wrapped, {required String aadId, required int aadVersion}) async {
    if (wrapped.length < 12 + 16) return null;
    final nonce = Uint8List.sublistView(wrapped, 0, 12);
    final data = Uint8List.sublistView(wrapped, 12);
    if (aadVersion >= 1) return decrypt(kek, nonce, data, aad: lockAad('wrap', aadId));
    return await decrypt(kek, nonce, data, aad: lockAad('wrap', aadId)) ?? await decrypt(kek, nonce, data);
  }

  /// Decrypts a note payload.
  /// Strictly requires note-bound AAD when [aadVersion] >= 1; for legacy [aadVersion] == 0 tries AAD first then empty AAD.
  static Future<Uint8List?> _decryptPayload(Uint8List dataKey, Uint8List nonce, Uint8List data, {required String aadId, required int aadVersion}) async {
    if (aadVersion >= 1) return decrypt(dataKey, nonce, data, aad: lockAad('payload', aadId));
    return await decrypt(dataKey, nonce, data, aad: lockAad('payload', aadId)) ?? await decrypt(dataKey, nonce, data);
  }

  static Future<Uint8List> _wrap(Uint8List kek, Uint8List dataKey, {required String aadId, required int aadVersion}) async {
    final w = await encrypt(kek, dataKey, aad: aadVersion >= 1 ? lockAad('wrap', aadId) : const []);
    return Uint8List.fromList([...w.nonce, ...w.data]);
  }

  /// A lock of [mode] holding [bytes] under a new data key, which is wrapped under [secret] (with a new salt); gives the row and the key.
  Future<(LockRow, Uint8List)> _newLock(String noteId, int mode, String secret, Uint8List bytes, {required bool open}) async {
    final salt = randomBytes(16);
    final kek = await deriveKeyWithKdf(secret, salt, _kdf);
    try {
      final dataKey = randomBytes(32);
      final wrapped = await _wrap(kek, dataKey, aadId: noteId, aadVersion: _writtenAad);
      final sealed = await encrypt(dataKey, bytes, aad: _writtenAad >= 1 ? lockAad('payload', noteId) : const []);
      return (
        LockRow(
          mode: mode,
          salt: salt,
          iterations: _kdf.iterations,
          nonce: sealed.nonce,
          data: sealed.data,
          open: open,
          wrappedKey: wrapped,
          kdf: _kdf.encode(),
          aadVersion: _writtenAad,
        ),
        dataKey,
      );
    } finally {
      kek.fillRange(0, kek.length, 0);
    }
  }

  // ---- locking

  /// Locks [noteId] with a passcode: the note is encrypted like an encrypted one, but stays open (readable) until it is put away. With
  /// [allowDevice] the device's fingerprint or face can open it too.
  Future<void> lockWithPasscode(String noteId, String passcode, {bool allowDevice = false}) => _serial(noteId, () => _lock(noteId, 1, passcode, allowDevice));

  /// Locks [noteId] and encrypts it under [passphrase]. The note is put away at once (so it should not be open in an editor
  /// that saves it again): its content is only in the encrypted block afterwards.
  Future<void> lockEncrypted(String noteId, String passphrase, {bool allowDevice = false}) async {
    await _serial(noteId, () => _lock(noteId, 2, passphrase, allowDevice));
    await seal(noteId);
  }

  Future<void> _lock(String noteId, int mode, String secret, bool allowDevice) async {
    final packed = await _pack(noteId);
    if (packed == null) throw StateError('There is no such note.');
    final (row, dataKey) = await _newLock(noteId, mode, secret, packed.bytes, open: true);
    await repository.locks.putLock(noteId, row);
    // the note is open now: the person has just set the lock
    _setKey(noteId, dataKey);
    repository.locks.unlocked.add(noteId);
    await repository.locks.study.record(noteId, packed.study);
    await repository.locks.touch(noteId); // (a new version: the other devices of the profile take the lock)
    if (allowDevice) await vault.write(noteId, _vaultValue(dataKey));
    notifyListeners();
  }

  /// Turns the open passcode note [noteId] into an encrypted one under [passphrase] (a new data key too). The passcode's copy in the
  /// keystore is dropped first (it must not open the note). Like [lockEncrypted] it puts the note away.
  Future<void> upgradeToEncrypted(String noteId, String passphrase, {bool allowDevice = false}) async {
    if (!repository.locks.unlocked.contains(noteId) || await modeOf(noteId) != LockMode.passcode) throw StateError('Only an open passcode note can be encrypted.');
    await vault.delete(noteId);
    await lockEncrypted(noteId, passphrase, allowDevice: allowDevice);
  }

  // ---- opening

  /// Opens [noteId] with [secret] (the passcode or the passphrase). False if it is wrong.
  Future<bool> unlock(String noteId, String secret) async {
    await _loadGuess(noteId);
    if (waitFor(noteId) > Duration.zero) return false;
    final ok = await _unlock(noteId, secret);
    if (ok) {
      await _cleared(noteId);
    } else {
      await _failed(noteId);
    }
    return ok;
  }

  Future<bool> _unlock(String noteId, String secret) async {
    final lock = await repository.locks.lockRow(noteId);
    if (lock == null) return true;
    Uint8List dataKey;
    final wrapped = lock.wrappedKey;
    if (wrapped != null) {
      final aadId = lock.aadNoteId ?? noteId;
      final rowKdf = LockKdf.parse(lock.kdf, lock.iterations);
      final kek = await deriveKeyWithKdf(secret, lock.salt, rowKdf);
      final Uint8List? key;
      try {
        key = await _unwrap(kek, wrapped, aadId: aadId, aadVersion: lock.aadVersion);
      } finally {
        kek.fillRange(0, kek.length, 0);
      }
      if (key == null) return false;
      dataKey = key;
      if (!await _open(noteId, lock, dataKey)) {
        dataKey.fillRange(0, dataKey.length, 0);
        return false;
      }
      await _strengthen(noteId, secret, dataKey);
    } else if (lock.mode == 1 && lock.data == null) {
      // a passcode note of an earlier build: its content is in the database as it is, and only the passcode was checked
      final check = await passcodeVerifier(secret, lock.salt, lock.iterations);
      if (lock.verifier == null || !sameBytes(check, lock.verifier!)) return false;
      final packed = await _pack(noteId);
      if (packed == null) return false;
      final (row, key) = await _newLock(noteId, 1, secret, packed.bytes, open: true);
      await repository.locks.putLock(noteId, row);
      await repository.locks.study.record(noteId, packed.study);
      dataKey = key;
    } else {
      // an encrypted note of an earlier build: its block is encrypted under the key the passphrase makes
      final old = await deriveKey(secret, lock.salt, lock.iterations);
      final Uint8List? clear;
      try {
        clear = lock.nonce == null || lock.data == null ? null : await decrypt(old, lock.nonce!, lock.data!);
      } finally {
        old.fillRange(0, old.length, 0);
      }
      if (clear == null) return false;
      // (a note left open then has newer content in the database than the block)
      final packed = lock.open ? await _pack(noteId) : null;
      final (row, key) = await _newLock(noteId, lock.mode, secret, packed?.bytes ?? clear, open: true);
      await repository.locks.putLock(noteId, row);
      if (packed != null) await repository.locks.study.record(noteId, packed.study);
      if (!lock.open) await files.restoreInto(noteId, clear);
      dataKey = key;
    }
    await _forgetPassphraseInVault(noteId, dataKey);
    _setKey(noteId, dataKey);
    repository.locks.unlocked.add(noteId);
    await _putBackHeld();
    notifyListeners();
    return true;
  }

  /// Opens a note that has a data key: the block must read with [dataKey], and the note is back in the database.
  Future<bool> _open(String noteId, LockRow lock, Uint8List dataKey) async {
    final aadId = lock.aadNoteId ?? noteId;
    final clear = lock.nonce == null || lock.data == null ? null : await _decryptPayload(dataKey, lock.nonce!, lock.data!, aadId: aadId, aadVersion: lock.aadVersion);
    if (clear == null) return false;
    if (!lock.open) {
      // marked open first: if the app stops half way, the start finds a note marked open and takes what is there out again
      await repository.locks.putLock(noteId, lock.copyWith(open: true));
      // (nothing is written down yet of a block that came from another device: without it, putting the note away would take all of it for
      // new, and count as an edit)
      await repository.locks.study.record(noteId, decodeNoteFile(clear).study);
      await files.restoreInto(noteId, clear);
    }
    await _noteHeld(noteId, clear);
    return true;
  }

  /// What the block of an open note holds of items made from several notes and may not be in the database yet, because another of their
  /// notes is put away (note -> group -> rows). It is read from the block each time the note is opened, and written into the block again
  /// with every new one.
  final _held = <String, Map<String, List<Object?>>>{};

  Future<void> _noteHeld(String noteId, Uint8List clear) async {
    final held = await repository.locks.study.heldBack(decodeNoteFile(clear).study);
    if (held.isEmpty) {
      _held.remove(noteId);
    } else {
      _held[noteId] = held;
    }
  }

  /// A note was just opened: what the other open notes hold back may be able to come back now.
  Future<void> _putBackHeld() async {
    for (final MapEntry(key: id, value: held) in Map.of(_held).entries) {
      if (repository.locks.unlocked.contains(id)) await repository.locks.study.putBack(held);
    }
    await repository.locks.hidden.restoreStudy();
    // (now, not when a conversation is next looked at: by then a note may be gone, and what it hid would stay hidden)
    await repository.locks.hidden.sweepChats();
    repository.locks.hidden.announce();
  }

  /// A lock made with a weaker KDF, or bound to its note less than new locks are ([_writtenAad]), keeps its data key and wraps it again
  /// under the target KDF (and a new salt), encrypting the payload again when the binding changes (also that of a conflict copy, from
  /// its `aadNoteId` to its own id). A lock is never bound less than it was. If anything goes wrong the old lock stays in place.
  Future<void> _strengthen(String noteId, String secret, Uint8List dataKey) async {
    try {
      final lock = await repository.locks.lockRow(noteId);
      if (lock == null) return;
      final currentKdf = LockKdf.parse(lock.kdf, lock.iterations);
      final weakKdf = currentKdf.isWeakerThan(_kdf);
      final targetAad = math.max(lock.aadVersion, _writtenAad);
      final needsAadUpgrade = lock.aadVersion < targetAad || lock.aadNoteId != null;
      if (!weakKdf && !needsAadUpgrade) return;
      final targetKdf = weakKdf ? _kdf : currentKdf;
      final salt = randomBytes(16);
      final kek = await deriveKeyWithKdf(secret, salt, targetKdf);
      final Uint8List wrapped;
      try {
        wrapped = await _wrap(kek, dataKey, aadId: noteId, aadVersion: targetAad);
      } finally {
        kek.fillRange(0, kek.length, 0);
      }
      var nonce = lock.nonce;
      var data = lock.data;
      if (needsAadUpgrade) {
        final oldAadId = lock.aadNoteId ?? noteId;
        final clear = nonce == null || data == null
            ? null
            : await _decryptPayload(dataKey, nonce, data, aadId: oldAadId, aadVersion: lock.aadVersion);
        if (clear == null) return;
        final sealed = await encrypt(dataKey, clear, aad: targetAad >= 1 ? lockAad('payload', noteId) : const []);
        nonce = sealed.nonce;
        data = sealed.data;
      }
      await repository.locks.putLock(
        noteId,
        LockRow(
          mode: lock.mode,
          salt: salt,
          iterations: targetKdf.iterations,
          nonce: nonce,
          data: data,
          open: true,
          wrappedKey: wrapped,
          kdf: targetKdf.encode(),
          aadVersion: targetAad,
        ),
      );
    } catch (_) {
      // (tried again the next time it is opened)
    }
  }

  /// A keystore that still holds the passphrase (an older build) gets the data key instead, so that nothing there can open the note
  /// by itself again.
  Future<void> _forgetPassphraseInVault(String noteId, Uint8List dataKey) async {
    try {
      // (without the system asking for a finger or a face: the person has just typed the secret)
      final kept = await switch (vault) { final PresenceCheckableVault v => v.readUnprompted(noteId), _ => vault.read(noteId) };
      if (kept != null && !kept.startsWith(keyPrefix)) await vault.write(noteId, _vaultValue(dataKey));
    } catch (_) {
      // (tried again the next time it is opened)
    }
  }

  /// Opens the note with the device's fingerprint, face or screen lock, if that was allowed when it was locked.
  Future<bool> unlockWithDevice(String noteId, String reason) async {
    final v = vault;
    if (v case final PresenceCheckableVault p) {
      if (!await p.has(noteId)) return false;
    }
    // Only skip the explicit deviceAuth prompt when reading the entry itself triggers a hardware biometric prompt (Android/iOS KeystoreVault).
    final selfPrompting = v is KeystoreVault && await v.readPromptsUser(noteId);
    if (!selfPrompting && !await deviceAuth.authenticate(reason)) return false;
    final kept = await v.read(noteId);
    if (kept == null) return false;
    // (the device's own check stands in for the secret and is not throttled: the throttle is for guessing, which this is not)
    var ok = false;
    if (kept.startsWith(keyPrefix)) ok = await _unlockWithKey(noteId, kept.substring(keyPrefix.length));
    // an entry from an older build holds the passphrase itself (opening with it also replaces it by the data key); a passphrase that
    // happens to start like a key is tried as one too
    if (!ok) ok = await _unlock(noteId, kept);
    if (ok) await _cleared(noteId);
    return ok;
  }

  Future<bool> _unlockWithKey(String noteId, String encoded) async {
    final lock = await repository.locks.lockRow(noteId);
    if (lock == null) return true;
    if (lock.wrappedKey == null) return false;
    final Uint8List dataKey;
    try {
      dataKey = base64.decode(encoded);
    } on FormatException {
      return false;
    }
    if (dataKey.length != 32 || !await _open(noteId, lock, dataKey)) {
      dataKey.fillRange(0, dataKey.length, 0);
      return false;
    }
    _setKey(noteId, dataKey);
    repository.locks.unlocked.add(noteId);
    await _putBackHeld();
    notifyListeners();
    return true;
  }

  // ---- putting away

  /// Closes [noteId]: the note is written into its encrypted block (the editor must have saved it) and taken out of the database.
  /// Does nothing for a note that is not open.
  Future<void> seal(String noteId) => _serial(noteId, () => _seal(noteId));

  Future<void> _seal(String noteId) async {
    if (!repository.locks.unlocked.contains(noteId)) return;
    _forgetRefresh(noteId); // (the note is written out in full just below)
    final lock = await repository.locks.lockRow(noteId);
    if (lock != null) {
      final key = _keys[noteId];
      if (key == null) return; // (opened before the app stopped: it is put away when it is opened with its secret)
      final packed = await _pack(noteId);
      if (packed == null) return;
      final aadId = lock.aadNoteId ?? noteId;
      final sealed = await encrypt(key, packed.bytes, aad: lock.aadVersion >= 1 ? lockAad('payload', aadId) : const []);
      // the block is written first: only then is the plain content taken away. The note stays marked open until it is gone, so
      // that an app that stops in between takes it out at the next start.
      await repository.locks.putLock(noteId, lock.copyWith(nonce: sealed.nonce, data: sealed.data, open: true));
      // (cards or quizzes made or answered change no note: it counts as an edit, so that the other devices take the new block)
      if (await repository.locks.study.record(noteId, packed.study)) await repository.locks.touch(noteId);
      final gone = await repository.locks.purgeContent(
        noteId,
        extraPurge: onSealed == null ? null : () => onSealed!(noteId),
      );
      await repository.locks.markClosed(noteId);
      await wipePurged(repository, files, gone);
      _dropKey(noteId);
      _held.remove(noteId); // (they are in the block)
    }
    repository.locks.unlocked.remove(noteId);
    notifyListeners();
  }

  /// Puts away every note that is open.
  Future<void> sealAll() async {
    if (_chain.isNotEmpty) await Future.wait(_chain.values.toList()); // (a lock that is just being set)
    for (final id in List.of(repository.locks.unlocked)) {
      await seal(id);
    }
  }

  // ---- changing

  /// What the block of the open note [noteId] holds that cannot come out of it now: items made from several notes, another of which is
  /// locked and put away (group -> rows).
  Future<Map<String, List<Object?>>> _stillHeld(String noteId) async => repository.locks.study.heldBack({'learn': _held[noteId] ?? const <String, List<Object?>>{}});

  static Set<String> _idsOf(Map<String, List<Object?>> held) => {for (final rows in held.values) for (final r in rows) (r as Map)['id'] as String};

  /// The ids of the items that taking the lock off [noteId] would delete (see [removeLock]).
  Future<Set<String>> heldBy(String noteId) async => _idsOf(await _stillHeld(noteId));

  /// Takes the lock off [noteId], which must be open. Returns false if it is not.
  ///
  /// Where that would delete items (see [heldBy]), it throws a [HeldItemsException] and changes nothing, unless [delete] names every
  /// one of them: the person has been asked.
  Future<bool> removeLock(String noteId, {Set<String> delete = const {}}) => _serial(noteId, () async {
        if (!repository.locks.unlocked.contains(noteId)) return false;
        final gone = await _stillHeld(noteId);
        final ids = _idsOf(gone);
        if (!delete.containsAll(ids)) throw HeldItemsException(ids);
        // (what can come back does, before its block goes)
        await repository.locks.study.putBack({
          for (final MapEntry(key: grp, value: rows) in (_held[noteId] ?? const <String, List<Object?>>{}).entries) grp: [for (final r in rows) if (!ids.contains((r as Map)['id'])) r],
        });
        await repository.locks.study.discard(gone);
        _held.remove(noteId);
        await repository.locks.removeLock(noteId);
        await repository.locks.touch(noteId); // (newer than the locked version: the other devices take the plain note and drop their lock)
        await vault.delete(noteId);
        await _cleared(noteId);
        _dropKey(noteId);
        _forgetRefresh(noteId);
        repository.locks.unlocked.remove(noteId);
        notifyListeners();
        return true;
      });

  /// A new passcode or passphrase for an open note. The note gets a new data key too, so that what the keystore held of the old one
  /// opens nothing.
  Future<bool> changeSecret(String noteId, String newSecret, {bool allowDevice = false}) => _serial(noteId, () async {
        if (!repository.locks.unlocked.contains(noteId)) return false;
        final lock = await repository.locks.lockRow(noteId);
        if (lock == null) return false;
        final packed = await _pack(noteId);
        if (packed == null) return false;
        final (row, dataKey) = await _newLock(noteId, lock.mode, newSecret, packed.bytes, open: true);
        await repository.locks.putLock(noteId, row);
        await repository.locks.study.record(noteId, packed.study);
        await repository.locks.touch(noteId); // (a new data key: the other devices take the new lock)
        _setKey(noteId, dataKey);
        _forgetRefresh(noteId);
        if (allowDevice) {
          await vault.write(noteId, _vaultValue(dataKey));
        } else {
          await vault.delete(noteId);
        }
        notifyListeners();
        return true;
      });
}
