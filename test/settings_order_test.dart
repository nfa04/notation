import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/hlc.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('a value set and read at once, without waiting for the set, is the new one; each set moves the version on', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    final settings = SettingsRepository(db);
    await settings.set('rail_hidden', '0');
    Future<int> version() async => (await db.query('settings', columns: ['hlc'], where: 'key = ?', whereArgs: ['rail_hidden'])).single['hlc'] as int;
    final first = await version();

    // (the screen sets and something else reads before the set's future is done)
    final set = settings.set('rail_hidden', '1');
    expect(await settings.get('rail_hidden'), '1');
    await set;
    final second = await version();
    expect(second, greaterThan(first));
    expect(second, lessThan(9007199254740992), reason: 'whole in a JavaScript build');

    // a version far ahead (from a device whose clock was wrong) is built on from a day ahead at most
    final ahead = Hlc.fromMs(DateTime.now().add(const Duration(days: 30)).millisecondsSinceEpoch);
    await db.update('settings', {'hlc': ahead}, where: 'key = ?', whereArgs: ['rail_hidden']);
    await settings.set('rail_hidden', '0');
    expect(Hlc.ms(await version()), lessThan(DateTime.now().add(const Duration(days: 2)).millisecondsSinceEpoch));
    await db.close();
  });
}
