import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('settings read ahead take what is written meanwhile, also by another repository of the database', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    final a = SettingsRepository(db), b = SettingsRepository(db);
    await a.set('ahead:1', 'old');
    await a.set('ahead:2', 'there');
    await a.readAhead();
    await b.set('ahead:1', 'new');
    await b.remove('ahead:2');
    await b.setFromSync('ahead:3', 'synced', 1);
    expect(await a.get('ahead:1'), 'new');
    expect(await a.get('ahead:2'), isNull);
    expect(await a.withPrefix('ahead:'), {'ahead:1': 'new', 'ahead:3': 'synced'});
    a.dropReadAhead();
    expect(await a.withPrefix('ahead:'), {'ahead:1': 'new', 'ahead:3': 'synced'});
    await db.delete('settings', where: "key LIKE 'ahead:%'");
  });
}
