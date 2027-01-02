import 'dart:async';
import 'dart:io' show Directory;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;

import '../data/app_database.dart';
import '../data/audio_repository.dart';
import '../data/brush_library.dart';
import '../data/content_store.dart';
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import '../data/settings_repository.dart';
import '../data/task_repository.dart';
import '../export/shared_files.dart';
import '../history/note_history.dart';
import '../l10n/dates.dart';
import '../l10n/language.dart';
import '../llm/onnx_acceleration_setting.dart' show applyOnnxAcceleration, applyOnnxPadding;
import '../lock/note_lock_service.dart';
import 'package:notation_content/models/brush_desc.dart';
import '../navigation/navigation_requests.dart';
import '../previews/note_preview.dart' show NotePreviews;
import '../screens/advanced_section.dart';
import '../style/refresh_rate.dart';
import '../util/error_log.dart';
import '../web/web_files_io.dart' if (dart.library.js_interop) '../web/web_files_web.dart';
import 'platform_init.dart';

/// Core database handle and Wave-1 repositories/settings created before feature services are wired.
class BootstrapStorage {
  final Database db;
  final NavigationRequests navigation;
  final TaskRepository tasks;
  final SettingsRepository settings;
  final NoteRepository repository;
  final NoteHistory history;
  final NoteFileService noteFiles;
  final AudioRepository audio;
  final NoteLockService locks;

  const BootstrapStorage({
    required this.db,
    required this.navigation,
    required this.tasks,
    required this.settings,
    required this.repository,
    required this.history,
    required this.noteFiles,
    required this.audio,
    required this.locks,
  });
}

/// Phase B + Wave 1: opens SQLite, installs the content store, creates core repositories, and loads settings needed before Wave 2.
Future<BootstrapStorage> openStorageAndCoreSettings({required void Function(String step) mark}) async {
  await prepareDatabaseRuntime();
  final db = await AppDatabase.open(
    uncleanExit: !ErrorLog.instance.lastRunClosedProperly,
    onDamaged: (message) {
      unawaited(ErrorLog.instance.record(StateError(message), null, context: 'database check'));
      AppDatabase.damaged.value = true;
    },
  );
  if (!kIsWeb) await ContentStore.install(db); // (big blobs live in files named by their SHA-256; the web keeps them in SQLite)
  if (kIsWeb) await keepWebFiles(db); // (puts back the PDFs and pictures that were kept in the browser)
  mark('database');
  final navigation = NavigationRequests();
  final tasks = TaskRepository(db);
  final settings = SettingsRepository(db);
  // (a brush that comes with a line in a live session is kept, so that the line looks right after a restart)
  CustomBrushes.keeper = BrushLibrary(settings).keep;
  CustomBrushes.extensionKeeper = BrushLibrary(settings).keepExtensionBrush;
  AppLanguage.instance = AppLanguage(settings);
  FirstWeekday.instance = FirstWeekday(settings);
  final repository = NoteRepository(db);
  final history = NoteHistory(db, repository)..start();
  late final NoteFileService noteFiles;
  // sound kept with notes lives beside the pictures; it travels in a note's file, and an encrypted note leaves none of it lying about
  final audio = AudioRepository(db, root: () async => Directory(p.join((await noteFiles.supportDirectory()).path, 'audio')));
  noteFiles = NoteFileService(repository, audio: audio, history: history);
  unawaited(audio.purgeOrphans().catchError((Object _) => 0));
  final locks = NoteLockService(repository, noteFiles, onSealed: (id) async {
    await history.forgetNote(id, wipe: true);
    await audio.removeAllFor(id, wipe: true);
    await NotePreviews.forget(id, supportDirectory: noteFiles.supportDirectory);
    await SharedFiles.forgetNote(id);
  });
  unawaited(SharedFiles.sweep());
  unawaited(applyRefreshRate(settings.get)); // (on Android: the fast rate of the screen, if it was asked for)
  // First wave: what has to be there before anything is made or drawn. The language first (what the services say while they load is in
  // it), the first weekday, the model runtime's settings, and the notes that were open when the app stopped have their content taken
  // out of the database again (the encrypted copy is current).
  await Future.wait([
    AppLanguage.instance.load(),
    FirstWeekday.instance.load(),
    applyOnnxAcceleration(settings.get), // (cpu only, if the person chose that)
    applyOnnxPadding(settings.get),
    AdvancedScope.preload(settings), // (whether the settings page shows its advanced settings: read here, not each time it opens)
    locks.startup().catchError((Object e) => debugPrint('Locked notes left open could not be put away: $e')),
  ]);
  mark('settings');
  return BootstrapStorage(
    db: db,
    navigation: navigation,
    tasks: tasks,
    settings: settings,
    repository: repository,
    history: history,
    noteFiles: noteFiles,
    audio: audio,
    locks: locks,
  );
}
