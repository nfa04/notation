import 'dart:typed_data';

/// Abstract persistence backend for the browser virtual file system.
abstract interface class WebFileBackend {
  /// Short identifier for diagnostics (`'opfs'`, `'indexeddb'`, `'memory'`, ...).
  String get backendName;

  /// Reads the file bytes at [path], or `null` if it does not exist.
  Future<Uint8List?> read(String path);

  /// How many bytes the file at [path] has, or `null` if it does not exist (the bytes are not read, where the backend can tell without).
  Future<int?> size(String path);

  /// Atomically writes [bytes] to [path], creating parent directories if needed.
  Future<void> write(String path, Uint8List bytes);

  /// Deletes the file at [path] if it exists.
  Future<void> delete(String path);

  /// Lists all stored file paths in canonical `/...` form.
  Future<List<String>> listKeys();

  /// Removes all stored files managed by this backend.
  Future<void> clearAll();
}

/// Normalizes a virtual file path to canonical `/a/b/c` form and rejects traversal (`..`) segments.
String normalizeWebStoragePath(String path) {
  final slash = path.replaceAll('\\', '/').trim();
  if (slash.isEmpty) {
    throw ArgumentError.value(path, 'path', 'Path must not be empty');
  }
  final out = <String>[];
  for (final segment in slash.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      throw ArgumentError.value(path, 'path', 'Path must not contain ".." traversal segments');
    }
    if (segment.contains('\u0000')) {
      throw ArgumentError.value(path, 'path', 'Path must not contain NUL bytes');
    }
    out.add(segment);
  }
  if (out.isEmpty) {
    throw ArgumentError.value(path, 'path', 'Path must refer to a file');
  }
  return '/${out.join('/')}';
}

/// Tracks last-synced file signatures so periodic and lifecycle flushes write only changed or deleted files.
class WebFileDirtyTracker {
  final Map<String, int> _known = <String, int>{};

  bool contains(String path) => _known.containsKey(path);

  int? signatureOf(String path) => _known[path];

  Iterable<String> get knownPaths => _known.keys;

  void markSynced(String path, int signature) {
    _known[path] = signature;
  }

  void markDeleted(String path) {
    _known.remove(path);
  }

  void clear() {
    _known.clear();
  }

  /// Computes paths added/modified and paths deleted relative to [currentSnapshot].
  ({List<String> dirty, List<String> deleted}) diff(Map<String, int> currentSnapshot) {
    final dirty = <String>[];
    for (final entry in currentSnapshot.entries) {
      if (_known[entry.key] != entry.value) {
        dirty.add(entry.key);
      }
    }
    final deleted = <String>[];
    for (final knownPath in _known.keys) {
      if (!currentSnapshot.containsKey(knownPath)) {
        deleted.add(knownPath);
      }
    }
    return (dirty: dirty, deleted: deleted);
  }
}

/// Summary returned by [MigratingWebFileStore.migrateAll].
class MigrationReport {
  final int migrated;
  final int skippedExisting;
  final int failed;

  const MigrationReport({
    required this.migrated,
    required this.skippedExisting,
    required this.failed,
  });

  bool get isClean => failed == 0;
}

/// Wraps a [primary] backend (OPFS) and a [legacy] backend (IndexedDB), performing an
/// idempotent, crash-safe one-file-at-a-time migration on first open.
///
/// For each legacy key:
/// - If [primary] already has the file with something in it, [primary] is kept untouched (never overwritten by older legacy data)
///   and the redundant legacy key is deleted. An empty file does not count: OPFS makes the file before its bytes are committed, so a
///   tab that was closed (or a disk that was full) in between leaves an empty one, and the legacy copy is then the only one there is.
/// - Otherwise bytes are copied to [primary], checked by their size, and deleted from [legacy] only after that.
///
/// What was not moved (a failed copy, or a file [stays] names) is still read from, listed in and deleted from [legacy], so nothing is
/// missing in the meantime.
class MigratingWebFileStore implements WebFileBackend {
  final WebFileBackend primary;
  final WebFileBackend legacy;

  /// Files that are not moved but stay in [legacy] until they are written anew: the weights of models, which are hundreds of MB each and
  /// would all be read into memory at the start.
  final bool Function(String path)? stays;

  const MigratingWebFileStore({
    required this.primary,
    required this.legacy,
    this.stays,
  });

  @override
  String get backendName => primary.backendName;

  /// Migrates all remaining entries from [legacy] into [primary]. Safe to re-run after an interrupted session.
  Future<MigrationReport> migrateAll() async {
    var migrated = 0;
    var skippedExisting = 0;
    var failed = 0;

    final List<String> legacyKeys;
    try {
      legacyKeys = await legacy.listKeys();
    } catch (_) {
      return const MigrationReport(migrated: 0, skippedExisting: 0, failed: 1);
    }

    for (final rawKey in legacyKeys) {
      final String key;
      try {
        key = normalizeWebStoragePath(rawKey);
      } catch (_) {
        failed++;
        continue;
      }
      try {
        final existing = await primary.size(key);
        if (existing != null && existing > 0) {
          await legacy.delete(rawKey);
          skippedExisting++;
          continue;
        }
        if (stays?.call(key) ?? false) continue;
        final bytes = await legacy.read(rawKey);
        if (bytes == null) {
          skippedExisting++;
          continue;
        }
        await primary.write(key, bytes);
        if (await primary.size(key) != bytes.length) {
          failed++;
          continue;
        }
        await legacy.delete(rawKey);
        migrated++;
      } catch (_) {
        failed++;
      }
    }

    return MigrationReport(
      migrated: migrated,
      skippedExisting: skippedExisting,
      failed: failed,
    );
  }

  @override
  Future<Uint8List?> read(String path) async {
    final bytes = await primary.read(path);
    if (bytes != null && bytes.isNotEmpty) return bytes;
    // (an empty file may be a copy that was cut off: what the legacy store has is the file)
    return await legacy.read(path) ?? bytes;
  }

  @override
  Future<int?> size(String path) async {
    final size = await primary.size(path);
    if (size != null && size > 0) return size;
    return await legacy.size(path) ?? size;
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    await primary.write(path, bytes);
    await legacy.delete(path); // (the older one must not come back)
  }

  @override
  Future<void> delete(String path) async {
    await legacy.delete(path);
    await primary.delete(path);
  }

  @override
  Future<List<String>> listKeys() async => {...await primary.listKeys(), ...await legacy.listKeys()}.toList()..sort();

  @override
  Future<void> clearAll() async {
    await primary.clearAll();
    await legacy.clearAll();
  }
}
