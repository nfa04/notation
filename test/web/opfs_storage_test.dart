import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/web/web_storage_backend.dart';

class _MemoryBackend implements WebFileBackend {
  @override
  final String backendName;
  final Map<String, Uint8List> data = <String, Uint8List>{};
  String? failWritePath;

  /// A failed write leaves an empty file, as OPFS does (the file is made before its bytes are committed).
  bool leavesEmpty = false;
  int bytesRead = 0;
  int writeCalls = 0;

  _MemoryBackend(this.backendName);

  @override
  Future<Uint8List?> read(String path) async {
    final normalized = normalizeWebStoragePath(path);
    final bytes = data[normalized];
    bytesRead += bytes?.length ?? 0;
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<int?> size(String path) async => data[normalizeWebStoragePath(path)]?.length;

  @override
  Future<void> write(String path, Uint8List bytes) async {
    writeCalls++;
    final normalized = normalizeWebStoragePath(path);
    if (failWritePath == normalized) {
      if (leavesEmpty) data.putIfAbsent(normalized, () => Uint8List(0));
      throw StateError('Simulated write failure on $normalized');
    }
    data[normalized] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> delete(String path) async {
    data.remove(normalizeWebStoragePath(path));
  }

  @override
  Future<List<String>> listKeys() async {
    final keys = data.keys.toList()..sort();
    return keys;
  }

  @override
  Future<void> clearAll() async {
    data.clear();
  }
}

void main() {
  group('normalizeWebStoragePath', () {
    test('normalizes slashes and relative dot segments', () {
      expect(normalizeWebStoragePath('support/notes/a.pdf'), '/support/notes/a.pdf');
      expect(normalizeWebStoragePath('//support//./notes/a.pdf'), '/support/notes/a.pdf');
      expect(normalizeWebStoragePath(r'support\images\img.png'), '/support/images/img.png');
    });

    test('rejects traversal, empty, root-only, and NUL paths', () {
      expect(() => normalizeWebStoragePath(''), throwsArgumentError);
      expect(() => normalizeWebStoragePath('///'), throwsArgumentError);
      expect(() => normalizeWebStoragePath('/support/../secret'), throwsArgumentError);
      expect(() => normalizeWebStoragePath('..'), throwsArgumentError);
      expect(() => normalizeWebStoragePath('/support/a\u0000b'), throwsArgumentError);
    });
  });

  group('WebFileDirtyTracker', () {
    test('reports only added, modified, and deleted paths', () {
      final tracker = WebFileDirtyTracker()
        ..markSynced('/support/a.bin', 100)
        ..markSynced('/support/b.bin', 200)
        ..markSynced('/support/gone.bin', 300);

      final diff = tracker.diff({
        '/support/a.bin': 100, // unchanged
        '/support/b.bin': 201, // modified
        '/support/new.bin': 400, // added
      });

      expect(diff.dirty, ['/support/b.bin', '/support/new.bin']);
      expect(diff.deleted, ['/support/gone.bin']);
    });
  });

  group('MigratingWebFileStore', () {
    test('migrates all legacy entries into primary and clears legacy', () async {
      final legacy = _MemoryBackend('indexeddb');
      final primary = _MemoryBackend('opfs');
      await legacy.write('/support/a.pdf', Uint8List.fromList([1, 2, 3, 4]));
      await legacy.write('/support/images/b.png', Uint8List.fromList([9, 8, 7]));

      final store = MigratingWebFileStore(primary: primary, legacy: legacy);
      expect(store.backendName, 'opfs');

      final report = await store.migrateAll();
      expect(report.migrated, 2);
      expect(report.skippedExisting, 0);
      expect(report.failed, 0);
      expect(report.isClean, isTrue);

      expect(await legacy.listKeys(), isEmpty);
      expect(await primary.listKeys(), ['/support/a.pdf', '/support/images/b.png']);
      expect(await store.read('/support/a.pdf'), Uint8List.fromList([1, 2, 3, 4]));
      expect(await store.read('/support/images/b.png'), Uint8List.fromList([9, 8, 7]));
    });

    test('is crash-safe and idempotent across interrupted writes', () async {
      final legacy = _MemoryBackend('indexeddb');
      final primary = _MemoryBackend('opfs');
      await legacy.write('/support/1.bin', Uint8List.fromList([1]));
      await legacy.write('/support/2.bin', Uint8List.fromList([2]));
      await legacy.write('/support/3.bin', Uint8List.fromList([3]));
      primary.failWritePath = '/support/2.bin';

      final store = MigratingWebFileStore(primary: primary, legacy: legacy);
      final first = await store.migrateAll();
      expect(first.migrated, 2);
      expect(first.failed, 1);
      expect(first.isClean, isFalse);

      // Failed entry must remain safely in legacy.
      expect(await legacy.listKeys(), ['/support/2.bin']);
      expect(await primary.listKeys(), ['/support/1.bin', '/support/3.bin']);

      // Retry finishes cleanly.
      primary.failWritePath = null;
      final second = await store.migrateAll();
      expect(second.migrated, 1);
      expect(second.failed, 0);
      expect(second.isClean, isTrue);
      expect(await legacy.listKeys(), isEmpty);
      expect(await primary.listKeys(), ['/support/1.bin', '/support/2.bin', '/support/3.bin']);
    });

    test('preserves newer primary data instead of overwriting with legacy', () async {
      final legacy = _MemoryBackend('indexeddb');
      final primary = _MemoryBackend('opfs');
      await legacy.write('/support/note.bin', Uint8List.fromList([1, 1, 1]));
      await primary.write('/support/note.bin', Uint8List.fromList([2, 2, 2, 2]));

      final store = MigratingWebFileStore(primary: primary, legacy: legacy);
      final report = await store.migrateAll();
      expect(report.migrated, 0);
      expect(report.skippedExisting, 1);
      expect(report.failed, 0);
      expect(await legacy.listKeys(), isEmpty);
      expect(await store.read('/support/note.bin'), Uint8List.fromList([2, 2, 2, 2]));
    });

    test('a copy that was cut off leaves the legacy file alone, readable, and is made again', () async {
      final legacy = _MemoryBackend('indexeddb');
      final primary = _MemoryBackend('opfs')
        ..failWritePath = '/support/a.pdf'
        ..leavesEmpty = true;
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      await legacy.write('/support/a.pdf', bytes);
      final store = MigratingWebFileStore(primary: primary, legacy: legacy);

      for (var start = 0; start < 2; start++) {
        final report = await store.migrateAll();
        expect(report.failed, 1);
        expect(await primary.size('/support/a.pdf'), 0);
        expect(legacy.data['/support/a.pdf'], bytes, reason: 'the only copy');
        expect(await store.listKeys(), ['/support/a.pdf']);
        expect(await store.read('/support/a.pdf'), bytes);
        expect(await store.size('/support/a.pdf'), 4);
      }

      primary.failWritePath = null;
      expect((await store.migrateAll()).migrated, 1);
      expect(primary.data['/support/a.pdf'], bytes);
      expect(legacy.data, isEmpty);
    });

    test('files that stay are not read at the start, and leave the legacy store when written anew', () async {
      final legacy = _MemoryBackend('indexeddb');
      final primary = _MemoryBackend('opfs');
      await legacy.write('/support/models/m.onnx', Uint8List(1000));
      final store = MigratingWebFileStore(primary: primary, legacy: legacy, stays: (p) => p.endsWith('.onnx'));

      final report = await store.migrateAll();
      expect(report.isClean, isTrue);
      expect(legacy.bytesRead, 0);
      expect(await store.listKeys(), ['/support/models/m.onnx']);
      expect(await store.read('/support/models/m.onnx'), hasLength(1000));

      await store.write('/support/models/m.onnx', Uint8List(500));
      expect(legacy.data, isEmpty);
      expect(await store.read('/support/models/m.onnx'), hasLength(500));
    });

    test('a deleted file does not come back from the legacy store', () async {
      final legacy = _MemoryBackend('indexeddb');
      final primary = _MemoryBackend('opfs');
      await legacy.write('/support/a.pdf', Uint8List.fromList([1]));
      final store = MigratingWebFileStore(primary: primary, legacy: legacy, stays: (_) => true);
      await store.delete('/support/a.pdf');
      expect(await store.listKeys(), isEmpty);
      expect((await store.migrateAll()).migrated, 0);
      expect(await store.read('/support/a.pdf'), isNull);
    });

    test('clearAll clears both primary and legacy backends', () async {
      final legacy = _MemoryBackend('indexeddb');
      final primary = _MemoryBackend('opfs');
      await legacy.write('/support/old.bin', Uint8List.fromList([5]));
      await primary.write('/support/new.bin', Uint8List.fromList([6]));

      final store = MigratingWebFileStore(primary: primary, legacy: legacy);
      await store.clearAll();
      expect(await primary.listKeys(), isEmpty);
      expect(await legacy.listKeys(), isEmpty);
    });

    test('handles empty and large (>5 MB) binary payloads', () async {
      final legacy = _MemoryBackend('indexeddb');
      final primary = _MemoryBackend('opfs');
      final big = Uint8List(5 * 1024 * 1024 + 17);
      for (var i = 0; i < big.length; i += 4096) {
        big[i] = i & 0xFF;
      }
      await legacy.write('/support/empty.bin', Uint8List(0));
      await legacy.write('/support/large.pdf', big);

      final store = MigratingWebFileStore(primary: primary, legacy: legacy);
      final report = await store.migrateAll();
      expect(report.migrated, 2);
      expect(report.isClean, isTrue);
      expect(await store.read('/support/empty.bin'), isEmpty);
      expect(await store.read('/support/large.pdf'), big);
    });
  });
}
