import 'dart:typed_data';

import 'bits.dart';

/// Where the bytes of a media file come from: read at any place, so that a big video is never held in memory as a whole.
abstract class ByteSource {
  int get length;

  /// [count] bytes from [offset] on (fewer at the end of the file).
  Future<Uint8List> read(int offset, int count);
  Future<void> close();
}

/// A [ByteSource] over bytes already in memory (the web, tests, small files).
class MemoryByteSource implements ByteSource {
  final Uint8List bytes;
  MemoryByteSource(this.bytes);

  @override
  int get length => bytes.length;

  @override
  Future<Uint8List> read(int offset, int count) async {
    if (offset >= bytes.length || offset < 0 || count <= 0) return Uint8List(0);
    final end = count > bytes.length - offset ? bytes.length : offset + count;
    return Uint8List.sublistView(bytes, offset, end);
  }

  @override
  Future<void> close() async {}
}

/// What the readers of containers and codecs read through: it never lets a size that a file declares (a box of 4 GB in a file of 100 KB)
/// turn into a read or an allocation bigger than the file, whatever the real [ByteSource] does with such a request.
class GuardedByteSource implements ByteSource {
  final ByteSource _inner;
  GuardedByteSource._(this._inner);

  /// [source] itself when it is guarded already.
  factory GuardedByteSource(ByteSource source) => source is GuardedByteSource ? source : GuardedByteSource._(source);

  @override
  int get length => _inner.length;

  @override
  Future<Uint8List> read(int offset, int count) {
    if (offset < 0 || count <= 0 || offset >= _inner.length) return Future.value(Uint8List(0));
    final left = _inner.length - offset;
    final want = count > left ? left : count;
    if (want > maxPieceBytes) return Future.error(const AudioFormatException('A part of this file is too big to be read.'));
    return _inner.read(offset, want);
  }

  @override
  Future<void> close() => _inner.close();
}
