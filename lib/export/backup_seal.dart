import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError;

import 'package:notation_content/collab/secure_box.dart' show SecureBox;
import '../core/lock_crypto.dart';

/// Why a backup could not be made or read.
enum BackupProblem {
  /// The file is sealed and no passphrase was given.
  needsPassphrase,

  /// The passphrase does not open the file (or its first part was changed).
  wrongPassphrase,

  /// The file is cut short, has parts in the wrong order, or was changed.
  damaged,

  /// It is not a backup of this app, or one that a newer version made.
  unsupported,

  /// Restoring into an empty library was asked for, and there are notes.
  libraryNotEmpty,

  /// The person stopped it.
  cancelled,
}

class BackupException implements Exception {
  final BackupProblem problem;
  final String message;

  const BackupException(this.problem, this.message);

  @override
  String toString() => message;
}

/// A backup file that is sealed with a passphrase: the zip, cut into pieces of [chunkSize] bytes, each sealed on its own with
/// XChaCha20-Poly1305 ([SecureBox]) under a key that Argon2id makes of the passphrase (the code of the note locks). So a file is read
/// and written piece by piece (a library is far bigger than memory may be), and still a cut-off, a swapped or a changed piece is found out:
///
///     header   8 bytes "NTNBKUP1", 1 byte key function, 4 bytes cost, 16 bytes salt, 4 bytes piece size
///     piece    4 bytes (length of the sealed piece, the top bit says: this is the last one), then the sealed piece
///
/// Key function 2 is Argon2id, its cost: 1 byte lanes, 1 byte passes, 2 bytes memory in MiB. Key function 1 is PBKDF2-HMAC-SHA256, its
/// cost: the number of rounds. Backups were made with it before; they must open for ever, new ones are not made with it.
///
/// Each piece is authenticated together with the header, its number and whether it is the last one (the additional data), so a piece
/// moved to another place does not open, and a file whose last piece was cut off ends without the one that says it is the last.
class BackupSeal {
  static const magic = 'NTNBKUP1';
  static const _headerLength = 8 + 1 + 4 + 16 + 4;
  static const _lastFlag = 0x80000000;
  static const _pbkdf2 = 1, _argon2id = 2;

  /// What the key of a new backup is made with: 64 MiB, 3 passes, the cost of the sign-in to a Notation server. That is more than a note
  /// lock takes: a backup is made to be kept elsewhere, where somebody can try passphrases for as long as they like, and it is opened rarely.
  static const standardKdf = LockKdf.argon2id(memoryKiB: 64 * 1024, iterations: 3, parallelism: 1);

  /// The size of a piece before it is sealed.
  static const defaultChunk = 1 << 20;

  /// Whether the first bytes of a file are those of a sealed backup.
  static bool isSealed(List<int> start) {
    if (start.length < magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (start[i] != magic.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// The key function and its cost, as they stand in the header (5 bytes).
  static Uint8List _encodeKdf(LockKdf kdf) {
    final out = Uint8List(5);
    final view = ByteData.sublistView(out);
    // (what does not fit the header, or would be refused on opening, must not be written: the backup could never be opened)
    if (kdf.memoryKiB % 1024 != 0 || !_sane(kdf)) throw ArgumentError.value(kdf, 'kdf');
    if (!kdf.isArgon2id) {
      out[0] = _pbkdf2;
      view.setUint32(1, kdf.iterations);
      return out;
    }
    out[0] = _argon2id;
    out[1] = kdf.parallelism;
    out[2] = kdf.iterations;
    view.setUint16(3, kdf.memoryKiB ~/ 1024);
    return out;
  }

  static LockKdf _decodeKdf(Uint8List header) {
    final view = ByteData.sublistView(header);
    final kdf = switch (header[8]) {
      _pbkdf2 => LockKdf.pbkdf2(view.getUint32(9)),
      _argon2id => LockKdf.argon2id(parallelism: header[9], iterations: header[10], memoryKiB: view.getUint16(11) * 1024),
      _ => throw const BackupException(BackupProblem.unsupported, 'This backup was sealed in a way this version does not know.'),
    };
    // (a header that was changed to ask for hours of work, or for all the memory, is refused before any of it is done)
    if (!_sane(kdf)) throw const BackupException(BackupProblem.damaged, 'The backup is damaged.');
    return kdf;
  }

  static bool _sane(LockKdf k) => k.isArgon2id
      ? k.memoryKiB >= 1024 && k.memoryKiB <= 256 * 1024 && k.iterations >= 1 && k.iterations <= 20 && k.parallelism >= 1 && k.parallelism <= 8
      : k.iterations >= 1 && k.iterations <= 10000000;

  static Uint8List _aad(Uint8List header, int counter, bool last) {
    final b = BytesBuilder(copy: false)
      ..add(header)
      // (the counter as 64 bits, in two halves: a browser has no 64 bit access to bytes)
      ..add((ByteData(8)
            ..setUint32(0, counter ~/ 0x100000000)
            ..setUint32(4, counter % 0x100000000))
          .buffer
          .asUint8List())
      ..addByte(last ? 1 : 0);
    return b.toBytes();
  }

  /// A writer that seals what is written to it and puts it in [file].
  static Future<SealedWriter> create(File file, String passphrase, {LockKdf kdf = standardKdf, int chunk = defaultChunk}) async {
    final salt = randomBytes(16);
    final header = Uint8List(_headerLength);
    final view = ByteData.sublistView(header);
    header.setAll(0, magic.codeUnits);
    header.setAll(8, _encodeKdf(kdf));
    header.setAll(13, salt);
    view.setUint32(29, chunk);
    final key = await deriveKeyWithKdf(passphrase, salt, kdf);
    // ignore: close_sinks
    final sink = file.openWrite();
    sink.add(header);
    return SealedWriter._(sink, SecureBox(key), header, chunk);
  }

  /// Opens the sealed file [source] into the plain file [target], checking every piece. Throws a [BackupException] (wrong passphrase,
  /// damaged) and leaves nothing at [target] then.
  static Future<void> open(File source, File target, String passphrase) async {
    final reader = await source.open();
    IOSink? out;
    try {
      final length = await reader.length();
      final header = await reader.read(_headerLength);
      if (header.length < _headerLength || !isSealed(header)) throw const BackupException(BackupProblem.unsupported, 'This is not a backup of the notes.');
      final kdf = _decodeKdf(header);
      final view = ByteData.sublistView(header);
      final chunk = view.getUint32(29);
      // (a header that was changed to ask for a huge piece is refused)
      if (chunk < 1 || chunk > 64 << 20) throw const BackupException(BackupProblem.damaged, 'The backup is damaged.');
      final key = await deriveKeyWithKdf(passphrase, Uint8List.sublistView(header, 13, 29), kdf);
      final box = SecureBox(key);
      out = target.openWrite();
      var counter = 0;
      var position = _headerLength;
      while (true) {
        final lengthBytes = await reader.read(4);
        if (lengthBytes.length < 4) throw BackupException(BackupProblem.damaged, 'The backup was cut short.');
        final field = ByteData.sublistView(Uint8List.fromList(lengthBytes)).getUint32(0);
        final last = field & _lastFlag != 0;
        final size = field & ~_lastFlag;
        position += 4;
        if (size < 24 + 16 || size > chunk + 24 + 16 || position + size > length) throw const BackupException(BackupProblem.damaged, 'The backup was cut short or is damaged.');
        final sealed = Uint8List.fromList(await reader.read(size));
        position += size;
        if (sealed.length < size) throw const BackupException(BackupProblem.damaged, 'The backup was cut short.');
        final Uint8List plain;
        try {
          plain = await box.open(sealed, aad: _aad(header, counter, last));
        } on SecretBoxAuthenticationError {
          throw counter == 0
              ? const BackupException(BackupProblem.wrongPassphrase, 'The passphrase is wrong, or the backup is damaged.')
              : const BackupException(BackupProblem.damaged, 'The backup is damaged (a part was changed, moved or lost).');
        }
        out.add(plain);
        counter++;
        if (last) {
          if (position != length) throw const BackupException(BackupProblem.damaged, 'The backup has something after its end.');
          break;
        }
      }
      await out.close();
      out = null;
    } catch (_) {
      try {
        await out?.close();
      } catch (_) {}
      try {
        if (await target.exists()) await target.delete();
      } catch (_) {}
      rethrow;
    } finally {
      await reader.close();
    }
  }
}

/// See [BackupSeal.create]: [write] what there is to write, then [close] (the last piece is written there, so a file that was not
/// closed does not open).
class SealedWriter {
  final IOSink _sink;
  final SecureBox _box;
  final Uint8List _header;
  final int _chunk;
  final BytesBuilder _pending = BytesBuilder(copy: false);
  var _counter = 0;

  SealedWriter._(this._sink, this._box, this._header, this._chunk);

  Future<void> write(Uint8List bytes) async {
    var from = 0;
    while (bytes.length - from > 0) {
      final room = _chunk - _pending.length;
      final take = room < bytes.length - from ? room : bytes.length - from;
      _pending.add(Uint8List.sublistView(bytes, from, from + take));
      from += take;
      if (_pending.length == _chunk) {
        // (a full piece is not known to be the last until something more comes: it is held back by one piece, see [close])
        await _flushFull();
      }
    }
  }

  Uint8List? _held;

  Future<void> _flushFull() async {
    final piece = _pending.takeBytes();
    final held = _held;
    _held = piece;
    if (held != null) await _put(held, last: false);
  }

  Future<void> _put(Uint8List plain, {required bool last}) async {
    final sealed = await _box.seal(plain, aad: BackupSeal._aad(_header, _counter++, last));
    final field = sealed.length | (last ? BackupSeal._lastFlag : 0);
    _sink.add((ByteData(4)..setUint32(0, field)).buffer.asUint8List());
    _sink.add(sealed);
    await _sink.flush();
  }

  Future<void> close() async {
    // the last piece: what is left, or (when the end fell on a piece) the piece held back
    final rest = _pending.takeBytes();
    final held = _held;
    _held = null;
    if (held != null && rest.isEmpty) {
      await _put(held, last: true);
    } else {
      if (held != null) await _put(held, last: false);
      await _put(rest, last: true);
    }
    await _sink.close();
  }

  /// Gives up: what was written is left to the caller to delete.
  Future<void> abort() async {
    try {
      await _sink.close();
    } catch (_) {}
  }
}
