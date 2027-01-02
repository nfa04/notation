import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdfrx/pdfrx.dart' show pdfrxFlutterInitialize;

import '../core/app_version.dart';
import '../data/app_database.dart';
import '../data/app_secure_storage.dart';
import '../legal/bundled_licenses.dart';
import '../net/extra_roots.dart';
import '../util/error_log.dart';
import '../util/user_message.dart';
import '../web/temporary_session.dart';
import '../web/web_files_io.dart' if (dart.library.js_interop) '../web/web_files_web.dart';

/// How long the start took, by step (milliseconds since startup began): `database` (open and upgraded), `settings` (language, date and
/// locked-note settings read), `services` (everything the first screen needs is loaded), `first-frame` (the window is up) and `late`
/// (the services that are not on the first screen are ready). `tool/profile_app.dart` prints them.
final Map<String, int> startupMarks = {};

/// Loads a part of the app that keeps its secrets in the system's keystore. Without a keystore (a desktop with no keyring running, say)
/// the part stays off for this run, as if it had never been set up, and nothing of it is written; the notes must open all the same.
Future<void> withKeystore(String part, Future<void> load) =>
    load.catchError((Object e) => debugPrint('$part stays off, its secrets could not be read: $e'));

/// Phase A: platform roots, keystore warm-up, temporary-session cleanup, licences, app version and global error handlers.
Future<void> initPlatformAndErrors() async {
  await trustBundledRoots(); // (Windows: before the first request, see there)
  unawaited(warmUpSecureStorage()); // (before anything writes to the keystore, and not waited for: see there)
  await wipeEndedTemporarySession(); // (a browser whose temporary session was closed forgets it before anything is opened)
  registerBundledLicenses();
  try {
    appVersion = parseAppVersion(await rootBundle.loadString('pubspec.yaml'));
  } catch (e) {
    debugPrint('The version of the app could not be read: $e');
  }
  // (the error log of the device: looks at how the run before ended; see ErrorLog)
  await ErrorLog.instance.start();
  // errors go to the log in a release build too (adb logcat -s flutter), and a widget that fails says why instead of going blank
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    if (kReleaseMode) debugPrint('${userMessage(details.exception)}\n${details.stack}');
    unawaited(ErrorLog.instance.record(details.exception, details.stack, context: details.library));
  };
  ErrorWidget.builder = (details) => Material(
        color: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Text('Something went wrong here:\n${userMessage(details.exception)}', style: const TextStyle(color: Colors.red, fontSize: 12)),
        ),
      );
  // a future nobody waits for that fails ends up here: it is logged, and the app goes on
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('Unhandled error: $error\n$stack');
    unawaited(ErrorLog.instance.record(error, stack, context: 'unhandled'));
    return true;
  };
}

/// Prepares the platform storage backend (in-memory files and pdfrx WASM on web, SQLite FFI elsewhere).
Future<void> prepareDatabaseRuntime() async {
  installWebFiles(); // (on the web: files that live in memory; elsewhere: nothing)
  // (the PDF engine of the web is a WebAssembly module that has to be loaded before any PDF is opened; elsewhere the widgets do it)
  if (kIsWeb) await pdfrxFlutterInitialize();
  AppDatabase.initFfi();
}
