import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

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
      final packed = Uint8List.fromList(ZLibCodec(raw: true, level: 6).encode(bytes));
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

  Future<void> _writeEntry(List<int> nameBytes, int method, int crc, int packed, int size, Uint8List? data, {File? file}) async {
    final dos = _dos(_stamp);
    final header = ByteData(30 + nameBytes.length);
    header
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x0800, Endian.little) // names are UTF-8
      ..setUint16(8, method, Endian.little)
      ..setUint16(10, dos.$1, Endian.little)
      ..setUint16(12, dos.$2, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, packed, Endian.little)
      ..setUint32(22, size, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little)
      ..setUint16(28, 0, Endian.little);
    header.buffer.asUint8List().setAll(30, nameBytes);
    _entries.add(_Entry(nameBytes, method, dos, crc, packed, size, _offset));
    await _out.write(header.buffer.asUint8List());
    var written = 0;
    if (data != null) {
      await _out.write(data);
      written = data.length;
    } else {
      await for (final chunk in file!.openRead()) {
        await _out.write(chunk is Uint8List ? chunk : Uint8List.fromList(chunk));
        written += chunk.length;
      }
      if (written != size) throw FileSystemException('The file changed while it was written into the backup.', file.path);
    }
    _offset += header.lengthInBytes + written;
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
        ..setUint16(8, 0x0800, Endian.little)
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
          ..setUint16(48 + e.name.length, 8, Endian.little)
          ..setUint64(50 + e.name.length, e.offset, Endian.little);
      }
      await _out.write(b.buffer.asUint8List());
      directorySize += b.lengthInBytes;
    }
    _offset += directorySize;
    final many = _entries.length >= 0xFFFF;
    final far = directoryStart >= zip64At || directoryStart >= 0xFFFFFFFF;
    if (many || far) {
      final z = ByteData(56 + 20);
      z
        ..setUint32(0, 0x06064b50, Endian.little)
        ..setUint64(4, 44, Endian.little)
        ..setUint16(12, 45, Endian.little)
        ..setUint16(14, 45, Endian.little)
        ..setUint32(16, 0, Endian.little)
        ..setUint32(20, 0, Endian.little)
        ..setUint64(24, _entries.length, Endian.little)
        ..setUint64(32, _entries.length, Endian.little)
        ..setUint64(40, directorySize, Endian.little)
        ..setUint64(48, directoryStart, Endian.little)
        ..setUint32(56, 0x07064b50, Endian.little)
        ..setUint32(60, 0, Endian.little)
        ..setUint64(64, directoryStart + directorySize, Endian.little)
        ..setUint32(72, 1, Endian.little);
      await _out.write(z.buffer.asUint8List());
      _offset += z.lengthInBytes;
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
    await _out.write(end.buffer.asUint8List());
    _offset += 22;
  }

  static (int, int) _dos(DateTime t) {
    final u = t.toLocal();
    final year = (u.year - 1980).clamp(0, 127);
    return ((u.hour << 11) | (u.minute << 5) | (u.second ~/ 2), (year << 9) | (u.month << 5) | u.day);
  }
}

class _Entry {
  final List<int> name;
  final int method;
  final (int, int) dos;
  final int crc;
  final int packed;
  final int size;
  final int offset;

  _Entry(this.name, this.method, this.dos, this.crc, this.packed, this.size, this.offset);
}
