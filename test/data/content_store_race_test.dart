import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/content_store.dart';
import 'package:notes/data/template_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

Uint8List _bytes(int len, int seed) => Uint8List.fromList(List.generate(len, (i) => (i * 37 + seed) % 256));

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late ContentStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('content_store_race_');
    db = await AppDatabase.open(path: '${root.path}/n.db');
    store = ContentStore(Directory('${root.path}/blobs'));
    ContentStore.shared = store;
  });

  tearDown(() async {
    ContentStore.shared = null;
    if (db.isOpen) await db.close();
    await deleteTree(root);
  });

  test('ContentStore.put cache hit updates mtime so sweep does not delete freshly re-referenced blob', () async {
    final data = _bytes(256, 7);
    final sha = await store.put(data);
    final file = store.fileOf(sha);
    final oldTime = DateTime.now().subtract(const Duration(hours: 2));
    await file.setLastModified(oldTime);
    expect((await file.lastModified()).isBefore(DateTime.now().subtract(const Duration(hours: 1))), isTrue);

    // Re-putting the identical bytes must refresh mtime even on a size-match cache hit.
    final again = await store.put(data);
    expect(again, sha);
    expect((await file.lastModified()).isAfter(DateTime.now().subtract(const Duration(minutes: 1))), isTrue);

    final deleted = await BlobKeeper.sweep(db, store, age: const Duration(minutes: 10));
    expect(deleted, 0);
    expect(await store.get(sha), data);
  });

  test('BlobColumn.release re-checks all columns inside a transaction before deleting shared blobs', () async {
    final sharedBytes = _bytes(512, 11);
    final sha = ContentStore.hashOf(sharedBytes);
    final templates = TemplateRepository(db);

    final t1 = await templates.save('One', sharedBytes);
    final t2 = await templates.save('Two', sharedBytes);
    expect(await store.get(sha), sharedBytes);

    // Deleting only t1 leaves t2 referencing the blob, so release must keep the file.
    await db.delete('templates', where: 'id = ?', whereArgs: [t1]);
    await BlobColumn.release(db, store, sha);
    expect(await store.get(sha), sharedBytes);

    // Deleting t2 removes the last reference, so release deletes the file.
    await db.delete('templates', where: 'id = ?', whereArgs: [t2]);
    await BlobColumn.release(db, store, sha);
    expect(await store.get(sha), isNull);
  });

  test('concurrent put, release, and sweep are serialized without losing referenced blobs', () async {
    final blobs = [for (var i = 0; i < 8; i++) _bytes(300, i + 1)];
    final templates = TemplateRepository(db);
    final keepId = await templates.save('Keep', blobs[0]);
    final keepSha = ContentStore.hashOf(blobs[0]);

    // Concurrently put, release nonexistent/unreferenced shas, and sweep.
    await Future.wait([
      for (var i = 1; i < blobs.length; i++) store.put(blobs[i]),
      for (var i = 1; i < blobs.length; i++) BlobColumn.release(db, store, ContentStore.hashOf(blobs[i])),
      BlobColumn.release(db, store, keepSha),
      BlobKeeper.sweep(db, store, age: Duration.zero, now: DateTime.now().add(const Duration(hours: 1))),
    ]);

    // The referenced blob must remain intact and readable.
    expect(await templates.bytes(keepId), blobs[0]);
    expect(await store.get(keepSha), blobs[0]);
  });

  test('BlobKeeper.moveAll checks exact bytes inside transaction and never binds old sha to new same-length bytes', () async {
    final a = _bytes(128, 1);
    final b = _bytes(128, 2);
    expect(a.length, b.length);
    expect(ContentStore.hashOf(a), isNot(ContentStore.hashOf(b)));

    await db.insert('templates', {'id': 't1', 'name': 'Race', 'created_at': 1, 'data': a});

    // Run moveAll while concurrently swapping the inline bytes to same-length `b`.
    await Future.wait([
      BlobKeeper.moveAll(db, store),
      db.update('templates', {'data': b}, where: 'id = ? AND data_sha IS NULL', whereArgs: ['t1']),
    ]);

    // Finish migrating if the swap happened mid-flight.
    await BlobKeeper.moveAll(db, store);

    final row = (await db.query('templates', where: 'id = ?', whereArgs: ['t1'])).single;
    final storedSha = row['data_sha'] as String;
    final actual = await TemplateRepository(db).bytes('t1');
    expect(actual, anyOf(equals(a), equals(b)));
    expect(storedSha, ContentStore.hashOf(actual!));
  });
}
