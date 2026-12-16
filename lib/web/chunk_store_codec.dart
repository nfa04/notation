import 'dart:typed_data';

/// Parsed representation of an IndexedDB chunk-list marker stored at a file's primary key.
///
/// Legacy markers have the form `chunks:<count>` or `chunks:<count>:<totalBytes>` (generation `0`).
/// Versioned atomic markers have the form `chunks2:<gen>:<count>:<totalBytes>` (`gen >= 1`).
class ChunkMarker {
  final int generation;
  final int count;
  final int? totalBytes;
  final bool isLegacy;

  const ChunkMarker({
    required this.generation,
    required this.count,
    this.totalBytes,
    required this.isLegacy,
  });

  static final RegExp _digits = RegExp(r'^\d+$');

  static int? _parseInt(String raw, {int min = 0}) {
    if (!_digits.hasMatch(raw)) return null;
    final value = int.tryParse(raw);
    if (value == null || value < min) return null;
    return value;
  }

  /// Parses [raw] as a [ChunkMarker], or returns `null` if malformed.
  static ChunkMarker? tryParse(String raw) {
    final fields = raw.split(':');
    if (fields.isEmpty) return null;
    switch (fields[0]) {
      case 'chunks':
        if (fields.length != 2 && fields.length != 3) return null;
        final count = _parseInt(fields[1], min: 1);
        if (count == null) return null;
        int? totalBytes;
        if (fields.length == 3) {
          totalBytes = _parseInt(fields[2], min: 0);
          if (totalBytes == null) return null;
        }
        return ChunkMarker(
          generation: 0,
          count: count,
          totalBytes: totalBytes,
          isLegacy: true,
        );
      case 'chunks2':
        if (fields.length != 4) return null;
        final generation = _parseInt(fields[1], min: 1);
        final count = _parseInt(fields[2], min: 1);
        final totalBytes = _parseInt(fields[3], min: 0);
        if (generation == null || count == null || totalBytes == null) {
          return null;
        }
        return ChunkMarker(
          generation: generation,
          count: count,
          totalBytes: totalBytes,
          isLegacy: false,
        );
      default:
        return null;
    }
  }

  /// Parses [raw] as a [ChunkMarker], throwing [FormatException] if malformed.
  factory ChunkMarker.parse(String raw) {
    final marker = tryParse(raw);
    if (marker == null) {
      throw FormatException('Invalid chunk marker', raw);
    }
    return marker;
  }

  /// Formats this marker in the versioned `chunks2:<gen>:<count>:<totalBytes>` format.
  String format() {
    if (isLegacy || totalBytes == null) {
      throw StateError('Only versioned sized markers can be formatted as chunks2');
    }
    return 'chunks2:$generation:$count:$totalBytes';
  }

  @override
  bool operator ==(Object other) =>
      other is ChunkMarker &&
      other.generation == generation &&
      other.count == count &&
      other.totalBytes == totalBytes &&
      other.isLegacy == isLegacy;

  @override
  int get hashCode => Object.hash(generation, count, totalBytes, isLegacy);

  @override
  String toString() => isLegacy
      ? 'chunks:$count${totalBytes == null ? '' : ':$totalBytes'}'
      : 'chunks2:$generation:$count:$totalBytes';
}

/// Raw key-value storage backend used by [AtomicChunkStore].
abstract interface class ChunkStorageAdapter {
  /// Returns the stored [Uint8List], [String] marker, or `null` if absent.
  Future<Object?> getRaw(String key);

  /// Stores a raw byte payload at [key].
  Future<void> putRawBytes(String key, Uint8List bytes);

  /// Stores a marker string at [key].
  Future<void> putRawMarker(String key, String marker);

  /// Deletes the entry at [key], if present.
  Future<void> deleteRaw(String key);

  /// Deletes all entries whose key falls in `[startKey, endKey]` inclusive.
  Future<void> deleteRange(String startKey, String endKey);
}

/// Generation-staged chunk store that commits a marker only after every chunk is written,
/// leaving the previous generation intact if a write is interrupted mid-way.
class AtomicChunkStore {
  static const int defaultChunkSize = 32 * 1024 * 1024;

  final ChunkStorageAdapter _adapter;
  final int chunkSize;

  AtomicChunkStore(this._adapter, {this.chunkSize = defaultChunkSize}) {
    if (chunkSize <= 0) {
      throw ArgumentError.value(chunkSize, 'chunkSize', 'must be positive');
    }
  }

  static String _chunkKey(String path, int generation, int index, {bool isLegacy = false}) =>
      isLegacy ? '$path\u0000$index' : '$path\u0000$generation\u0000$index';

  /// Reads the file at [path], returning `null` if missing or incomplete.
  Future<Uint8List?> get(String path) async {
    final raw = await _adapter.getRaw(path);
    if (raw == null) return null;
    if (raw is Uint8List) return raw;
    if (raw is! String) return null;

    final marker = ChunkMarker.tryParse(raw);
    if (marker == null) return null;

    final total = marker.totalBytes;
    final whole = total == null ? null : Uint8List(total);
    final joined = total == null ? BytesBuilder(copy: false) : null;
    var at = 0;

    for (var i = 0; i < marker.count; i++) {
      final part = await _adapter.getRaw(
        _chunkKey(path, marker.generation, i, isLegacy: marker.isLegacy),
      );
      if (part is! Uint8List) return null;
      if (whole != null) {
        if (at + part.length > whole.length) return null;
        whole.setRange(at, at + part.length, part);
        at += part.length;
      } else {
        joined!.add(part);
      }
    }

    if (whole != null) {
      return at == whole.length ? whole : null;
    }
    return joined!.takeBytes();
  }

  /// Writes [bytes] at [path] atomically with respect to readers.
  ///
  /// For payloads exceeding [chunkSize], chunks are written under a new generation first, the
  /// marker at [path] is updated, and only then are the previous generation's chunks deleted.
  Future<void> put(String path, Uint8List bytes) async {
    final existing = await _adapter.getRaw(path);
    final previous = existing is String ? ChunkMarker.tryParse(existing) : null;
    final nextGen = previous != null ? previous.generation + 1 : 1;

    if (bytes.length <= chunkSize) {
      await _adapter.putRawBytes(path, bytes);
      if (previous != null || existing is String) {
        await _adapter.deleteRange('$path\u0000', '$path\u0001');
      }
      return;
    }

    var count = 0;
    for (var at = 0; at < bytes.length; at += chunkSize, count++) {
      final end = at + chunkSize > bytes.length ? bytes.length : at + chunkSize;
      // Copy into a tight buffer so structured cloning does not clone a larger backing buffer.
      final piece = Uint8List.fromList(Uint8List.sublistView(bytes, at, end));
      await _adapter.putRawBytes(_chunkKey(path, nextGen, count), piece);
    }

    final marker = ChunkMarker(
      generation: nextGen,
      count: count,
      totalBytes: bytes.length,
      isLegacy: false,
    ).format();
    await _adapter.putRawMarker(path, marker);

    if (previous != null) {
      for (var i = 0; i < previous.count; i++) {
        await _adapter.deleteRaw(
          _chunkKey(path, previous.generation, i, isLegacy: previous.isLegacy),
        );
      }
    }
  }

  /// Deletes the entry at [path] and all associated chunk keys.
  Future<void> delete(String path) async {
    await _adapter.deleteRaw(path);
    await _adapter.deleteRange('$path\u0000', '$path\u0001');
  }
}
