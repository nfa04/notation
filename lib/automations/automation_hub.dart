import '../ai/ai_service.dart';
import '../citations/citation_service.dart';
import '../cloudsync/cloud_sync_service.dart' show CloudProvider;
import '../data/card_repository.dart';
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import '../data/tag_repository.dart';
import '../data/task_repository.dart';
import '../events/event_bus.dart';
import '../events/event_sources.dart';
import '../export/note_export_service.dart';
import '../extensions/extension_service.dart';
import 'package:notation_content/models/authorship.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../models/editor_handles.dart';
import '../reminders/reminder_service.dart';
import '../sync/caldav_service.dart' show SecretStore;
import '../templates/templates.dart';
import 'actions_ai.dart';
import 'actions_calendar.dart';
import 'actions_export.dart';
import 'actions_extension.dart';
import 'actions_files.dart';
import 'actions_ink.dart';
import 'actions_notes.dart';
import 'actions_organise.dart';
import 'automation.dart';
import 'background_work.dart';
import 'note_sorter.dart';
import 'rule_runner.dart';
import 'run_log.dart';

/// What the parts of an [AutomationService] (the run log, the background work, the groups of actions, the triggers, the runner) may ask of
/// the service and of each other. The service is the only implementation: this is the one place that says what the parts share, and
/// the parts keep their own state.
abstract class AutomationHub {
  NoteRepository get notes;
  TaskRepository get tasks;
  DateTime now();

  /// Who is using this device, for what the automations add to a note.
  Authorship get authorship;

  // What the service was given (null where there is no way to).
  TagRepository? get tags;
  CardRepository? get cards;
  AiService? get ai;
  CitationService? get citations;
  TemplateService? get templates;
  ReminderService? get reminders;
  ExtensionService? get extensions;
  NoteFileService? get noteFiles;
  NoteSorter? get sorter;
  NoteExportService? get exporter;
  Future<String?> Function(String text)? get smartTitle;
  Future<String> Function(List<DrawingStroke> strokes)? get readInk;
  bool Function()? get inkReady;
  Future<List<UpcomingEvent>> Function(DateTime from, DateTime to)? get upcoming;
  List<CloudProvider> Function()? get cloudAccounts;
  SecretStore Function(String ruleId) get backupSecret;
  EventBus get bus;

  /// Whether the assistant can answer now.
  bool get assistantReady;

  /// The editor that has the note open now, if there is one, and how long an action waits for it to let go.
  NoteEditorHandle? Function(String id)? get openEditor;
  Duration get editorWait;

  /// The rules (the list itself: a part that changes a rule's last run does so in it).
  List<Automation> get rules;

  /// Dates, lines, events and notes already acted on.
  Set<String> get fired;
  Future<void> saveFired();

  /// When each note was last edited as of the last time an opening or closing automation ran for it.
  Map<String, int> get seen;

  /// Notes that the note was left as it is now for [automationId] and [event].
  Future<void> remember(String automationId, String noteId, AutomationEvent event);

  /// Writes the rules (when they changed) and the last runs.
  Future<void> save();

  /// Tells the listeners of the service that something changed.
  void changed();

  /// Notes what came of the last run of rule [id]: when and what it said; tells the listeners and saves.
  Future<void> markRan(String id, String result);

  RunLog get log;
  BackgroundWork get work;
  NoteActions get noteActions;
  OrganiseActions get organise;
  AiActions get aiActions;
  CalendarActions get calendarActions;
  ExportActions get exportActions;
  FileActions get fileActions;
  InkActions get inkActions;
  ExtensionActions get extensionActions;
  RuleRunner get runner;
}

/// Opening and closing run an automation only for a note that was edited since the last time.
bool onlyWhenChanged(AutomationEvent e) => e == AutomationEvent.noteOpened || e == AutomationEvent.noteClosed;

/// What the event says that texts can use as `{name}` (see [eventVars]).
Map<String, String> varsOf(Map<String, Object?> data) {
  final v = data['vars'];
  return v is Map ? {for (final e in v.entries) '${e.key}': '${e.value}'} : const {};
}
