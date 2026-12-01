import 'dart:convert';
import 'dart:typed_data';

import '../data/lock_repository.dart' show LockRow;

/// What travels of a locked note between the devices of a profile: its lock row, as it is in the database, and never the note in plain.
/// The note is in [LockRow.data], encrypted under the note's data key, which is in [LockRow.wrappedKey] wrapped under the secret; so a
/// device that gets this learns nothing it could read without the secret, and one that knows the secret can open the note.
///
/// The bytes are the word `UNILOCK`, one byte for the version of this format (1), and then JSON with base64 for the binary fields.
/// A locked note that has no data key (a lock made by a build before data keys) is not sealed in this sense and is never sent.
class SealedLock {
  static const _magic = 'UNILOCK';
  static const version = 1;

  /// Whether a lock can be sent: it has a data key and a current encrypted copy.
  static bool sendable(LockRow? lock) => lock != null && lock.wrappedKey != null && lock.data != null && lock.nonce != null && (lock.mode == 1 || lock.mode == 2);

  static Uint8List encode(LockRow lock) => Uint8List.fromList([
        ...ascii.encode(_magic),
        version,
        ...utf8.encode(jsonEncode({
          'mode': lock.mode,
          'salt': base64.encode(lock.salt),
          'it': lock.iterations,
          'nonce': base64.encode(lock.nonce!),
          'data': base64.encode(lock.data!),
          'key': base64.encode(lock.wrappedKey!),
        })),
      ]);

  /// The lock [bytes] hold (always closed: what is open is decided on each device), or null if they are not a sealed lock of a version
  /// this build knows, or are not sane. What comes from another device is not trusted.
  static LockRow? decode(Uint8List bytes) {
    final head = _magic.length;
    if (bytes.length <= head + 1 || ascii.decode(bytes.sublist(0, head), allowInvalid: true) != _magic || bytes[head] != version) return null;
    try {
      final j = jsonDecode(utf8.decode(bytes.sublist(head + 1))) as Map;
      final mode = j['mode'], it = j['it'];
      if (mode is! int || (mode != 1 && mode != 2) || it is! int || it < 1 || it > 100000000) return null;
      final salt = base64.decode(j['salt'] as String), nonce = base64.decode(j['nonce'] as String);
      final data = base64.decode(j['data'] as String), key = base64.decode(j['key'] as String);
      if (salt.length < 8 || salt.length > 64 || nonce.length != 12 || data.length < 16 || key.length < 12 + 16 + 32) return null;
      return LockRow(mode: mode, salt: Uint8List.fromList(salt), iterations: it, nonce: Uint8List.fromList(nonce), data: Uint8List.fromList(data), wrappedKey: Uint8List.fromList(key));
    } catch (_) {
      return null;
    }
  }
}
