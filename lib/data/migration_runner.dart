import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _addColumn = RegExp(r'^\s*ALTER\s+TABLE\s+[`"\[]?(\w+)[`"\]]?\s+ADD\s+(?:COLUMN\s+)?[`"\[]?(\w+)[`"\]]?', caseSensitive: false);

/// Runs one statement of a migration step. An `ALTER TABLE <t> ADD COLUMN <c>` is skipped when table `t` already has column `c` (a
/// column that an earlier step of the same upgrade, or a build that did not number it right, made already): that is looked up with
/// `PRAGMA table_info`, not guessed from the error. A table that is not there is not skipped (the statement fails, as it must), and
/// every other error, a duplicate column that appears all the same included, fails the upgrade.
Future<void> runMigrationStatement(DatabaseExecutor db, String sql) async {
  final m = _addColumn.firstMatch(sql);
  if (m != null) {
    final table = m.group(1)!, column = m.group(2)!.toLowerCase();
    final columns = [for (final r in await db.rawQuery('PRAGMA table_info($table)')) (r['name'] as String).toLowerCase()];
    if (columns.contains(column)) return;
  }
  await db.execute(sql);
}
