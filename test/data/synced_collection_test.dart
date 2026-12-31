import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/synced_collection.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('SyncedCollection CRUD, tombstones, corrupt rows, and watchPrefix sync events', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    final settings = SettingsRepository(db);
    final col = SyncedCollection<String>(
      settings: settings,
      prefix: 'demo:',
      encode: (v) => v,
      decode: (_, raw) => raw == 'BAD' ? null : raw,
      repoChangeId: 'demo',
    );

    final syncKeys = <String>[];
    final sub = col.changedBySync.listen(syncKeys.add);
    addTearDown(sub.cancel);

    await col.put('a', 'alpha');
    await col.put('b', 'beta');
    await settings.set('demo:bad', 'BAD');
    await settings.set('other:x', 'ignored');

    expect(await col.get('a'), 'alpha');
    expect(await col.get('bad'), isNull);
    expect((await col.all()).toSet(), {'alpha', 'beta'});

    // Tombstone hides item while preserving key in settings table.
    await col.delete('a');
    expect(await col.get('a'), isNull);
    expect(await settings.get('demo:a'), '');
    expect(await col.all(), ['beta']);

    // Sync updates trigger watchPrefix only for matching prefix.
    await settings.setFromSync('other:z', '1', 100);
    await settings.setFromSync('demo:c', 'gamma', 200);
    await Future<void>.delayed(Duration.zero);
    expect(syncKeys, ['demo:c']);
    expect(await col.get('c'), 'gamma');
  });
}
