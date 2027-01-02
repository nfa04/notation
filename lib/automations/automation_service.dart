import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../ai/ai_service.dart';
import '../ai/text_provider.dart' show ProviderState;
import '../citations/citation_service.dart';
import '../cloudsync/cloud_sync_service.dart' show CloudProvider;
import '../data/app_secure_storage.dart' show appSecureStorage;
import '../data/automation_rules.dart';
import '../data/card_repository.dart';
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import '../data/settings_repository.dart';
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
import '../sync/caldav_service.dart' show KeystoreSecretStore, SecretStore;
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
import 'automation_hub.dart';
import 'automation_triggers.dart';
import 'background_work.dart';
import 'date_finder.dart';
import 'note_sorter.dart';
import 'rule_runner.dart';
import 'rule_tools.dart';
import 'rule_writer.dart';
import 'run_log.dart';
import 'todo_finder.dart';

export '../models/editor_handles.dart';
export 'actions_ink.dart' show inkFingerprint;
export 'actions_organise.dart' show AskAnswer, AskItem;
export 'automation_triggers.dart' show ScanReport;
export 'rule_tools.dart' show RulePreview;
export 'run_log.dart' show RunRecord, UndoStep;

/// The automations, and running them when their event happens. The service keeps what the parts share (the rules, what was acted on,
/// what was given to it) and hands the rest to parts that own one thing each (see [AutomationHub] and the section on hubs in
/// `docs/architecture.md`): the run log with Take back, the background work, a file for each group of actions, the triggers, the
/// runner and the rule tools.
class AutomationService extends ChangeNotifier implements AutomationHub {
  final NoteRepository _notes;
  final TaskRepository _tasks;
  final DateTime Function() _now;
  /// The settings the device sync writes through: what arrives there is announced there.
  final SettingsRepository _settings;
  late final AutomationRules _store = AutomationRules(_settings);
  StreamSubscription<String>? _restoreWatch;
  static const _firedKey = 'automations_fired';

  /// When each rule last ran here and what came of it (`id` -> `{t, r}`): per device, so it is not in the rules, which travel.
  static const _statusKey = 'automations_status';

  /// The rules as they were last read or written (`id` -> what is kept), so that only what changed here is written.
  Map<String, String> _written = {};
  StreamSubscription<String>? _syncWatch;
  static const _seenKey = 'automations_seen';

  /// When each note was last edited as of the last time an opening or closing automation ran for it:
  /// `automation|note|event` -> time of the edit. A note that has not been edited since is skipped.
  Map<String, int> _seen = {};

  /// Dates already acted on, so that opening a note again does not add the
  /// same task again: `automation|note|date key`.
  Set<String> _fired = {};

  List<Automation> _all = [];

  /// How long an action that writes into a note waits for an editor that has it open to let go.
  @override
  Duration editorWait = const Duration(seconds: 10);

  /// The editor that has note [id] open now, if there is one (the app's shell says); automations that change a note need it, as
  /// the editor would overwrite a change made behind its back.
  @override
  NoteEditorHandle? Function(String id)? openEditor;

  /// What happened to the last answer that took a while (flashcards), for the dashboard to say.
  String? get askNotice => organise.askNotice;
  set askNotice(String? v) => organise.askNotice = v;

  final Future<String?> Function(String text)? _smartTitle;
  final Future<String> Function(List<DrawingStroke> strokes)? _readInk;
  final bool Function()? _inkReady;
  final NoteSorter? _sorter;
  final ExtensionService? _extensions;
  final NoteFileService? _noteFiles;
  final SecretStore Function(String ruleId) _backupSecret;
  final AiService? _ai;
  final CardRepository? _cards;
  final bool Function()? _aiReady;
  final TagRepository? _tags;
  final CitationService? _citations;
  final TemplateService? _templates;
  final ReminderService? _reminders;
  final Future<List<UpcomingEvent>> Function(DateTime from, DateTime to)? _upcoming;
  final List<CloudProvider> Function()? _cloudAccounts;
  final NoteExportService? _exporter;

  /// Where the events come from; the automations react to what is emitted on it.
  @override
  final EventBus bus;
  void Function()? _unlisten;

  /// Who is using this device, for what the automations add to a note.
  @override
  final Authorship authorship;

  @override
  late final RunLog log = RunLog(this);
  @override
  late final BackgroundWork work = BackgroundWork(this);
  @override
  late final NoteActions noteActions = NoteActions(this);
  @override
  late final OrganiseActions organise = OrganiseActions(this);
  @override
  late final AiActions aiActions = AiActions(this);
  @override
  late final CalendarActions calendarActions = CalendarActions(this);
  @override
  late final ExportActions exportActions = ExportActions(this);
  @override
  late final FileActions fileActions = FileActions(this);
  @override
  late final InkActions inkActions = InkActions(this);
  @override
  late final ExtensionActions extensionActions = ExtensionActions(this);
  @override
  late final RuleRunner runner = RuleRunner(this);
  late final AutomationTriggers _triggers = AutomationTriggers(this);
  late final RuleTools _tools = RuleTools(this);

  AutomationService(
    this._notes,
    this._tasks, {
    DateTime Function()? now,
    Future<String?> Function(String text)? smartTitle,
    Future<String> Function(List<DrawingStroke> strokes)? readInk,
    bool Function()? inkReady,
    NoteSorter? sorter,
    NoteFileService? noteFiles,
    ExtensionService? extensions,
    AiService? ai,
    CardRepository? cards,
    SettingsRepository? settings,
    bool Function()? aiReady,
    TagRepository? tags,
    CitationService? citations,
    TemplateService? templates,
    ReminderService? reminders,
    Future<List<UpcomingEvent>> Function(DateTime from, DateTime to)? upcomingEvents,
    List<CloudProvider> Function()? cloudAccounts,
    EventBus? bus,
    SecretStore Function(String ruleId)? backupSecret,
    Authorship? authorship,
    NoteExportService? exporter,
  })  : bus = bus ?? EventBus(),
        _settings = settings ?? _notes.settings,
        _exporter = exporter,
        _backupSecret = backupSecret ?? ((id) => KeystoreSecretStore(appSecureStorage, 'backup_passphrase_$id')),
        authorship = authorship ?? Authorship(),
        _cloudAccounts = cloudAccounts,
        _upcoming = upcomingEvents,
        _ai = ai,
        _cards = cards,
        _aiReady = aiReady,
        _tags = tags,
        _citations = citations,
        _templates = templates,
        _reminders = reminders,
        _extensions = extensions,
        _now = now ?? DateTime.now,
        _sorter = sorter,
        _noteFiles = noteFiles,
        _smartTitle = smartTitle,
        _readInk = readInk,
        _inkReady = inkReady;

  // The hub: what the parts may ask.
  @override
  NoteRepository get notes => _notes;
  @override
  TaskRepository get tasks => _tasks;
  @override
  DateTime now() => _now();
  @override
  TagRepository? get tags => _tags;
  @override
  CardRepository? get cards => _cards;
  @override
  AiService? get ai => _ai;
  @override
  CitationService? get citations => _citations;
  @override
  TemplateService? get templates => _templates;
  @override
  ReminderService? get reminders => _reminders;
  @override
  ExtensionService? get extensions => _extensions;
  @override
  NoteFileService? get noteFiles => _noteFiles;
  @override
  NoteSorter? get sorter => _sorter;
  @override
  NoteExportService? get exporter => _exporter;
  @override
  Future<String?> Function(String text)? get smartTitle => _smartTitle;
  @override
  Future<String> Function(List<DrawingStroke> strokes)? get readInk => _readInk;
  @override
  bool Function()? get inkReady => _inkReady;
  @override
  Future<List<UpcomingEvent>> Function(DateTime from, DateTime to)? get upcoming => _upcoming;
  @override
  List<CloudProvider> Function()? get cloudAccounts => _cloudAccounts;
  @override
  SecretStore Function(String ruleId) get backupSecret => _backupSecret;
  @override
  bool get assistantReady => (_aiReady?.call() ?? _ai?.provider?.state == ProviderState.ready) && _ai != null;
  @override
  List<Automation> get rules => _all;
  @override
  Set<String> get fired => _fired;
  @override
  Map<String, int> get seen => _seen;
  @override
  void changed() => notifyListeners();

  @override
  Future<void> saveFired() => _notes.settings.set(_firedKey, jsonEncode(_fired.toList()));

  @override
  Future<void> markRan(String id, String result) async {
    final i = _all.indexWhere((x) => x.id == id);
    if (i >= 0) {
      _all[i] = _all[i].copyWith(lastRun: _now(), lastResult: result);
      notifyListeners();
      await save();
    }
  }

  // The public API.

  /// The last runs of rule [ruleId], the latest first.
  List<RunRecord> runsOf(String ruleId, {int limit = 20}) => log.runsOf(ruleId, limit: limit);

  /// Takes back what a run did, as far as it can be: the steps in reverse. Says what came of it.
  Future<String> undo(RunRecord run) => log.undo(run);

  /// The notes a rule asked about, the one asked first first.
  List<AskItem> get asking => organise.asking;

  /// Whether "make flashcards" can be offered as an answer.
  bool get canAskForCards => organise.canAskForCards;

  /// Does what the person answered about [noteId] and takes the question away. Says what it did.
  Future<String> answer(String noteId, AskAnswer what) => organise.answer(noteId, what);

  /// Settles when the handwriting conversions started so far are done.
  Future<void> get conversionsDone => work.ink;

  /// Settles when the work of the assistant started so far is done.
  Future<void> get assistantDone => work.assistant;

  /// Settles when the files started so far are written.
  Future<void> get filesDone => work.files;

  /// Settles when the sorting started so far is done.
  Future<void> get sortingDone => work.sorting;

  /// Settles when the PDFs started so far are written.
  Future<void> get pdfsDone => work.pdfs;

  /// A title for a note from its first line when that is short enough to be one: at most 60 characters, cut at a word.
  static String? firstLineTitle(String text) => NoteActions.firstLineTitle(text);

  /// The cloud services a PDF can be put on: the id (what a rule keeps) and the name.
  List<({String id, String label})> get cloudChoices => exportActions.cloudChoices;

  /// The names of the folders in [path] (a folder of the account, '' the top) of the cloud service [id], for choosing one; throws
  /// words for the person when the account cannot be reached.
  Future<List<String>> browseCloud(String id, String path) => exportActions.browseCloud(id, path);

  List<Automation> get all => List.unmodifiable(_all);

  /// The events a rule can be made for: every one announced on the [bus] that is not plumbing.
  List<AutomationEvent> get events => [for (final t in bus.types) if (!t.internal) AutomationEvent.of(t)];

  Future<void> load() async {
    _syncWatch ??= _settings.changedBySync.listen(_onSetting);
    // (a restore writes through the settings of the notes, which may be another object)
    if (!identical(_settings, _notes.settings)) _restoreWatch ??= _notes.settings.changedBySync.listen(_onSetting);
    await _store.takeStored(); // (the rules of an older version, and what such a device wrote since)
    await _reloadRules(first: true);
    try {
      _fired = {...((jsonDecode(await _notes.settings.get(_firedKey) ?? '[]') as List).cast<String>())};
    } catch (_) {
      _fired = {};
    }
    try {
      _seen = {for (final e in (jsonDecode(await _notes.settings.get(_seenKey) ?? '{}') as Map).entries) '${e.key}': e.value as int};
    } catch (_) {
      _seen = {};
    }
    await log.load();
    await organise.load();
    for (final e in AutomationEvent.values) {
      bus.register(EventType(e.name, e.label, hasNote: e.hasNote, hasEditor: e.hasEditor));
    }
    bus.register(tickEvent);
    bus.register(minuteEvent);
    _unlisten ??= bus.listen(_triggers.onEvent);
    notifyListeners();
  }

  /// Reads the words and the handwriting (as far as it was read for the search) of note [noteId] for lines that ask for something to
  /// be done, and runs the "to-do line found" automations for each one that is new. Returns what they did, a line for each.
  Future<List<String>> scanTodos(String noteId, {String title = '', String? folderId}) => _triggers.scanTodos(noteId, title: title, folderId: folderId);

  /// Reads the text of the PDF in [editor] and runs the "date found" automations
  /// for each date in it that has not been acted on before. Says what happened.
  Future<ScanReport> scanForDates(NoteEditorHandle editor, {required String noteId, String? folderId}) => _triggers.scanForDates(editor, noteId: noteId, folderId: folderId);

  /// Runs the "calendar event about to start" automations for the events that start within their lead time (`minutes`, 10 by default),
  /// once for each event. The calendars are asked for the next day at most every ten minutes. Returns how many events were acted on.
  Future<int> checkEventsStarting() => _triggers.checkEventsStarting();

  /// Runs the "not opened for a while" automations on the notes that are due,
  /// once for each time a note went stale. Returns how many notes were acted on.
  Future<int> checkStale() => _triggers.checkStale();

  /// Runs the enabled automations for [event] one after the other and notes
  /// how each went. Returns what happened, one line per automation.
  Future<List<String>> run(
    AutomationEvent event, {
    String? noteId,
    String title = '',
    String? folderId,
    NoteEditorHandle? editor,
    FoundDate? found,
    TodoItem? todo,
    Map<String, Object?> data = const {},
  }) =>
      runner.run(event, noteId: noteId, title: title, folderId: folderId, editor: editor, found: found, todo: todo, data: data);

  /// Whether rules can be written from a description (the assistant is ready).
  bool get canWriteRules => assistantReady;

  /// Turns [request] (what the person wants, in their words) into rules that are switched off, for them to look at. Throws when the
  /// assistant cannot answer.
  Future<RuleDrafts> writeRules(String request) => _tools.writeRules(request);

  /// What [a] would have touched, looking at what is there now. Nothing is run.
  Future<RulePreview> preview(Automation a) => _tools.preview(a);

  // The rules, and what was acted on.

  /// Announces that a note is being closed ([event]: `noteClosed`, with its editor). The caller waits, so that the rules find the editor
  /// still there. Right after the start the rules are not listening yet (see [EventBus.hold]) and closing must not wait for them: then the
  /// event is kept without its editor and delivered later, unless a rule is going to read from that editor.
  Future<void> noteClosing(AppEvent event) async {
    if (bus.holding && !await _closingReadsEditor(event.folderId)) {
      final id = event.noteId;
      if (id != null) bus.forgetEditor(id); // (also what was said when it was opened)
      unawaited(bus.emit(event.withoutEditor()));
      return;
    }
    await bus.emit(event);
  }

  /// Whether a rule for closing a note reads from its editor: filing it by what it says takes the words of its PDF from there. Read from
  /// the settings, since the rules may not be loaded yet.
  Future<bool> _closingReadsEditor(String? folderId) async {
    var rules = [for (final r in (await _store.all()).values) ...Automation.decodeAll('[$r]')];
    if (rules.isEmpty) rules = Automation.decodeAll(await _settings.get(AutomationRules.listKey)); // (not yet taken over)
    return rules.any((a) =>
        a.enabled &&
        a.event == AutomationEvent.noteClosed &&
        (a.folderId == null || a.folderId == folderId) &&
        (a.action == AutomationAction.sortIntoFolder || a.then.any((s) => s.action == AutomationAction.sortIntoFolder)));
  }

  void _onSetting(String key) {
    // (what a list changes in the rules is announced rule by rule)
    if (key == AutomationRules.listKey) unawaited(_store.takeStored());
    if (key.startsWith(AutomationRules.prefix)) unawaited(_reloadRules());
  }

  /// The rules came from another device (a sync) or are read at the start: the rules are the stored ones, the last runs the ones kept here.
  Future<void> _reloadRules({bool first = false}) async {
    final stored = await _store.all();
    final rules = [for (final r in stored.values) ...Automation.decodeAll('[$r]')];
    Map status = {};
    try {
      status = jsonDecode(await _notes.settings.get(_statusKey) ?? '{}') as Map;
    } catch (_) {}
    final old = {for (final a in _all) a.id: a};
    _all = [
      for (final a in rules)
        () {
          final s = status[a.id];
          if (s is Map && s['t'] is int) return a.copyWith(lastRun: DateTime.fromMillisecondsSinceEpoch(s['t'] as int), lastResult: s['r'] as String?);
          final o = old[a.id];
          return o?.lastRun != null && a.lastRun == null ? a.copyWith(lastRun: o!.lastRun, lastResult: o.lastResult) : a;
        }(),
    ];
    _written = {for (final a in rules) a.id: AutomationRules.canonical(a.toJson(status: false))};
    if (!first) notifyListeners();
  }

  /// A rule is written (and so travels) only when it changed here; a run only changes the last runs, which stay on this device. A rule
  /// this version cannot read is in neither [_all] nor [_written], and so is left as it is.
  @override
  Future<void> save() async {
    final now = {for (final a in _all) a.id: a.toJson(status: false)};
    final changed = [for (final e in now.entries) if (AutomationRules.canonical(e.value) != _written[e.key]) e.key];
    final gone = [for (final id in _written.keys) if (!now.containsKey(id)) id];
    _written = {for (final e in now.entries) e.key: AutomationRules.canonical(e.value)};
    for (final id in changed) {
      await _store.put(id, now[id]!);
    }
    for (final id in gone) {
      await _store.delete(id);
    }
    if (changed.isNotEmpty || gone.isNotEmpty) await _store.publish();
    await _notes.settings.set(_statusKey, jsonEncode({for (final a in _all) if (a.lastRun != null) a.id: {'t': a.lastRun!.millisecondsSinceEpoch, 'r': a.lastResult}}));
  }

  /// Notes that the note was left as it is now for [automationId] and [event].
  @override
  Future<void> remember(String automationId, String noteId, AutomationEvent event) async {
    final edited = await _notes.noteEditedAt(noteId);
    if (edited == null) return;
    _seen['$automationId|$noteId|${event.name}'] = edited.millisecondsSinceEpoch;
    if (_seen.length > 4000) _seen.remove(_seen.keys.first); // the oldest entries go
    await _notes.settings.set(_seenKey, jsonEncode(_seen));
  }

  Future<void> add(Automation a) async {
    _all = [..._all, a];
    notifyListeners();
    await save();
  }

  Future<void> update(Automation a) async {
    _all = [for (final x in _all) x.id == a.id ? a : x];
    notifyListeners();
    await save();
  }

  Future<void> remove(String id) async {
    _all = _all.where((a) => a.id != id).toList();
    notifyListeners();
    await save();
  }

  /// Forgets which dates of which notes [automationId] acted on, so that the
  /// next scan acts on them again.
  Future<void> forgetHandled(String automationId) async {
    _fired.removeWhere((k) => k.startsWith('$automationId|'));
    await saveFired();
    notifyListeners();
  }

  @override
  void dispose() {
    _syncWatch?.cancel();
    _restoreWatch?.cancel();
    _unlisten?.call();
    super.dispose();
  }
}
