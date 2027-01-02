import '../extensions/extension_host.dart';
import '../extensions/notes_read_api.dart';
import '../graph/concept_answer.dart' show ConceptApi;
import 'note_agent.dart';

/// The one place where the sources the person chose for a conversation are kept to by the tools of the assistant. While the sources are a
/// choice, the tools work through this and nothing else. It passes on only the calls named here, each with its check: every other call of
/// [ExtensionApi], also one added later, is refused by the class it extends, until it is written down here.
class ScopedNotesApi extends ExtensionApi implements WorkCheckApi, UndoApi, PlacingApi, ConceptApi {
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
    'notes.search', 'notes.read', 'notes.concept', 'notes.list', 'notes.create', 'notes.addText', 'notes.replaceText', 'pdf.read', 'pdf.search', 'notes.move', 'notes.tag', 'notes.favorite', //
    'notes.trash', 'notes.restore', 'folders.list', 'folders.create', 'folders.rename', 'tasks.add', 'reminders.add', 'calendar.addEvent', 'clipboard.write',
  };

  /// The tools that work inside the open note, offered beside them in a turn that may change it.
  static const openNoteTools = {
    'work.check', 'note.get', 'note.insertText', 'note.arrange', 'note.moveText', 'note.replaceText', 'note.deleteText', 'note.undo', 'note.format', 'note.inspect', 'note.setTitle', 'note.resolveChanges', 'note.addTags', //
    'note.moveToFolder', 'cards.add', 'pages.list', 'pages.add', 'pages.delete', 'pages.move', 'pages.setup', 'textBoxes.list', 'textBoxes.add', //
    'textBoxes.move', 'textBoxes.delete', 'images.list', 'images.move', 'images.delete', 'draw.shape', 'draw.strokes',
  };

  /// [agent] working on [scope] only. With [openTools] also inside the open note, which has to be one of them.
  static NoteAgent agentFor(NoteAgent agent, Set<String> scope, {String? openNote, bool openTools = false}) => NoteAgent(
        api: ScopedNotesApi(agent.api, scope, openNote: openNote),
        tools: [for (final t in agent.tools) if (tools.contains(t.name) || openTools && openNoteTools.contains(t.name)) t],
        selected: agent.selected,
        copies: agent.copies,
        beforeChange: agent.beforeChange,
        afterChange: agent.afterChange,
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

  // (the limit goes with the call: what only another note states never comes into the look-up)
  Set<String> _within(Set<String>? only) => only == null ? scope : scope.intersection(only);

  @override
  Future<bool> hasConcepts({Set<String>? only}) async => switch (inner) { final ConceptApi look => look.hasConcepts(only: _within(only)), _ => false };

  @override
  Future<String> concept(String name, {String? to, Set<String>? only}) async => switch (inner) {
        final ConceptApi look => look.concept(name, to: to, only: _within(only)),
        _ => throw ExtensionError('Concepts cannot be looked up here.'),
      };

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
  Future<T> changeOtherNote<T>(String id, String what, Future<T> Function(ExtensionApi note) change) async => inner.changeOtherNote(_check(id), what, change);

  @override
  Future<void> favoriteNote(String id, bool on) async => inner.favoriteNote(_check(id), on);

  @override
  Future<String?> noteName(String id) async => scope.contains(id) ? inner.noteName(id) : null;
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

  // ---- what works inside the open note (offered only when it is one of the sources, see [openNoteTools])

  @override
  Future<String> checkWork(int? page) async {
    _check(null);
    final api = inner;
    if (api is! WorkCheckApi) throw ExtensionError('No note is open whose work could be checked.');
    return (api as WorkCheckApi).checkWork(page);
  }

  @override
  Future<String> undoAssistant({bool all = false}) async {
    _check(null);
    final api = inner;
    if (api is! UndoApi) throw ExtensionError('No note is open in which something could be taken back.');
    return (api as UndoApi).undoAssistant(all: all);
  }

  @override
  Future<bool> moveText(String text, {String? after, String? before, bool atStart = false, bool atEnd = false}) async {
    _check(null);
    final api = inner;
    if (api is! PlacingApi) throw ExtensionError('No note is open in which text could be moved.');
    return (api as PlacingApi).moveText(text, after: after, before: before, atStart: atStart, atEnd: atEnd);
  }

  @override
  Future<({bool changed, List<String> apart})> arrangeText(String text) async {
    _check(null);
    final api = inner;
    if (api is! PlacingApi) throw ExtensionError('No note is open in which text could be moved.');
    return (api as PlacingApi).arrangeText(text);
  }

  @override
  Future<String?> sectionOf(String heading) async {
    _check(null);
    final api = inner;
    return api is PlacingApi ? (api as PlacingApi).sectionOf(heading) : null;
  }

  @override
  Future<String> placeOfText(String text) async {
    _check(null);
    final api = inner;
    return api is PlacingApi ? (api as PlacingApi).placeOfText(text) : '';
  }

  @override
  Future<void> insertText(String text) async {
    _check(null);
    return inner.insertText(text);
  }

  @override
  Future<void> insertTextAt(String text, {String? after, String? before, bool atStart = false}) async {
    _check(null);
    return inner.insertTextAt(text, after: after, before: before, atStart: atStart);
  }

  @override
  Future<int> replaceText(String find, String replacement, {bool all = false}) async {
    _check(null);
    return inner.replaceText(find, replacement, all: all);
  }

  @override
  Future<String> formatText(Map<String, Object?> options) async {
    _check(null);
    return inner.formatText(options);
  }

  @override
  Future<String> inspectText(String target) async {
    _check(null);
    return inner.inspectText(target);
  }

  @override
  Future<void> setTitle(String title) async {
    _check(null);
    return inner.setTitle(title);
  }

  @override
  Future<int> resolveChanges({required bool accept}) async {
    _check(null);
    return inner.resolveChanges(accept: accept);
  }

  @override
  Future<void> addTags(List<String> tags) async {
    _check(null);
    return inner.addTags(tags);
  }

  @override
  Future<void> moveToFolder(String? folder) async {
    _check(null);
    return inner.moveToFolder(folder);
  }

  @override
  Future<int> addCards(List<Map<String, String>> cards) async {
    _check(null);
    return inner.addCards(cards);
  }

  @override
  Future<List<Map<String, Object?>>> pages() async {
    _check(null);
    return inner.pages();
  }

  @override
  Future<int> addPage({int? at}) async {
    _check(null);
    return inner.addPage(at: at);
  }

  @override
  Future<void> deletePage(int page) async {
    _check(null);
    return inner.deletePage(page);
  }

  @override
  Future<void> movePage(int page, int to) async {
    _check(null);
    return inner.movePage(page, to);
  }

  @override
  Future<String> setupPage(Map<String, Object?> options) async {
    _check(null);
    return inner.setupPage(options);
  }

  @override
  Future<List<Map<String, Object?>>> textBoxes() async {
    _check(null);
    return inner.textBoxes();
  }

  @override
  Future<String> addTextBox(String text, {int? page, double? x, double? y, double? width}) async {
    _check(null);
    return inner.addTextBox(text, page: page, x: x, y: y, width: width);
  }

  @override
  Future<void> moveTextBox(String id, {int? page, double? x, double? y, double? width}) async {
    _check(null);
    return inner.moveTextBox(id, page: page, x: x, y: y, width: width);
  }

  @override
  Future<void> deleteTextBox(String id) async {
    _check(null);
    return inner.deleteTextBox(id);
  }

  @override
  Future<List<Map<String, Object?>>> images() async {
    _check(null);
    return inner.images();
  }

  @override
  Future<void> moveImage(String id, {int? page, double? x, double? y, double? width}) async {
    _check(null);
    return inner.moveImage(id, page: page, x: x, y: y, width: width);
  }

  @override
  Future<void> deleteImage(String id) async {
    _check(null);
    return inner.deleteImage(id);
  }

  @override
  Future<int> drawStrokes(List<Map<String, Object?>> strokes, {int? page}) async {
    _check(null);
    return inner.drawStrokes(strokes, page: page);
  }
}
