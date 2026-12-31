import 'dart:convert';
import 'dart:typed_data';

import '../data/lock_repository.dart' show LockRow;
import '../lock/lock_crypto.dart' show LockKdf;

/// What travels of a locked note between the devices of a profile: its lock row, as it is in the database, and never the note in plain.
/// The note is in [LockRow.data], encrypted under the note's data key, which is in [LockRow.wrappedKey] wrapped under the secret; so a
/// device that gets this learns nothing it could read without the secret, and one that knows the secret can open the note.
///
/// The bytes are the word `UNILOCK`, one byte for the version of this format (1 for PBKDF2, 2 for Argon2id, 3 for strict AAD-bound locks), and then JSON with base64 for the binary fields.
/// A locked note that has no data key (a lock made by a build before data keys) is not sealed in this sense and is never sent.
class SealedLock {
  static const _magic = 'UNILOCK';
  static const version = 1;
  static const versionArgon2 = 2;
  static const versionAad = 3;

  /// The newest format this build writes (see [LockRow.writtenAad]): a device that reads it reads the locks made here.
  static const writtenVersion = LockRow.writtenAad >= 1 ? versionAad : versionArgon2;

  /// Whether a lock can be sent: it has a data key and a current encrypted copy.
  static bool sendable(LockRow? lock) => lock != null && lock.wrappedKey != null && lock.data != null && lock.nonce != null && (lock.mode == 1 || lock.mode == 2);

  static Uint8List encode(LockRow lock) {
    final ver = lock.aadVersion >= 1
        ? versionAad
        : (lock.kdf != null && lock.kdf!.startsWith('argon2id:'))
            ? versionArgon2
            : version;
    return Uint8List.fromList([
      ...ascii.encode(_magic),
      ver,
      ...utf8.encode(jsonEncode({
        'mode': lock.mode,
        'salt': base64.encode(lock.salt),
        'it': lock.iterations,
        'nonce': base64.encode(lock.nonce!),
        'data': base64.encode(lock.data!),
        'key': base64.encode(lock.wrappedKey!),
        if (lock.kdf != null) 'kdf': lock.kdf,
        if (ver == versionAad) 'aad': lock.aadVersion,
        if (ver == versionAad && lock.aadNoteId != null && lock.aadOriginVersion != null) ...{
          'origin': lock.aadNoteId,
          'originVer': lock.aadOriginVersion,
        },
      })),
    ]);
  }

  /// The lock [bytes] hold (always closed: what is open is decided on each device), or null if they are not a sealed lock of a version
  /// this build knows, or are not sane. What comes from another device is not trusted.
  static LockRow? decode(Uint8List bytes) {
    final head = _magic.length;
    if (bytes.length <= head + 1 || ascii.decode(bytes.sublist(0, head), allowInvalid: true) != _magic) return null;
    final ver = bytes[head];
    if (ver != version && ver != versionArgon2 && ver != versionAad) return null;
    try {
      final j = jsonDecode(utf8.decode(bytes.sublist(head + 1))) as Map;
      final mode = j['mode'], it = j['it'];
      if (mode is! int || (mode != 1 && mode != 2) || it is! int || it < 1 || it > 100000000) return null;
      if (j.containsKey('kdf') && j['kdf'] != null && j['kdf'] is! String) return null;
      final kdf = j['kdf'] as String?;
      if (LockKdf.tryParse(kdf, it) == null) return null;
      if (ver == versionArgon2 && (kdf == null || !kdf.startsWith('argon2id:'))) return null;
      var aadVersion = 0;
      String? origin;
      int? originVer;
      if (ver == versionAad) {
        final aad = j['aad'];
        if (aad is! int || aad != 1) return null;
        aadVersion = aad;
        final hasOrigin = j.containsKey('origin');
        final hasOriginVer = j.containsKey('originVer');
        if (hasOrigin != hasOriginVer) return null;
        if (hasOrigin) {
          final o = j['origin'], ov = j['originVer'];
          if (o is! String || o.isEmpty || ov is! int) return null;
          origin = o;
          originVer = ov;
        }
      } else {
        if (j.containsKey('aad') || j.containsKey('origin') || j.containsKey('originVer')) return null;
      }
      final salt = base64.decode(j['salt'] as String), nonce = base64.decode(j['nonce'] as String);
      final data = base64.decode(j['data'] as String), key = base64.decode(j['key'] as String);
      if (salt.length < 8 || salt.length > 64 || nonce.length != 12 || data.length < 16 || key.length < 12 + 16 + 32) return null;
      return LockRow(
        mode: mode,
        salt: Uint8List.fromList(salt),
        iterations: it,
        nonce: Uint8List.fromList(nonce),
        data: Uint8List.fromList(data),
        wrappedKey: Uint8List.fromList(key),
        kdf: kdf,
        aadVersion: aadVersion,
        aadNoteId: origin,
        aadOriginVersion: originVer,
      );
    } catch (_) {
      return null;
    }
  }
}
