import '../extensions/extension_host.dart';
import '../extensions/notes_read_api.dart';
import 'note_agent.dart';

/// The one place where the sources the person chose for a conversation are kept to by the tools of the assistant. While the sources are a
/// choice, the tools work through this and nothing else. It passes on only the calls named here, each with its check: every other call of
/// [ExtensionApi], also one added later, is refused by the class it extends, until it is written down here.
class ScopedNotesApi extends ExtensionApi {
  final ExtensionApi inner;

  /// The notes that may be read. A note the assistant makes is added.
  final Set<String> scope;

  /// The open note; null: none.
  final String? openNote;

  ScopedNotesApi(this.inner, this.scope, {this.openNote}) {
    if (inner case final NotesReadApi reader) reader.notesScope = scope;
  }

  /// The tools offered while the sources are a choice. Left out are those that give back what may name other notes (tasks, reminders,
  /// events and study plans carry note titles) and the tools of extensions, which run code of their own and may have kept text of any note.
  static const tools = {
    'notes.search', 'notes.read', 'notes.list', 'notes.create', 'pdf.read', 'pdf.search', 'notes.move', 'notes.tag', 'notes.favorite', //
    'notes.trash', 'notes.restore', 'folders.list', 'folders.create', 'folders.rename', 'tasks.add', 'reminders.add', 'calendar.addEvent', 'clipboard.write',
  };

  /// [agent] working on [scope] only.
  static NoteAgent agentFor(NoteAgent agent, Set<String> scope, {String? openNote}) => NoteAgent(
        api: ScopedNotesApi(agent.api, scope, openNote: openNote),
        tools: [for (final t in agent.tools) if (tools.contains(t.name)) t],
        selected: agent.selected,
        copies: agent.copies,
        beforeChange: agent.beforeChange,
        afterChange: agent.afterChange,
        onTurn: agent.onTurn,
      );

  String _check(String? id) {
    final note = id ?? openNote;
    if (note == null) throw ExtensionError('No note is open: give the "id" of the note.');
    if (!scope.contains(note)) throw ExtensionError('That note is not one of the sources chosen for this conversation.');
    return note;
  }

  // ---- what reads notes

  @override
  Future<Map<String, Object?>> note() async {
    _check(null);
    return inner.note();
  }

  @override
  Future<List<Map<String, Object?>>> searchNotes(String query, {int limit = 10}) async => [for (final m in await inner.searchNotes(query, limit: limit)) if (scope.contains(m['id'])) m];

  @override
  Future<Map<String, Object?>> readNote(String id, {int? page}) async => inner.readNote(_check(id), page: page);

  @override
  Future<List<Map<String, Object?>>> listNotes({String? folder, int limit = 20}) async => [for (final m in await inner.listNotes(folder: folder, limit: limit)) if (scope.contains(m['id'])) m];

  @override
  Future<String> readPdf({String? id, int? from, int? to}) async {
    _check(id);
    return inner.readPdf(id: id, from: from, to: to);
  }

  @override
  Future<List<Map<String, Object?>>> searchPdf(String query, {String? id}) async {
    _check(id);
    return inner.searchPdf(query, id: id);
  }

  // ---- what files notes and writes beside them

  @override
  Future<String> createNote(String title, String text, {String? folder}) async {
    final id = await inner.createNote(title, text, folder: folder);
    scope.add(id);
    return id;
  }

  @override
  Future<Object?> noteStamp(String id) async => inner.noteStamp(_check(id));

  @override
  Future<void> moveNoteTo(String id, String? folder) async => inner.moveNoteTo(_check(id), folder);

  @override
  Future<void> tagNote(String id, List<String> tags) async => inner.tagNote(_check(id), tags);

  @override
  Future<void> favoriteNote(String id, bool on) async => inner.favoriteNote(_check(id), on);

  @override
  Future<void> trashNote(String id) async => inner.trashNote(_check(id));

  @override
  Future<void> restoreNote(String id) async => inner.restoreNote(_check(id));

  @override
  Future<List<Map<String, Object?>>> listFolders() => inner.listFolders();

  @override
  Future<void> createFolder(String name, {String? parent}) => inner.createFolder(name, parent: parent);

  @override
  Future<void> renameFolder(String name, String newName) => inner.renameFolder(name, newName);

  @override
  Future<void> addTask(String title, {String? due}) => inner.addTask(title, due: due);

  @override
  Future<String> addReminder(String text, String at, {String repeat = 'once', bool aboutNote = false}) async {
    if (aboutNote) _check(null);
    return inner.addReminder(text, at, repeat: repeat, aboutNote: aboutNote);
  }

  @override
  Future<void> addEvent(String title, String start, {String? end, bool allDay = false, String? calendar, String? description}) =>
      inner.addEvent(title, start, end: end, allDay: allDay, calendar: calendar, description: description);

  @override
  Future<void> copy(String text) => inner.copy(text);
}
