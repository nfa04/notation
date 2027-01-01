import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Reading the settings under a prefix by the range of the keys finds what comparing every key finds.
void main() {
  setUpAll(AppDatabase.initFfi);

  final top = String.fromCharCode(0x10FFFF), beforeSurrogates = String.fromCharCode(0xD7FF);
  final prefixes = ['', 'a', 'a_', 'a%', 'share_', 'mock_exam:', 'é', '\u{1F600}', 'x\uffff', 'x$top', top, '$top$top', 'y$beforeSurrogates'];
  final keys = {
    for (final p in prefixes) ...[p, '${p}1', '$p:z', '$p$top', '$p\u{1F600}'],
    'aa', 'a`', 'a^', 'aX', 'a_b', 'a%b', 'b', 'shareX', 'mock_exam;', 'mock_exam9', 'mock_exam', 'y\uE000', 'y', 'z',
  }.toList()
    ..shuffle();

  late Database db;
  late SettingsRepository settings;

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    settings = SettingsRepository(db);
    await db.delete('settings');
    for (final k in keys) {
      await settings.set(k, 'v$k');
    }
  });

  tearDown(() => db.close());

  test('finds the same keys, in the order of the table', () async {
    for (final p in prefixes) {
      final expected = [for (final k in keys) if (k.startsWith(p)) k];
      expect((await settings.under(p)).keys.toList(), expected, reason: 'under ${p.runes.toList()}');
      expect((await settings.withPrefix(p)).keys.toList(), expected, reason: 'withPrefix ${p.runes.toList()}');
    }
  });

  test('reading ahead leaves the large documents to be asked for, and answers the same', () async {
    await settings.set('assistant_chat:n', 'talk');
    await settings.set('course:f', 'course');
    await settings.readAhead();
    expect(await settings.get('assistant_chat:n'), 'talk');
    expect(await settings.withPrefix('assistant_chat:'), {'assistant_chat:n': 'talk'});
    expect((await settings.withPrefix('a'))['assistant_chat:n'], 'talk');
    expect(await settings.get('course:f'), 'course');
    await settings.set('assistant_chat:n', 'more');
    expect(await settings.get('assistant_chat:n'), 'more');
    settings.dropReadAhead();
  });
}
