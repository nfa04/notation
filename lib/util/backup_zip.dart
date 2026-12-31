import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Deflate, getCrc32;
import 'package:flutter/foundation.dart' show kIsWeb;

/// Where the bytes of a zip go: a file, or the sealing writer of an encrypted backup.
abstract class ZipSink {
  Future<void> write(Uint8List bytes);
}

class FileZipSink implements ZipSink {
  final IOSink _sink;

  FileZipSink(this._sink);

  @override
  Future<void> write(Uint8List bytes) async {
    _sink.add(bytes);
    // (waits until the system has taken it, so that what is written never piles up in memory)
    await _sink.flush();
  }
}

/// Writes a zip file entry by entry, straight to a [ZipSink]: only the entry that is being added is in memory (the archive package
/// packs a whole archive in memory, which a library does not fit in). Entries are deflated (or stored when that does not make them
/// smaller, or when [deflate] is false: a note file is a zip already). A zip with 65535 entries or more, or one that is 4 GiB or
/// more, gets the ZIP64 records (the offsets of the entries then are 64 bit numbers); the package's reader reads them.
class StreamingZipWriter {
  final ZipSink _out;

  /// From this offset on an entry's place is written as a ZIP64 number (a test makes it small).
  final int zip64At;

  final List<_Entry> _entries = [];
  var _offset = 0;
  var _broken = false;
  final DateTime _stamp;

  StreamingZipWriter(this._out, {this.zip64At = 0xFFFFFFFF, DateTime? now}) : _stamp = now ?? DateTime.now();

  /// The bytes written so far.
  int get length => _offset;

  int get entryCount => _entries.length;

  Future<void> add(String name, Uint8List bytes, {bool deflate = true}) async {
    // one entry is at most 4 GiB (its sizes are 32 bit numbers)
    if (bytes.length >= 0xFFFFFFFF) throw const FileSystemException('A file in the backup is 4 GB or more.');
    final nameBytes = utf8.encode(name);
    var method = 0;
    var data = bytes;
    if (deflate && bytes.length > 64) {
      // (a browser has no zlib in dart:io: the archive package's own, in Dart, there)
      final packed = kIsWeb ? Deflate(bytes, level: 6).getBytes() : Uint8List.fromList(ZLibCodec(raw: true, level: 6).encode(bytes));
      if (packed.length < bytes.length) {
        method = 8;
        data = packed;
      }
    }
    final crc = getCrc32(bytes);
    await _writeEntry(nameBytes, method, crc, data.length, bytes.length, data);
  }

  /// Adds the file [file] as a stored entry, read in pieces (twice: the first time for its CRC, which the entry's header has to say
  /// before the bytes), so that it is never whole in memory.
  Future<void> addFile(String name, File file) async {
    final size = await file.length();
    if (size >= 0xFFFFFFFF) throw const FileSystemException('A file in the backup is 4 GB or more.');
    var crc = 0;
    await for (final chunk in file.openRead()) {
      crc = getCrc32(chunk, crc);
    }
    await _writeEntry(utf8.encode(name), 0, crc, size, size, null, file: file);
  }

  /// Adds a stored entry whose bytes [write] gives, piece by piece, to the sink it is handed: nothing is made beside the zip first. The size
  /// and CRC are not known before, so they follow the bytes (flag bit 3) and stand in the directory. Returns the size. When [write] throws,
  /// the entry is not in the directory: what went out of it is skipped by every reader.
  Future<int> addStreamed(String name, Future<void> Function(ZipSink sink) write) async {
    final nameBytes = utf8.encode(name);
    final dos = _dos(_stamp);
    final at = _offset;
    await _write(_localHeader(nameBytes, 0x0808, 0, dos, 0, 0, 0));
    final body = _Body(this);
    await write(body);
    if (_broken) throw const FileSystemException('The backup could not be written.');
    if (body.size >= 0xFFFFFFFF) throw const FileSystemException('A file in the backup is 4 GB or more.');
    await _write((ByteData(16)
          ..setUint32(0, 0x08074b50, Endian.little)
          ..setUint32(4, body.crc, Endian.little)
          ..setUint32(8, body.size, Endian.little)
          ..setUint32(12, body.size, Endian.little))
        .buffer
        .asUint8List());
    _entries.add(_Entry(nameBytes, 0x0808, 0, dos, body.crc, body.size, body.size, at));
    return body.size;
  }

  /// All that goes out goes through here. A sink that failed once has lost its place: nothing is written after that.
  Future<void> _write(Uint8List bytes) async {
    if (_broken) throw const FileSystemException('The backup could not be written.');
    try {
      await _out.write(bytes);
    } catch (_) {
      _broken = true;
      rethrow;
    }
    _offset += bytes.length;
  }

  Uint8List _localHeader(List<int> nameBytes, int flags, int method, (int, int) dos, int crc, int packed, int size) {
    final header = ByteData(30 + nameBytes.length);
    header
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, flags, Endian.little)
      ..setUint16(8, method, Endian.little)
      ..setUint16(10, dos.$1, Endian.little)
      ..setUint16(12, dos.$2, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, packed, Endian.little)
      ..setUint32(22, size, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little)
      ..setUint16(28, 0, Endian.little);
    return header.buffer.asUint8List()..setAll(30, nameBytes);
  }

  /// (in two halves: a browser has no 64 bit access to bytes)
  static void _setUint64(ByteData b, int at, int value) => b
    ..setUint32(at, value % 0x100000000, Endian.little)
    ..setUint32(at + 4, value ~/ 0x100000000, Endian.little);

  Future<void> _writeEntry(List<int> nameBytes, int method, int crc, int packed, int size, Uint8List? data, {File? file}) async {
    final dos = _dos(_stamp);
    _entries.add(_Entry(nameBytes, 0x0800, method, dos, crc, packed, size, _offset)); // (0x0800: names are UTF-8)
    await _write(_localHeader(nameBytes, 0x0800, method, dos, crc, packed, size));
    var written = 0;
    if (data != null) {
      await _write(data);
      written = data.length;
    } else {
      await for (final chunk in file!.openRead()) {
        await _write(chunk is Uint8List ? chunk : Uint8List.fromList(chunk));
        written += chunk.length;
      }
      if (written != size) throw FileSystemException('The file changed while it was written into the backup.', file.path);
    }
  }

  /// Writes the directory at the end; the zip is complete after this.
  Future<void> finish() async {
    final directoryStart = _offset;
    var directorySize = 0;
    for (final e in _entries) {
      final big = e.offset >= zip64At;
      final extra = big ? 12 : 0;
      final b = ByteData(46 + e.name.length + extra);
      b
        ..setUint32(0, 0x02014b50, Endian.little)
        ..setUint16(4, big ? 45 : 20, Endian.little)
        ..setUint16(6, big ? 45 : 20, Endian.little)
        ..setUint16(8, e.flags, Endian.little)
        ..setUint16(10, e.method, Endian.little)
        ..setUint16(12, e.dos.$1, Endian.little)
        ..setUint16(14, e.dos.$2, Endian.little)
        ..setUint32(16, e.crc, Endian.little)
        ..setUint32(20, e.packed, Endian.little)
        ..setUint32(24, e.size, Endian.little)
        ..setUint16(28, e.name.length, Endian.little)
        ..setUint16(30, extra, Endian.little)
        ..setUint16(32, 0, Endian.little)
        ..setUint16(34, 0, Endian.little)
        ..setUint16(36, 0, Endian.little)
        ..setUint32(38, 0, Endian.little)
        ..setUint32(42, big ? 0xFFFFFFFF : e.offset, Endian.little);
      b.buffer.asUint8List().setAll(46, e.name);
      if (big) {
        b
          ..setUint16(46 + e.name.length, 0x0001, Endian.little)
          ..setUint16(48 + e.name.length, 8, Endian.little);
        _setUint64(b, 50 + e.name.length, e.offset);
      }
      await _write(b.buffer.asUint8List());
      directorySize += b.lengthInBytes;
    }
    final many = _entries.length >= 0xFFFF;
    final far = directoryStart >= zip64At || directoryStart >= 0xFFFFFFFF;
    if (many || far) {
      final z = ByteData(56 + 20);
      z
        ..setUint32(0, 0x06064b50, Endian.little)
        ..setUint16(12, 45, Endian.little)
        ..setUint16(14, 45, Endian.little)
        ..setUint32(16, 0, Endian.little)
        ..setUint32(20, 0, Endian.little)
        ..setUint32(56, 0x07064b50, Endian.little)
        ..setUint32(60, 0, Endian.little)
        ..setUint32(72, 1, Endian.little);
      _setUint64(z, 4, 44);
      _setUint64(z, 24, _entries.length);
      _setUint64(z, 32, _entries.length);
      _setUint64(z, 40, directorySize);
      _setUint64(z, 48, directoryStart);
      _setUint64(z, 64, directoryStart + directorySize);
      await _write(z.buffer.asUint8List());
    }
    final end = ByteData(22);
    end
      ..setUint32(0, 0x06054b50, Endian.little)
      ..setUint16(4, 0, Endian.little)
      ..setUint16(6, 0, Endian.little)
      ..setUint16(8, many ? 0xFFFF : _entries.length, Endian.little)
      ..setUint16(10, many ? 0xFFFF : _entries.length, Endian.little)
      ..setUint32(12, far || many ? 0xFFFFFFFF : directorySize, Endian.little)
      ..setUint32(16, far || many ? 0xFFFFFFFF : directoryStart, Endian.little)
      ..setUint16(20, 0, Endian.little);
    await _write(end.buffer.asUint8List());
  }

  static (int, int) _dos(DateTime t) {
    final u = t.toLocal();
    final year = (u.year - 1980).clamp(0, 127);
    return ((u.hour << 11) | (u.minute << 5) | (u.second ~/ 2), (year << 9) | (u.month << 5) | u.day);
  }
}

/// The bytes of an entry that is being streamed: counted on their way into the zip.
class _Body implements ZipSink {
  final StreamingZipWriter _zip;
  var crc = 0;
  var size = 0;

  _Body(this._zip);

  @override
  Future<void> write(Uint8List bytes) async {
    crc = getCrc32(bytes, crc);
    size += bytes.length;
    await _zip._write(bytes);
  }
}

class _Entry {
  final List<int> name;
  final int flags;
  final int method;
  final (int, int) dos;
  final int crc;
  final int packed;
  final int size;
  final int offset;

  _Entry(this.name, this.flags, this.method, this.dos, this.crc, this.packed, this.size, this.offset);
}
