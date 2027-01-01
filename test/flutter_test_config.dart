import 'dart:async';

// ignore: depend_on_referenced_packages
import 'package:sqflite_common/utils/utils.dart' as sqflite;

/// Runs around every test file: the database warns after ten seconds that it is locked, with a timer for each query. A widget test that
/// ends while a query is on its way (which a slow machine does now and then) fails on that timer, whatever it tested.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // ignore: deprecated_member_use
  sqflite.lockWarningDuration = null;
  await testMain();
}
