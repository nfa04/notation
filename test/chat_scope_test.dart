import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/chat_scope.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_ai.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'note_sorting_test.dart' show FakeEmbedder;
import 'support/fake_model.dart';
import 'support/lock_fakes.dart';
import 'support/temp_dir.dart';

/// Everything a prompt sends to the provider.
String _sent(AiPrompt p) => '${p.system}\n${p.user}\n${p.history.map((t) => t.text).join('\n')}';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository repo;
  late NoteKnowledge knowledge;
  late String folder, biology, law;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('scope');
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    repo = NoteRepository(db);
    final embedder = FakeEmbedder();
    knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    Future<String> make(String title, String text) async {
      final id = await repo.createNote(title: title);
      final n = (await repo.loadNote(id))!;
      n.textBoxes[0] = [TextBoxWidgetModel(id: title, position: const Offset(10, 10), initialText: text)];
      await repo.saveNote(n);
      return id;
    }

    folder = await repo.createFolder('Science');
    biology = await make('Biology', 'Mitochondria make the energy of a cell.');
    law = await make('Contract law', 'A cell of a prison needs no consideration energy.');
    await repo.moveNote(biology, folder);
  });
  tearDown(() async {
    await db.close();
    await deleteTree(dir);
  });

  AssistantChat chat(FakeModel model, {String? Function()? load, void Function(String?)? save}) => AssistantChat(
        ai: AiService(providers: [model]),
        knowledge: knowledge,
        scoping: ScopeSource(repo, knowledge, const ScopeItem(ScopeKind.all)),
        loadChat: load == null ? null : () async => load(),
        saveChat: save == null ? null : (json) async => save(json),
      );

  ChatScope scienceOnly() => ChatScope([const ScopeItem(ScopeKind.all, on: false), ScopeItem(ScopeKind.folder, id: folder, title: 'Science')]);

  test('the sources limit what the provider is sent, also in what was said before', () async {
    final model = FakeModel()..respond = (_) => 'SECRETANSWER about both.';
    final c = chat(model);
    addTearDown(c.dispose);
    await c.ask('What is said about the energy of a cell?');
    expect(_sent(model.prompts.last), allOf(contains('Mitochondria'), contains('prison')));

    c.scope = scienceOnly();
    await c.ask('Where is the energy of a cell mentioned?');
    expect(_sent(model.prompts.last), contains('Mitochondria'));
    expect(_sent(model.prompts.last), isNot(contains('prison')));
    // (the first answer drew on a note that is no source now)
    expect(_sent(model.prompts.last), isNot(contains('SECRETANSWER')));
  });

  test('the best passage is given when there is no room for all, and only what is given is a source', () async {
    final long = await repo.createNote(title: 'Thermodynamics');
    final n = (await repo.loadNote(long))!;
    // (words of its own for each, or they are near-copies of each other)
    String filler(int i) => 'Entropy remark number $i. ${List.filled(60, 'steam${'abcdefghij'[i]} boiler${'abcdefghij'[i]}').join(' ')}';
    n.textBoxes[0] = [
      for (var i = 0; i < 6; i++) TextBoxWidgetModel(id: 'f$i', position: Offset(10, 10.0 + i * 100), initialText: filler(i).substring(0, 690)),
      TextBoxWidgetModel(id: 'best', position: const Offset(10, 900), initialText: 'Entropy of an isolated system never decreases: the second law. ${filler(9).substring(0, 600)}'),
    ];
    await repo.saveNote(n);
    final found = await knowledge.retrieve('entropy isolated system decreases law', notes: 1);
    expect(found.render(1500), contains('never decreases'));
    final given = found.fitting(1500);
    expect(given.passages.length, lessThan(found.passages.length));
    expect(given.render(1500), found.render(1500));

    final model = FakeModel('ok');
    final c = chat(model);
    addTearDown(c.dispose);
    await c.ask('Does the entropy of an isolated system decrease?');
    final answer = c.messages.last;
    for (final k in answer.known) {
      expect(model.prompts.last.user, contains('[${k.mark}]'));
    }
    expect({for (final s in answer.sources) s.noteId}, {for (final k in answer.known) k.noteId});
  });

  test('a summary of a course covers every note in it, or says how many; a comparison has both sides', () async {
    Future<void> make(String title, String text, {String? into}) async {
      final id = await repo.createNote(title: title);
      final n = (await repo.loadNote(id))!;
      n.textBoxes[0] = [TextBoxWidgetModel(id: title, position: const Offset(10, 10), initialText: text)];
      await repo.saveNote(n);
      if (into != null) await repo.moveNote(id, into);
    }

    for (final (t, x) in [('Week 1', 'Osmosis moves water.'), ('Week 2', 'Enzymes lower a barrier.'), ('Week 3', 'Neurons fire in bursts.')]) {
      await make(t, x, into: folder);
    }
    final model = FakeModel('ok');
    final c = chat(model);
    addTearDown(c.dispose);
    c.scope = scienceOnly();
    await c.ask('Summarise this course');
    expect(model.prompts.last.user, allOf(contains('Osmosis'), contains('Enzymes'), contains('Neurons'), contains('Mitochondria'), contains('4 of the 4 notes')));
    expect(model.prompts.last.user, isNot(contains('prison')));
    expect((c.messages.last.notesLooked, c.messages.last.notesOf), (4, 4));

    // by its folder, from all notes
    c.scope = const ChatScope([ScopeItem(ScopeKind.all)]);
    await c.ask('Give me an overview of my science notes');
    expect(model.prompts.last.user, allOf(contains('Osmosis'), contains('Neurons'), isNot(contains('prison'))));

    await c.ask('Compare osmosis with a prison');
    expect(model.prompts.last.user, allOf(contains('Osmosis moves'), contains('prison needs')));

    // more than there is room for: the person and the model are told
    for (var i = 0; i < 30; i++) {
      await make('Extra $i', 'Remark $i. ${'Something to say about item $i. ' * 40}', into: folder);
    }
    c.scope = scienceOnly();
    await c.ask('Summarise this course');
    final answer = c.messages.last;
    expect(answer.notesOf, 34);
    expect(answer.notesLooked, inInclusiveRange(4, 33));
    expect(model.prompts.last.user, contains('${answer.notesLooked} of the 34 notes'));
    expect(model.prompts.last.user, contains('Not given: "'));
    expect(model.prompts.last.user.length, lessThan(model.contextChars + 2500));
  });

  test('the model and the person are told when what was found may not fit, or when there is nothing', () async {
    String? kept;
    final model = FakeModel('ok');
    final c = chat(model, save: (j) => kept = j, load: () => kept);
    addTearDown(c.dispose);
    await c.ask('Does energy change with velocity?');
    expect(c.messages.last.fit, NotesFit.weak);
    expect(model.prompts.last.user, contains('Nothing in the notes clearly fits this question'));
    await c.ask('Which xylophone plays loudest tonight?');
    expect(c.messages.last.fit, NotesFit.nothing);
    expect(c.messages.last.sources, isEmpty);
    expect(model.prompts.last.user, contains('(No note has anything about this.)'));
    await c.ask('What is said about the energy of a cell?');
    expect(c.messages.last.fit, NotesFit.good);
    expect(model.prompts.last.user, isNot(contains('clearly fits this question')));
    final again = chat(model, load: () => kept);
    addTearDown(again.dispose);
    await again.restoreChat();
    expect([for (final m in again.messages) if (!m.fromUser) m.fit], [NotesFit.weak, NotesFit.nothing, NotesFit.good]);
  });

  test('two notes of the same title have a mark each, and a citation opens the right one', () async {
    final ids = <String, String>{};
    for (final (word, place) in [('osmosis', null), ('diffusion', folder)]) {
      final id = ids[word] = await repo.createNote();
      final n = (await repo.loadNote(id))!;
      n.textBoxes[0] = [TextBoxWidgetModel(id: word, position: const Offset(10, 10), initialText: 'The membrane lets $word happen.')];
      await repo.saveNote(n);
      await repo.moveNote(id, place);
    }
    final model = FakeModel();
    model.respond = (p) {
      final mark = RegExp(r'\[([^\]]+)\]\nThe membrane lets diffusion').firstMatch(p.user)?[1];
      return mark == null ? 'nothing' : 'The membrane lets diffusion happen [$mark].';
    };
    final c = chat(model);
    addTearDown(c.dispose);
    await c.ask('What does the membrane let happen?');
    final answer = c.messages.last;
    expect({for (final k in answer.known) if (ids.containsValue(k.noteId)) k.mark}, hasLength(2));
    expect(answer.check!.sources.single.mark.noteId, ids['diffusion']);
  });

  test('with other sources next to the open note, the page the person is on and what they selected are given', () async {
    final model = FakeModel('ok');
    final c = AssistantChat(
      ai: AiService(providers: [model]),
      index: () async => DocumentIndex(const [DocChunk('Page 1', 0, 'First page.'), DocChunk('Page 2', 1, 'Zirconium is on this one.')]),
      whereAmI: () => const NoteContext(title: 'Biology', page: 1, pageCount: 2, selected: 'the chosen words'),
      scoping: ScopeSource(repo, knowledge, ScopeItem(ScopeKind.here, id: biology)),
    );
    addTearDown(c.dispose);
    c.scope = ChatScope([ScopeItem(ScopeKind.here, id: biology), ScopeItem(ScopeKind.note, id: law, title: 'Contract law')]);
    await c.ask('What does this page say?');
    expect(_sent(model.prompts.last), allOf(contains('Zirconium'), contains('the chosen words'), contains('page 2')));
    expect(c.messages.last.known.first.page, 1);
    // (the open note is no source any more: nothing of it is sent)
    c.scope = ChatScope([ScopeItem(ScopeKind.here, id: biology, on: false), ScopeItem(ScopeKind.note, id: law, title: 'Contract law')]);
    await c.ask('What does this page say?');
    expect(model.prompts.last.user, isNot(anyOf(contains('Zirconium'), contains('the chosen words'))));
  });

  test('a locked note never contributes', () async {
    await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [law]);
    expect(await const ChatScope([ScopeItem(ScopeKind.all)]).notes(repo), {biology});
    expect(await ChatScope([ScopeItem(ScopeKind.note, id: law)]).notes(repo), isEmpty);
    final model = FakeModel('ok');
    final c = chat(model);
    addTearDown(c.dispose);
    await c.ask('What is said about the energy of a cell?');
    expect(_sent(model.prompts.last), isNot(contains('prison')));
  });

  test('the sources are kept with the conversation, and one kept without them loads', () async {
    String? kept;
    final first = chat(FakeModel('ok'), load: () => kept, save: (json) => kept = json);
    addTearDown(first.dispose);
    await first.ask('What is said about the energy of a cell?');
    expect(jsonDecode(kept!), isA<List>(), reason: 'as it always was while the sources are not changed');

    first.scope = scienceOnly();
    final again = chat(FakeModel('ok'), load: () => kept, save: (json) => kept = json);
    addTearDown(again.dispose);
    await again.restoreChat();
    expect(again.scope!.sameAs(scienceOnly()), isTrue);
    expect(again.messages, hasLength(2));
    again.clear();
    expect((jsonDecode(kept!) as Map)['m'], isEmpty, reason: 'a new conversation keeps the sources');

    final old = chat(FakeModel('ok'), load: () => jsonEncode([{'u': true, 't': 'q'}, {'u': false, 't': 'a'}]));
    addTearDown(old.dispose);
    await old.restoreChat();
    expect(old.messages, hasLength(2));
    expect(old.scope!.sameAs(const ChatScope([ScopeItem(ScopeKind.all)])), isTrue);
  });

  test('what is made from a course is kept with it, lists its sources and is not shown once one is locked', () async {
    final noteAi = NoteAi(repo, AiService(providers: [FakeModel('A summary of the cell.')]));
    await noteAi.makeFromSources(NoteAiKind.summary, await scienceOnly().notes(repo), course: folder);
    final made = (await noteAi.madeFromSources(course: folder)).single;
    expect(made.content, 'A summary of the cell.');
    expect(made.sources, {biology: 'Biology'});
    expect((await repo.cited.citing(biology)).single.madeKind, 'course');

    final locks = NoteLockService(repo, NoteFileService(repo, supportDirectory: () async => dir), deviceAuth: NoDeviceAuth(), vault: MapVault(), iterations: 1000);
    await locks.lockEncrypted(biology, 'correct horse');
    expect(await noteAi.madeFromSources(course: folder), isEmpty);
    expect(await locks.unlock(biology, 'correct horse'), isTrue);
    expect((await noteAi.madeFromSources(course: folder)).single.content, 'A summary of the cell.');
    await locks.removeLock(biology);

    final back = await noteAi.removeMade(made);
    expect(await repo.cited.citing(biology), isEmpty);
    await back();
    expect(await repo.cited.citing(biology), hasLength(1));
  });

  test('what is made from several notes and kept with a note leaves its own summary alone', () async {
    final noteAi = NoteAi(repo, AiService(providers: [FakeModel('Both notes.')]));
    await noteAi.makeFromSources(NoteAiKind.studyGuide, {biology, law}, noteId: biology);
    expect(await noteAi.saved(biology, NoteAiKind.studyGuide), isNull);
    expect((await noteAi.madeFromSources(noteId: biology)).single.sources.keys, unorderedEquals([biology, law]));
    expect((await repo.cited.citing(law)).single.madeKind, 'course');
  });
}
