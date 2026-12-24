import 'dart:typed_data';

import 'package:archive/archive.dart';

/// A zip that is bigger than the limits it was read with.
class ArchiveTooBigException implements Exception {
  final String message;
  const ArchiveTooBigException(this.message);

  @override
  String toString() => message;
}

class _CountingOutputStream extends OutputStream {
  final int maxEntryBytes;
  final int maxRemainingBytes;
  int _length = 0;

  _CountingOutputStream({required this.maxEntryBytes, required this.maxRemainingBytes})
      : super(byteOrder: ByteOrder.littleEndian);

  @override
  int get length => _length;

  @override
  void clear() => _length = 0;

  @override
  void flush() {}

  void _add(int n) {
    if (n < 0) throw const FormatException('Invalid negative byte length.');
    _length += n;
    if (_length > maxEntryBytes) throw const ArchiveTooBigException('A file in the archive is too big.');
    if (_length > maxRemainingBytes) throw const ArchiveTooBigException('The archive is too big.');
  }

  @override
  void writeByte(int value) => _add(1);

  @override
  void writeBytes(List<int> bytes, {int? length}) => _add(length ?? bytes.length);

  @override
  void writeStream(InputStream stream) => _add(stream.length);

  @override
  Uint8List subset(int start, [int? end]) => Uint8List(0);
}

/// Default maximum uncompressed size of a single file inside a ZIP archive (128 MiB).
const int defaultMaxZipEntryBytes = 128 << 20;

/// Default maximum total uncompressed size across all files in a ZIP archive (256 MiB).
const int defaultMaxZipTotalBytes = 256 << 20;

/// Reads the directory of a zip (what each file says it is) and verifies actual decompressed byte lengths, refusing one that has
/// too many files, a file that unpacks to more than [maxEntryBytes], files that together unpack to more than [maxTotalBytes], or
/// a file whose declared size does not match its actual decompressed byte length.
///
/// Throws [ArchiveTooBigException] or [FormatException]; whatever else is wrong with the bytes is thrown as the archive package throws it.
Archive decodeZipLimited(
  List<int> bytes, {
  int maxEntries = 10000,
  int maxEntryBytes = defaultMaxZipEntryBytes,
  int maxTotalBytes = defaultMaxZipTotalBytes,
  bool strict = false,
}) {
  final archive = ZipDecoder().decodeBytes(bytes);
  if (archive.files.length > maxEntries) throw const ArchiveTooBigException('The archive has too many files.');
  var declaredTotal = 0;
  for (final f in archive.files) {
    if (!f.isFile) continue;
    if (f.size < 0 || f.size > maxEntryBytes) throw const ArchiveTooBigException('A file in the archive is too big.');
    declaredTotal += f.size;
    if (declaredTotal > maxTotalBytes) throw const ArchiveTooBigException('The archive is too big.');
  }
  var actualTotal = 0;
  for (final f in archive.files) {
    if (!f.isFile) continue;
    final counter = _CountingOutputStream(
      maxEntryBytes: maxEntryBytes,
      maxRemainingBytes: maxTotalBytes - actualTotal,
    );
    f.writeContent(counter, freeMemory: true);
    if (counter.length != f.size) {
      throw const FormatException('A file in the archive does not match its declared size.');
    }
    actualTotal += counter.length;
  }
  if (strict) _requireConsistent(bytes);
  return archive;
}

/// For zips whose content is going to be run (extensions): the file names of the zip's directory and of the headers in front of
/// each file must be the same, no name may be there twice, and every file must match its checksum. The decoder goes by the
/// headers in front of the files and drops a second file of the same name, so without this a zip could show a reviewer one file
/// and give the app another. Throws a [FormatException].
void _requireConsistent(List<int> bytes) {
  final directory = ZipDirectory()..read(InputMemoryStream(bytes));
  final seen = <String>{};
  for (final h in directory.fileHeaders) {
    final f = h.file;
    if (f == null || f.filename != h.filename) throw const FormatException('A file name in the zip differs from its directory entry.');
    if (!seen.add(h.filename.toLowerCase())) throw const FormatException('The zip has the same file name twice.');
    if (!h.filename.endsWith('/') && !f.verifyCrc32()) throw const FormatException('A file in the zip does not match its checksum.');
  }
}
