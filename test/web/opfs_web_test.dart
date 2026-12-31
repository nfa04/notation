@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/web/opfs_store_web.dart';
import 'package:notes/web/web_storage_backend.dart';

class _MemLegacyBackend implements WebFileBackend {
  @override
  String get backendName => 'indexeddb';
  final Map<String, Uint8List> _map = <String, Uint8List>{};

  @override
  Future<Uint8List?> read(String path) async => _map[normalizeWebStoragePath(path)];

  @override
  Future<int?> size(String path) async => _map[normalizeWebStoragePath(path)]?.length;

  @override
  Future<void> write(String path, Uint8List bytes) async {
    _map[normalizeWebStoragePath(path)] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> delete(String path) async {
    _map.remove(normalizeWebStoragePath(path));
  }

  @override
  Future<List<String>> listKeys() async => _map.keys.toList()..sort();

  @override
  Future<void> clearAll() async => _map.clear();
}

void main() {
  const testDir = 'notation-files-opfs-test';

  tearDown(() async {
    await OpfsFileStore.wipeAll(rootDirName: testDir);
  });

  test('OpfsFileStore supports nested CRUD, large binaries, listKeys, clearAll, and wipeAll', () async {
    final store = await OpfsFileStore.tryOpen(rootDirName: testDir);
    if (store == null) {
      // Browser context does not expose writable OPFS; fallback to IndexedDB is expected there.
      return;
    }

    expect(store.backendName, 'opfs');
    expect(await store.listKeys(), isEmpty);
    expect(await store.read('/support/missing.bin'), isNull);

    final small = Uint8List.fromList([10, 20, 30, 40, 50]);
    await store.write('/support/notes/sample.bin', small);
    expect(await store.read('/support/notes/sample.bin'), small);

    // Overwrite atomically.
    final updated = Uint8List.fromList([99, 98, 97]);
    await store.write('/support/notes/sample.bin', updated);
    expect(await store.read('/support/notes/sample.bin'), updated);

    // Large binary (>5 MB) stored directly with no 32 MB chunking.
    final large = Uint8List(5 * 1024 * 1024 + 31);
    for (var i = 0; i < large.length; i += 8192) {
      large[i] = (i ~/ 8192) & 0xFF;
    }
    await store.write('/support/pdfs/big.pdf', large);
    expect(await store.read('/support/pdfs/big.pdf'), large);
    expect(await store.size('/support/pdfs/big.pdf'), large.length);
    expect(await store.size('/support/missing.bin'), isNull);

    // Opened again with files in it, it is the same store.
    final again = await OpfsFileStore.tryOpen(rootDirName: testDir);
    expect(await again!.read('/support/pdfs/big.pdf'), large);

    expect(await store.listKeys(), ['/support/notes/sample.bin', '/support/pdfs/big.pdf']);

    await store.delete('/support/notes/sample.bin');
    expect(await store.read('/support/notes/sample.bin'), isNull);
    expect(await store.listKeys(), ['/support/pdfs/big.pdf']);

    await store.clearAll();
    expect(await store.listKeys(), isEmpty);

    // Migration round-trip into real OPFS.
    final legacy = _MemLegacyBackend();
    await legacy.write('/support/migrated/doc.bin', Uint8List.fromList([1, 2, 3]));
    final migrating = MigratingWebFileStore(primary: store, legacy: legacy);
    final report = await migrating.migrateAll();
    expect(report.migrated, 1);
    expect(report.failed, 0);
    expect(await legacy.listKeys(), isEmpty);
    expect(await store.read('/support/migrated/doc.bin'), Uint8List.fromList([1, 2, 3]));
  });
}
