import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/chat_scope.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/note_ai.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/note_lookup.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/hidden_text.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';

import '../devicesync/harness.dart';
import '../note_sorting_test.dart' show FakeEmbedder;
import '../support/fake_model.dart';
import '../support/lock_fakes.dart';
import '../support/temp_dir.dart';

/// What says something of a locked note outside of it (see `HiddenText`): conversations, kept answers, and, on a device the lock comes to,
/// its cards.
void main() {
  setUpAll(AppDatabase.initFfi);

  const phrase = 'ZEBRAPHRASE', title = 'QUAGGATITLE';
  late Directory dir;
  late NoteRepository repo;
  late NoteLockService locks;

  setUp(() async {
    HiddenText.deviceKey = () async => Uint8List(32)..fillRange(0, 32, 7);
    dir = await Directory.systemTemp.createTemp('hidden_');
    repo = NoteRepository(await AppDatabase.open(path: '${dir.path}/notes.db'));
    locks = NoteLockService(repo, NoteFileService(repo, supportDirectory: () async => dir), deviceAuth: NoDeviceAuth(), vault: MapVault(), iterations: 1000);
  });
  tearDown(() => deleteTree(dir));

  /// Every row of every table, as text.
  Future<String> everything([NoteRepository? of]) async {
    final db = (of ?? repo).database;
    final out = StringBuffer();
    for (final t in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")) {
      for (final r in await db.query(t['name'] as String)) {
        out.writeln([for (final v in r.values) v is Uint8List ? latin1.decode(v) : '$v'].join('|'));
      }
    }
    return out.toString();
  }

  /// A question and its answer as a conversation keeps them; the answer drew on [notes].
  List<Map<String, Object?>> pair(String question, String answer, [List<String> notes = const []]) => [
        {'u': true, 't': question},
        {'u': false, 't': answer, if (notes.isNotEmpty) 'r': notes},
      ];

  Future<List<String>> texts(String key, [NoteRepository? of]) async {
    final kept = jsonDecode((await (of ?? repo).locks.hidden.loadChat(key)) ?? '[]');
    return [for (final m in (kept is Map ? kept['m'] : kept) as List) (m as Map)['t'] as String];
  }

  Future<String> note(String name, String text) async {
    final id = await repo.createNote(title: name);
    final n = (await repo.loadNote(id))!;
    n.textBoxes[0] = [TextBoxWidgetModel(id: 't$id', position: const Offset(10, 10), initialText: text)];
    await repo.saveNote(n);
    return id;
  }

  test('locking a note takes what other conversations, kept answers and cards say of it, and opening it puts all back', () async {
    final a = await note(title, '$phrase is what the diary says');
    final b = await note('Other', 'ADDEDBYHAND, put here by the person');
    final cards = CardRepository(repo.database);
    final card = (await cards.insertNew(a, [const Flashcard('$phrase front', '$phrase back')], now: DateTime(2026))).single;
    await cards.review((await cards.byIds([card]))[card]!, Recall.good, now: DateTime(2026, 1, 2));
    for (final key in ['assistant_chat:$b', 'assistant_chat:course:f1']) {
      await repo.locks.hidden.saveChat(key, jsonEncode([...pair('open question', 'open answer', [b]), ...pair('asked $phrase', 'told $phrase', [a, b])]));
    }
    // (the sources chosen for a conversation name the note, and a citation names it without the answer being said to draw on it)
    await repo.locks.hidden.saveChat('assistant_chat:all', jsonEncode({
      's': [{'k': 'note', 'i': a, 't': title}],
      'm': [{'u': true, 't': 'q'}, {'u': false, 't': phrase, 'c': {'s': [{'k': {'m': '$title - p. 1', 't': title, 'n': a}}], 'd': phrase}}],
    }));
    await keepMade(repo, 'saved', '$phrase kept', [CitedPlace(a), CitedPlace(b)], noteId: b);
    // (as an earlier version kept an answer that cited another note)
    await repo.ai.put(NoteAiRow(noteId: b, kind: 'saved', key: '1', content: '$phrase from before', createdAt: DateTime(2026), cites: [CitedPlace(a)]));

    await locks.lockWithPasscode(a, '1234');
    await locks.seal(a);
    final left = await everything();
    expect(left, isNot(contains(phrase)));
    expect(left, isNot(contains(title)));
    expect(left, contains('ADDEDBYHAND'));
    expect(await texts('assistant_chat:$b'), ['open question', 'open answer', '', '']);
    expect(await texts('assistant_chat:all'), ['', '']);

    // the conversation goes on while the note is away
    final kept = jsonDecode((await repo.locks.hidden.loadChat('assistant_chat:$b'))!) as List;
    await repo.locks.hidden.saveChat('assistant_chat:$b', jsonEncode([...kept, ...pair('later question', 'later answer', [b])]));

    expect(await locks.unlock(a, '1234'), isTrue);
    expect(await texts('assistant_chat:$b'), ['open question', 'open answer', 'asked $phrase', 'told $phrase', 'later question', 'later answer']);
    expect(await texts('assistant_chat:course:f1'), ['open question', 'open answer', 'asked $phrase', 'told $phrase']);
    expect(await texts('assistant_chat:all'), ['q', phrase]);
    expect(await repo.locks.hidden.loadChat('assistant_chat:all'), contains(title));
    expect((await cards.all()).single.schedule.reps, 1);
    expect(await repo.database.query('review_log'), hasLength(1));
    expect(await everything(), contains('$phrase kept'));
    expect(await everything(), contains('$phrase from before'));
  });

  test('what was hidden is back once the note was opened, also when the note is gone before the conversation is looked at', () async {
    final a = await note('A', 'a');
    await repo.locks.hidden.saveChat('assistant_chat:all', jsonEncode(pair('q', phrase, [a])));
    await locks.lockEncrypted(a, 'correct horse');
    expect(await locks.unlock(a, 'correct horse'), isTrue);
    expect(await locks.removeLock(a), isTrue);
    await repo.deleteNote(a);
    expect(await texts('assistant_chat:all'), ['q', phrase]);
  });

  test('a plain question in a chat of all notes still counts as drawing on the note in front', () async {
    final a = await note(title, 'diary');
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    final chat = AssistantChat(
      ai: AiService(providers: [FakeModel('answered')]),
      index: () async => DocumentIndex(const [DocChunk('Page 1', 0, 'diary')]),
      scoping: ScopeSource(repo, knowledge, ScopeItem(ScopeKind.here, id: a)),
    );
    addTearDown(chat.dispose);
    chat.scope = ChatScope(const [ScopeItem(ScopeKind.all)]);
    await chat.ask('what does it say?', plain: true);
    expect(chat.messages.last.drew, {a});
  });

  test('a conversation that is open when the note is locked neither sends nor keeps what it said of it', () async {
    final a = await note(title, 'diary'), b = await note('Other', 'other');
    final model = FakeModel('$phrase answered');
    final key = 'assistant_chat:$b';
    final chat = AssistantChat(
      ai: AiService(providers: [model]),
      index: () async => DocumentIndex(const [DocChunk('Page 1', 0, 'other')]),
      loadChat: () => repo.locks.hidden.loadChat(key),
      saveChat: (json) => repo.locks.hidden.saveChat(key, json),
      seal: repo.locks.hidden.seal(key),
    );
    addTearDown(chat.dispose);
    await chat.ask('what does it say?', refs: [NoteRef(a, title)]);
    expect(chat.messages.last.text, '$phrase answered');

    await locks.lockEncrypted(a, 'correct horse');
    model.answer = 'nothing';
    await chat.ask('and now?');
    final sent = model.prompts.last;
    expect([sent.system, sent.user, for (final t in sent.history) t.text].join(' '), isNot(contains(phrase)));
    expect(chat.messages.first.hidden, isNotNull);
    expect([for (final m in chat.messages) m.text], ['', '', 'and now?', 'nothing']);
    expect(await texts(key), ['', '', 'and now?', 'nothing']);
    expect(await everything(), isNot(contains(phrase)));

    expect(await locks.unlock(a, 'correct horse'), isTrue);
    for (var i = 0; i < 200 && chat.messages.first.hidden != null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(chat.messages[1].text, '$phrase answered');
  });

  test('an answer that drew on two locked notes stays away until both are open', () async {
    final a = await note('A', 'a'), c = await note('C', 'c');
    await repo.locks.hidden.saveChat('assistant_chat:all', jsonEncode(pair('q', phrase, [a, c])));
    await locks.lockEncrypted(a, 'correct horse');
    await locks.lockEncrypted(c, 'battery staple');
    for (final (first, one, second, two) in [(a, 'correct horse', c, 'battery staple'), (c, 'battery staple', a, 'correct horse')]) {
      expect(await locks.unlock(first, one), isTrue);
      expect(await texts('assistant_chat:all'), ['', '']);
      expect(await everything(), isNot(contains(phrase)));
      expect(await locks.unlock(second, two), isTrue);
      expect(await texts('assistant_chat:all'), ['q', phrase]);
      await locks.sealAll();
      expect(await everything(), isNot(contains(phrase)));
    }
  });

  test('a note locked before the upgrade: the next start takes what was left elsewhere', () async {
    final a = await note('A', 'a');
    await locks.lockEncrypted(a, 'correct horse');
    // (as an earlier version left it)
    await repo.settings.set('assistant_chat:all', jsonEncode(pair('q', phrase, [a])));
    await repo.database.insert('mastery_log', {'id': 'm1', 'note_id': a, 'page': 0, 'at': 1, 'score': 0.5, 'kind': 'quiz', 'ref': '$phrase question'});

    await locks.startup();
    expect(await everything(), isNot(contains(phrase)));
    expect(await locks.unlock(a, 'correct horse'), isTrue);
    expect(await texts('assistant_chat:all'), ['q', phrase]);
  });

  test('deleting the locked note for good shows nothing of it, and clearing a conversation keeps what was hidden in it gone', () async {
    final a = await note('A', 'a');
    for (final key in ['assistant_chat:all', 'assistant_chat:course:f1']) {
      await repo.locks.hidden.saveChat(key, jsonEncode(pair('q', phrase, [a])));
    }
    await locks.lockEncrypted(a, 'correct horse');
    await repo.locks.hidden.saveChat('assistant_chat:course:f1', null);
    await repo.deleteNote(a);
    await locks.startup();
    expect(await texts('assistant_chat:all'), ['', '']);
    // (the placeholders no longer say that it comes back)
    expect(await repo.locks.hidden.loadChat('assistant_chat:all'), contains('"g":true'));
    expect(await texts('assistant_chat:course:f1'), isEmpty);
    expect(await everything(), isNot(contains(phrase)));
    // (the one envelope that a conversation still has a place for is kept)
    expect(await repo.settings.allWhere((k) => k.startsWith(HiddenText.messagePrefix)), hasLength(1));
  });

  test('a device the lock comes to puts away its cards and messages, and they come back there when the note is opened', () async {
    final secret = SyncSecret.create(Random(5));
    final room = (await secret.roomKeys()).room;
    final one = await Device.create('Laptop', dir, profileId: 'aaaaaaaaaaaaaaaa'), two = await Device.create('Tablet', dir, profileId: 'aaaaaaaaaaaaaaaa');
    addTearDown(() async {
      await one.db.close();
      await two.db.close();
    });
    for (final d in [one, two]) {
      for (final o in [one, two]) {
        await d.book.add(PairedDevice(id: o.identity.id, name: o.name, publicKey: o.identity.publicKey, addedAt: 1));
      }
    }
    final first = NoteLockService(one.repo, one.files, deviceAuth: NoDeviceAuth(), vault: MapVault(), iterations: 1000);
    final second = NoteLockService(two.repo, two.files, deviceAuth: NoDeviceAuth(), vault: MapVault(), iterations: 1000);
    Future<void> meet() async {
      final (c1, c2) = await pipe();
      final r = await Future.wait([one.session(c1, secret, room).run(), two.session(c2, secret, room).run()]);
      expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
    }

    final a = await one.note('Diary', 'dear diary');
    final card = (await CardRepository(one.db).insertNew(a, [const Flashcard('$phrase front', 'back')], now: DateTime(2026))).single;
    await meet();
    final there = CardRepository(two.db);
    await there.review((await there.byIds([card]))[card]!, Recall.good, now: DateTime(2026, 1, 2));
    for (final d in [one, two]) {
      await d.repo.locks.hidden.saveChat('assistant_chat:all', jsonEncode(pair('q ${d.name}', phrase, [a])));
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await first.lockEncrypted(a, 'pw');
    await meet();
    expect(await everything(two.repo), isNot(contains(phrase)));
    expect(await there.all(), isEmpty);

    expect(await second.unlock(a, 'pw'), isTrue);
    expect((await there.all()).single.schedule.reps, 1);
    expect(await texts('assistant_chat:all', two.repo), ['q Tablet', phrase]);
    // the tablet writes the block anew: the laptop still has its own messages
    await two.edit(a, 'written on the tablet');
    await second.seal(a);
    await meet();
    expect(await everything(one.repo), isNot(contains(phrase)));
    expect(await first.unlock(a, 'pw'), isTrue);
    expect(await texts('assistant_chat:all', one.repo), ['q Laptop', phrase]);
  });
}
