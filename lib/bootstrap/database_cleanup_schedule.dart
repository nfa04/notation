import 'dart:async';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/database_cleanup.dart';
import '../util/free_space.dart';
import '../widgets/database_banner.dart';

/// Runs [DatabaseCleanup] at a moment when [quiet] says that nothing would have to wait for it: looked for every [every], from after
/// the start on. It is tried once a run of the app; a note that is locked later makes it due then.
void scheduleDatabaseCleanup(Database db, {required bool Function() quiet, Duration every = const Duration(seconds: 30)}) {
  var running = false;
  Timer.periodic(every, (timer) async {
    if (running || !quiet()) return;
    running = true;
    try {
      if (!await DatabaseCleanup.due(db)) return;
      DatabaseBanner.tidying.value = true;
      await Future<void>.delayed(const Duration(milliseconds: 300)); // (the banner is on the screen before the database is taken)
      if (!quiet()) return;
      final result = await DatabaseCleanup.run(db, hasRoom: hasRoomBeside);
      if (result != CleanupResult.notDue) timer.cancel();
    } catch (_) {
      timer.cancel(); // (a database that is closed or cannot be read: the next start looks again)
    } finally {
      DatabaseBanner.tidying.value = false;
      running = false;
    }
  });
}
