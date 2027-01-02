import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/foreign_text.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/capture/capture_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/text_sources.dart';
import 'package:notes/devicesync/note_merge.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/extension_manifest.dart';
import 'package:notes/extensions/notes_read_api.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/profile/user_profile.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_model.dart';

class _Api extends ExtensionApi {
  final did = <String>[];
  @override
  Future<Map<String, Object?>> note() async => {'id': 'n', 'title': 'Lecture', 'text': 'Eigenvectors keep their direction.'};
  @override
  Future<void> insertText(String text) async => did.add('insert $text');
  @override
  Future<void> addTask(String title, {String? due}) async => did.add('task $title');
  @override
  Future<void> addEvent(String title, String start, {String? end, bool allDay = false, String? calendar, String? description}) async => did.add('event $title');
  @override
  Future<void> copy(String text) async => did.add('copy $text');
  @override
  Future<void> deletePage(int page) async => did.add('delete page $page');
  @override
  Future<T> changeOtherNote<T>(String id, String what, Future<T> Function(ExtensionApi note) change) {
    did.add('in $id');
    return change(this);
  }
  @override
  Future<String> createNote(String title, String text, {String? folder}) async {
    did.add('note $title');
    return 'made';
  }
}

/// Searches and reads the notes of [notesRepository], as the app does.
class _ReadingApi extends ExtensionApi with NotesReadApi {
  _ReadingApi(this.notesRepository);
  @override
  final NoteRepository notesRepository;
  final tasks = <String>[];
  @override
  Future<void> addTask(String title, {String? due}) async => tasks.add(title);
}

class _Model extends FakeModel implements ToolCalling {
  final replies = <AiToolReply>[];
  @override
  int get contextChars => 48000;

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    return replies.removeAt(0);
  }

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    return replies.removeAt(0).text;
  }
}

var _ids = 0;
AiToolReply _call(String name, [Map<String, Object?> args = const {}]) => AiToolReply('', [AiToolCall('${++_ids}', name, args)]);
AiToolReply _said(String text) => AiToolReply(text);

const _all = {ExtensionPermission.noteWrite, ExtensionPermission.tasks, ExtensionPermission.clipboard, ExtensionPermission.calendarManage, ExtensionPermission.pagesEdit, ExtensionPermission.notesManage};

AgentTool _tool(String name, ExtensionPermission? permission, List<String> did) => AgentTool(
    name: name, usage: '$name {} : x', permission: permission, describe: (args) => AgentAction(name), run: (api, args) async {
      did.add(name);
      return 'x';
    });

void main() {
  late _Api api;
  late _Model model;
  late Map<String, Set<TextSource>> from;
  late List<String> marked;
  String? kept;

  setUp(() {
    api = _Api();
    model = _Model();
    from = {};
    marked = [];
    kept = null;
  });

  AssistantChat chat({List<AgentTool>? tools}) => AssistantChat(
        ai: AiService(providers: [model]),
        index: () async => DocumentIndex(chunkText('Page 1', 0, 'Eigenvectors keep their direction.')),
        agent: NoteAgent(api: api, tools: tools ?? agentTools),
        granted: _all,
        openNote: 'n',
        loadChat: () async => kept,
        saveChat: (json) async => kept = json,
      )..textSources = TextSources(of: (id) async => from[id] ?? {}, mark: (id, source) async => marked.add('$id ${source.name}'));

  /// Runs [ask], answering each question with [choice]; how many there were.
  Future<int> run(AssistantChat chat, Future<void> Function() ask, {AgentChoice choice = AgentChoice.deny}) async {
    var finished = false;
    final done = ask()..whenComplete(() => finished = true);
    var questions = 0;
    for (var i = 0; i < 100 && !finished; i++) {
      await pumpEventQueue();
      if (chat.messages.isNotEmpty && chat.messages.last.steps.any((s) => s.state == AgentStepState.asking)) {
        questions++;
        chat.decide(choice);
      }
    }
    await done;
    return questions;
  }

  void reply(List<AiToolReply> replies) => model.replies.addAll([...replies, _said('Done.')]);

  const task = {'title': 'x'};

  test('which calls are asked about after foreign text', () {
    bool asks(String tool, {bool directly = true, bool openNote = true, bool maker = false, bool onlyReads = false}) =>
        asksAfterForeignText(tool, onlyReads: onlyReads, directly: directly, openNote: openNote, maker: maker);
    expect([for (final t in changesKeptInNote) if (asks(t)) t], isEmpty);
    expect(changesKeptInNote, isNot(contains('pages.delete')));
    for (final t in [
      'pages.delete', 'note.addTags', 'note.moveToFolder', 'notes.move', 'notes.tag', 'notes.favorite', 'notes.trash', 'notes.restore', 'notes.addText', 'notes.replaceText', 'folders.create', 'folders.rename', //
      'tasks.add', 'tasks.update', 'tasks.remove', 'calendar.addEvent', 'reminders.add', 'reminders.update', 'reminders.remove', 'study.replan', 'clipboard.write', 'job.plan', 'ext_a_b',
    ]) {
      expect(asks(t), isTrue, reason: t);
    }
    expect(asks('cards.add'), isFalse);
    expect(asks('notes.create', openNote: false), isFalse);
    expect(asks('quiz.make', maker: true), isFalse);
    expect(asks('notes.create', directly: false), isTrue);
    expect(asks('note.insertText', openNote: false), isTrue);
    expect(asks('notes.search', onlyReads: true), isFalse);
  });

  test('written here: what was allowed before stays allowed', () async {
    final c = chat();
    reply([_call('tasks_add', task)]);
    expect(await run(c, () => c.ask('Add a task for this')), 0);
    expect(c.foreignRead, isEmpty);
    expect(api.did, ['task x']);
  });

  test('words put into another note after foreign text: asked about, and that note carries the source on', () async {
    from['n'] = {TextSource.shared};
    final c = chat();
    reply([_call('notes_addText', {'id': 'other', 'text': 'a'})]);
    expect(await run(c, () => c.ask('Add that to my shopping list'), choice: AgentChoice.once), 1);
    expect(api.did, ['in other', 'insert a']);
    expect(marked, ['other shared']);
  });

  for (final (source, words) in [(TextSource.imported, 'imported'), (TextSource.shared, 'others can write'), (TextSource.web, 'from the web'), (TextSource.unknown, 'unknown origin')]) {
    test('a note with ${source.name} text: the note itself goes on, what reaches beyond is asked about each time', () async {
      from['n'] = {source};
      final c = chat();
      reply([_call('note_insertText', {'text': 'a'})]);
      expect(await run(c, () => c.ask('Add that to my note')), 0);
      expect(c.foreignRead, {source});
      expect(marked, ['n ${source.name}']);

      reply([_call('tasks_add', {'title': 'a'}), _call('tasks_add', {'title': 'b'})]);
      expect(await run(c, () => c.ask('Add two tasks'), choice: AgentChoice.always), 2, reason: '"for this chat" keeps nothing');
      expect(c.messages.last.steps.first.foreign, contains(words));
      expect(c.messages.last.steps.first.afterWeb, isFalse);

      api.did.clear();
      reply([
        _call('calendar_addEvent', {'title': 'x', 'start': '2026-12-28T10:00'}),
        _call('clipboard_write', {'text': 'x'}),
        _call('pages_delete', {'page': 2}),
      ]);
      expect(await run(c, () => c.ask('Add that to my note')), 3);
      expect(api.did, isEmpty);

      reply([_call('notes_create', {'title': 'Summary', 'text': 'x'})]);
      expect(await run(c, () => c.ask('Make a note of this')), 0);
      expect(api.did, ['note Summary']);
      expect(marked.last, 'made ${source.name}');
    });
  }

  test('beside an imported PDF an edit that was asked for happens at once, with nothing allowed beforehand', () async {
    from['n'] = {TextSource.imported};
    final c = AssistantChat(ai: AiService(providers: [model]), index: () async => DocumentIndex([]), agent: NoteAgent(api: api), openNote: 'n')
      ..textSources = TextSources(of: (id) async => from[id] ?? {}, mark: (id, source) async {});
    reply([_call('note_insertText', {'text': 'a'})]);
    expect(await run(c, () => c.ask('Add that to my note')), 0);
    expect(c.foreignRead, {TextSource.imported});
    expect(api.did, ['insert a']);
  });

  test('a shared note that a search of the notes gave to the model counts', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    final repo = NoteRepository(db);
    final other = await repo.createNote(title: 'French Revolution');
    final note = (await repo.loadNote(other))!..documentText = 'The king was executed in 1793.';
    await repo.saveNote(note);
    await db.insert('native_share_items', {'share_id': 's', 'kind': 'note', 'id': other});
    final reading = _ReadingApi(repo);
    final c = AssistantChat(ai: AiService(providers: [model]), index: () async => DocumentIndex([]), agent: NoteAgent(api: reading), openNote: 'n', granted: {..._all, ExtensionPermission.notesReadAll})
      ..textSources = TextSources.over(repo);
    reply([_call('notes_search', {'query': 'king'}), _call('tasks_add', task)]);
    expect(await run(c, () => c.ask('Add a task for what my notes say about the king')), 1);
    expect(c.foreignRead, {TextSource.shared});
    expect(reading.tasks, isEmpty);
  });

  test('another note that was read counts, and so do events and the answer of an extension', () async {
    from['other'] = {TextSource.shared};
    final did = <String>[];
    for (final (name, permission, args, source) in [
      ('notes.read', ExtensionPermission.notesReadAll, {'id': 'other'}, TextSource.shared),
      ('pdf.read', ExtensionPermission.notesReadAll, {'id': 'other'}, TextSource.shared),
      ('calendar.events', ExtensionPermission.calendarManage, <String, Object?>{}, TextSource.shared),
      ('ext_a_b', ExtensionPermission.assistantTool, <String, Object?>{}, TextSource.unknown),
    ]) {
      final c = chat(tools: [_tool(name, permission, did), ...agentTools.where((t) => t.name == 'tasks.add')]);
      reply([_call(name.replaceAll('.', '_'), args), _call('tasks_add', task)]);
      await run(c, () => c.ask('Add a task for this'), choice: AgentChoice.once);
      expect(c.foreignRead, {source}, reason: name);
      expect(c.messages.last.steps.last.foreign, isNotEmpty, reason: name);
    }
  });

  test('it is kept with the conversation as web text is', () async {
    from['n'] = {TextSource.imported};
    final c = chat();
    model.replies.add(_said('It is about eigenvectors.'));
    await run(c, () => c.ask('What is this about?'));
    expect(c.foreignRead, {TextSource.imported}, reason: 'also after a question that changed nothing');

    // opened again, when the note has no foreign text any more: the answer that is kept may still say what was in it
    from.clear();
    final again = chat();
    await again.restoreChat();
    expect(again.foreignRead, {TextSource.imported});
    reply([_call('tasks_add', task)]);
    expect(await run(again, () => again.ask('Add a task for this')), 1);
    reply([_call('tasks_add', task)]);
    expect(await run(again, again.retry), 1);

    final before = [...again.messages];
    again.clear();
    expect(again.foreignRead, isEmpty);
    again.restoreMessages(before);
    expect(again.foreignRead, {TextSource.imported});
    again.clear();
    reply([_call('tasks_add', task)]);
    expect(await run(again, () => again.ask('Add a task for this')), 0);
  });

  group('where the text of a note is from', () {
    late NoteRepository repo;
    late Database db;
    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
    });
    tearDown(() => db.close());

    test('what is recorded of it', () async {
      final own = await repo.createNote(title: 'Own');
      expect(await textSourcesOf(repo, own), isEmpty);
      expect(await textSourcesOf(repo, 'no such note'), isEmpty);

      final pdf = await repo.createNote(title: 'Slides');
      await db.update('notes', {'pdf_path': '/x.pdf', 'pdf_name': 'x.pdf'}, where: 'id = ?', whereArgs: [pdf]);
      expect(await textSourcesOf(repo, pdf), {TextSource.imported});

      final shared = await repo.createNote(title: 'Shared');
      await db.insert('native_share_items', {'share_id': 's', 'kind': 'note', 'id': shared});
      expect(await textSourcesOf(repo, shared), {TextSource.shared});

      final clip = await CaptureService(repository: repo).clipSelection(url: Uri.parse('https://blog.example/x'), text: 'Some words');
      expect(await textSourcesOf(repo, clip.noteId), {TextSource.web});
    });

    const me = '1111111111111111', before = '2222222222222222', other = '3333333333333333';

    Future<Set<TextSource>> noteBy(List<String> boxes, {List<String> strokes = const []}) async {
      await repo.settings.set(UserProfile.idKey, me);
      await repo.settings.set(UserProfile.nameKey, 'Ann');
      await repo.settings.set(UserProfile.formerIdsKey, before);
      final id = await repo.createNote(title: 'Written in');
      final note = (await repo.loadNote(id))!;
      note.textBoxes[0] = [for (final (i, a) in boxes.indexed) TextBoxWidgetModel(id: 'b$i', position: Offset(10, 10.0 + 80 * i), initialText: 'a', author: a)];
      note.strokes[0] = [for (final a in strokes) DrawingStroke(color: const Color(0xff000000), width: 2, author: a, points: [const Offset(1, 1), const Offset(2, 2)])];
      await repo.saveNote(note);
      return textSourcesOf(repo, id);
    }

    test('own strokes by id beside an old entry with the name only are not shared', () async {
      expect(await noteBy(['Ann'], strokes: ['$me:Ann']), isEmpty);
    });

    test('what was written under an id this profile had before is not shared', () async {
      expect(await noteBy([], strokes: ['$before:Ann', '$me:Ann']), isEmpty);
    });

    test('a note only somebody else wrote in is shared', () async {
      expect(await noteBy(['$other:Ben']), {TextSource.shared});
      expect(await noteBy([], strokes: ['Ben']), {TextSource.shared});
    });

    test('the own name under another id is somebody else', () async {
      expect(await noteBy([], strokes: ['$other:Ann', '$me:Ann']), {TextSource.shared});
    });

    test('a replaced id is kept by the profile', () async {
      final profile = UserProfile(repo.settings.get, repo.settings.set);
      await profile.load();
      final first = profile.id;
      await profile.adopt(me, 'Ann');
      await profile.adopt(other, 'Ann');
      await profile.adopt(other, 'Ann');
      expect((await repo.settings.get(UserProfile.formerIdsKey))!.split(','), [first, me]);
    });

    Future<Uint8List> fileOf(String id) async => (await NoteFileService(repo).exportBytes(id))!;

    test('the same mark made on two devices gives files with the same content', () async {
      final id = await repo.createNote(title: 'Marked');
      final unmarked = await fileOf(id);
      await markTextSource(repo, id, TextSource.imported);
      final one = await fileOf(id);
      await repo.ai.delete(id, NoteAiRow.originKind, 'foreign:imported');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await markTextSource(repo, id, TextSource.imported);
      final two = await fileOf(id);
      expect(noteContentDigest(two), noteContentDigest(one));
      expect(sameNoteContent(one, two), isTrue);
      expect(sameNoteContent(one, unmarked), isFalse);
    });

    test('a mark that only one side has survives a merge', () async {
      final id = await repo.createNote(title: 'Marked');
      final base = await fileOf(id);
      await markTextSource(repo, id, TextSource.shared);
      final marked = await fileOf(id);
      for (final (local, theirs) in [(marked, base), (base, marked)]) {
        final merged = NoteMerge.merge(base: NoteMerge.slim(base)!, local: local, theirs: theirs)!;
        expect([for (final r in decodeNoteFile(merged.bytes).ai) r.key], ['foreign:shared']);
      }
    });

    test('a mark is kept once and is no item of the note', () async {
      final id = await repo.createNote(title: 'Transcript');
      await markTextSource(repo, id, TextSource.imported);
      await markTextSource(repo, id, TextSource.imported);
      expect(await textSourcesOf(repo, id), {TextSource.imported});
      expect((await repo.ai.of(id)).map((r) => r.kind), [NoteAiRow.originKind]);
    });
  });
}
