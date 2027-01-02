import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/chat_scope.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/notes_agent_api.dart';
import 'package:notes/ai/scoped_api.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/link_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/extensions/command_api.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/extension_manifest.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'note_sorting_test.dart' show FakeEmbedder;
import 'support/fake_model.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository repo;
  late CommandApi inner;
  late NoteKnowledge knowledge;
  late String a, b;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('scopedtools');
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    repo = NoteRepository(db);
    Future<String> make(String title, String text) async {
      final id = await repo.createNote(title: title);
      final n = (await repo.loadNote(id))!;
      n.textBoxes[0] = [TextBoxWidgetModel(id: title, position: const Offset(10, 10), initialText: text)];
      await repo.saveNote(n);
      return id;
    }

    a = await make('Allowed', 'Energy of a cell.');
    b = await make('HIDDENTITLE', 'HIDDENBODY about the energy of a cell. See [Allowed](note:x).');
    final tags = TagRepository(db), tasks = TaskRepository(db), cards = CardRepository(db);
    await tags.setTags(b, {'biology'});
    await tasks.createTask('HIDDENTITLE homework');
    await cards.addAll(b, const [Flashcard('HIDDENCARD', 'back')]);
    await db.insert('pdf_text', {'note_id': b, 'page_index': 0, 'text': 'HIDDENBODY of a PDF, energy.'});
    final embedder = FakeEmbedder();
    knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    inner = CommandApi(repo, tasks: tasks, tags: tags, cards: cards, links: LinkRepository(db), isOpen: (_) => false, noteId: b);
  });
  tearDown(() async {
    await db.close();
    await deleteTree(dir);
  });

  /// Every argument any tool takes, aimed at note [id].
  Map<String, Object?> args(String id) => {
        'id': id, 'query': 'energy', 'title': 'New', 'text': 'New text', 'find': 'energy', 'replacement': 'x', 'target': 'all', 'name': 'biology', 'newName': 'Other', 'tags': ['t'],
        'page': 1, 'from': '2027-01-01', 'to': '2027-01-02', 'start': '2027-01-01T10:00', 'at': '2027-01-01T10:00', 'on': true, 'done': true, 'folder': '', 'group': 'library',
      };

  test('no tool gives back a title or a text of a note that is no source', () async {
    // (without the limit the same calls do, so that the test says something)
    expect(jsonEncode(await inner.readNote(b)), contains('HIDDENBODY'));

    final api = ScopedNotesApi(inner, {a}, openNote: b);
    for (final tool in agentTools) {
      for (final given in [args(b), args(b)..remove('id')]) {
        String said;
        try {
          said = await tool.run(api, given);
        } catch (e) {
          said = '$e';
        }
        expect(said, isNot(contains('HIDDEN')), reason: tool.name);
      }
    }
    // what extensions can call beyond the tools of the assistant is refused too
    for (final call in [() => api.noteLinks(b), () => api.noteBacklinks(b), () => api.notesWithTag('biology'), () => api.listTags(), () => api.listCards(), () => api.inkReadings(), () => api.textOrigins(a), () => api.citedPlaces(a), () => api.listStudyPlans()]) {
      await expectLater(call(), throwsA(isA<ExtensionError>()));
    }
    // and what is a source is still found and read (with a limit of its own: the tools above made notes, which joined the first one's)
    final fresh = ScopedNotesApi(inner, {a}, openNote: b);
    expect([for (final m in await fresh.searchNotes('energy')) m['id']], [a]);
    expect([for (final m in await fresh.listNotes()) m['id']], [a]);
    expect((await fresh.readNote(a))['title'], 'Allowed');
    // (a note that the assistant makes may be read by it)
    final made = await fresh.createNote('Made', 'text');
    expect((await fresh.readNote(made))['title'], 'Made');
  });

  test('the tools offered under a limit are those that name no other note', () {
    final offered = ScopedNotesApi.agentFor(NoteAgent(api: inner, more: () => [agentTools.first]), {a});
    final names = {for (final t in offered.allTools) t.name};
    expect(names, containsAll(['notes.search', 'notes.read', 'pdf.read']));
    expect(names.intersection({'tasks.list', 'study.list', 'reminders.list', 'calendar.events', 'note.get'}), isEmpty);
    expect(offered.more, isNull, reason: 'no tools of extensions');
  });

  test('the assistant works through the limit while sources are chosen', () async {
    final model = _Calls(['notes.read {"id":"$b"}', 'Done.']);
    final chat = AssistantChat(
      ai: AiService(providers: [model]),
      knowledge: knowledge,
      scoping: ScopeSource(repo, knowledge, const ScopeItem(ScopeKind.all)),
      agent: NoteAgent(api: NotesAgentApi(repo, isOpen: (_) => false)),
      granted: const {ExtensionPermission.notesReadAll},
    );
    addTearDown(chat.dispose);
    chat.scope = ChatScope([const ScopeItem(ScopeKind.all, on: false), ScopeItem(ScopeKind.note, id: a, title: 'Allowed')]);
    await chat.ask('Add what the other note says');
    expect(model.prompts.map((p) => '${p.system}\n${p.user}\n${p.history.map((t) => t.text).join('\n')}').join(), isNot(contains('HIDDEN')));
    expect(model.prompts.length, greaterThan(1), reason: 'the call was answered');
  });
}

/// A model that writes its calls as text: one answer of [replies] for each request.
class _Calls extends FakeModel {
  final List<String> replies;
  var _next = 0;
  _Calls(this.replies) {
    respond = (_) {
      final reply = replies[_next < replies.length ? _next++ : replies.length - 1];
      final space = reply.indexOf(' {');
      return space < 0 ? reply : '<tool>{"name":"${reply.substring(0, space)}","args":${reply.substring(space + 1)}}</tool>';
    };
  }
}
