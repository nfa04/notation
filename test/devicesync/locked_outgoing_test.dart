import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/core/deck_keys.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/knowledge_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notes/review/deck_share.dart';
import 'package:notes/review/quiz.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../support/temp_dir.dart';
import 'harness.dart';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _NoDevice implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> authenticate(String reason) async => false;
}

/// Study content of a locked note travels only in its sealed lock, whether the note is open or put away. Every word of it here has
/// SECRET in it.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late SyncSecret secret;
  late String room;
  late Device a, b;
  late NoteLockService la, lb;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lockedoutgoing_');
    secret = SyncSecret.create(Random(3));
    room = (await secret.roomKeys()).room;
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final o in [a, b]) {
        await d.book.add(PairedDevice(id: o.identity.id, name: o.name, publicKey: o.identity.publicKey, addedAt: 1));
      }
    }
    la = NoteLockService(a.repo, a.files, deviceAuth: _NoDevice(), vault: _Vault(), iterations: 1000);
    lb = NoteLockService(b.repo, b.files, deviceAuth: _NoDevice(), vault: _Vault(), iterations: 1000);
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  Future<void> meet() async {
    final (c1, c2) = await pipe();
    final r = await Future.wait([a.session(c1, secret, room).run(), b.session(c2, secret, room).run()]);
    expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
  }

  /// A note with something made from it in every place study content is kept.
  Future<({String note, String graph, String picture})> make() async {
    final note = await a.note('Diary', 'SECRETTEXT');
    final cards = CardRepository(a.db), learning = LearningRepository(a.db), quizzes = QuizRepository(learning);
    final png = Uint8List.fromList(utf8.encode('SECRETPICTURE'));
    final picture = await cards.putPicture(png, width: 2, height: 2);
    final card = (await cards.insertNew(note, [Flashcard('SECRETFRONT', 'SECRETBACK', media: {'picture': picture})], now: DateTime(2026))).single;
    final other = (await cards.insertNew('graph', [const Flashcard('open front', 'open back')], now: DateTime(2026))).single;
    await a.repo.cited.put('card', other, [CitedPlace(note, page: 0)]);
    final own = await quizzes.create(name: 'SECRETNAME', questions: [QuizItem(type: QuizType.free, prompt: 'SECRETPROMPT', answer: 'SECRETANSWER', noteId: note)]);
    final question = (await quizzes.load(own))!.questions.single.id;
    await quizzes.addAttempt(own, QuizAttempt(at: DateTime(2026), answers: [QuizAnswer(questionId: question, correct: false, answer: 'SECRETTYPED')]));
    await quizzes.create(name: 'Mixed', questions: [
      QuizItem(type: QuizType.free, prompt: 'SECRETOTHER', answer: 'x', noteId: note),
      const QuizItem(type: QuizType.free, prompt: 'open question', answer: 'y'),
    ]);
    await learning.putCoach(note, 'page', {'said': 'SECRETCOACH'}, id: 'c1');
    final knowledge = KnowledgeRepository(a.db);
    final payload = KnowledgeGraph(
      mode: 'facts',
      builtAt: DateTime(2026),
      nodes: [
        GraphNode(id: '1', kind: GraphNodeKind.fact, label: 'SECRETLABEL', detail: 'SECRETSENTENCE', noteId: note, cluster: 0),
        GraphNode(id: '2', kind: GraphNodeKind.fact, label: 'open', detail: 'open fact', noteId: 'elsewhere', cluster: 0),
      ],
      edges: const [],
      clusters: const [GraphCluster(0, 'Topic', 2)],
    ).encode();
    final graphId = await knowledge.saveGraph(name: 'G', mode: 'facts', folderId: null, payload: payload);
    final graph = (await knowledge.graphUid(graphId))!;
    await learning.put('g:$graph', 'gpatch', {'a': {'t': 'fact', 'id': '1', 'n': note, 's': 'SECRETSENTENCE'}, 'detail': 'SECRETEDIT'}, id: 'e1');
    await a.db.insert('mastery_log', {'id': 'm1', 'note_id': note, 'page': 0, 'at': 1, 'score': 1.0, 'kind': 'quiz', 'ref': 'SECRETREF'});
    await a.settings.set('quote_headings:$note', jsonEncode({'m1': 'SECRETHEADING'}));
    await a.settings.set('quote_text:$note/m1', 'SECRETQUOTE');
    await a.settings.set('mock_exam:e1', jsonEncode({'id': 'e1', 'title': 'Exam', 'min': 10, 'cards': ['x1', card], 'answers': {'x1': 'SECRETEXAMANSWER', card: 'SECRETBAREANSWER'}, 'q': {'x1': {'src': note, 'f': 'SECRETEXAM', 'b': 'b', 'k': 'basic'}}}));
    await a.settings.set('study_plan:p', jsonEncode({
      'v': 2,
      'id': 'p',
      'name': 'Plan',
      'exam': '2030-02-01',
      'units': [{'id': 'u1', 'note': note, 'title': 'SECRETUNIT', 'min': 30, 'sec': ['SECRETSECTION']}],
      'sessions': [{'start': '2030-01-01T16:00:00.000', 'min': 30, 'items': <Object?>[], 'title': 'Plan: SECRETUNIT'}],
      'material': {'u1': {'points': ['SECRETPOINT'], 'cards': 0}},
    }));
    final share = DeckShare(a.db, a.settings);
    await share.publish(note, 'folder');
    expect((await share.refreshPublished('folder', owner: 'me')), hasLength(1));
    return (note: note, graph: graph, picture: picture);
  }

  /// Everything the library hands over to be sent, as text.
  Future<String> sent() async {
    final library = a.library;
    final m = await library.manifest();
    final out = StringBuffer(jsonEncode(m.toJson()));
    for (final source in m.cards!.keys.toList()..add((await a.db.query('notes')).first['id'] as String)) {
      out.write(jsonEncode(await library.deckFor(source)));
    }
    for (final grp in m.learn!.keys) {
      out.write(jsonEncode(await library.learnRowsFor(grp)));
    }
    for (final note in m.mastery!.keys) {
      out.write(jsonEncode(await library.evidenceFor(note)));
    }
    for (final g in m.graphs) {
      out.write((await library.graphFor(g.uid))!.payload);
    }
    for (final s in m.settings) {
      out.write((await library.settingValue(s.key))?.value);
    }
    for (final id in await library.picturesToSend(await library.cards.pictureIds())) {
      out.write(utf8.decode((await library.cards.picture(id))!.png));
    }
    return out.toString();
  }

  for (final (name, away) in [('open', false), ('put away', true)]) {
    test('nothing made from a locked note that is $name is handed over to be sent', () async {
      final m = await make();
      expect(await sent(), contains('SECRET'));
      await la.lockWithPasscode(m.note, '1234');
      if (away) await la.seal(m.note);

      final out = await sent();
      expect(out, isNot(contains('SECRET')));
      expect(out, contains('open front'));
      expect(out, contains('open question'));
      final manifest = await a.library.manifest();
      expect(manifest.cards!.keys, ['graph']);
      expect(manifest.cardPictures, isEmpty);
      expect(manifest.settings.map((s) => s.key), isNot(anyElement(startsWith('quote_'))));
      expect(manifest.settings.map((s) => s.key), isNot(contains('deckshare:${deckBundleId(m.note)}')));
      expect(jsonEncode(await a.library.deckFor('graph')), isNot(contains(m.note)));
      expect(await a.library.settingValue('quote_text:${m.note}/m1'), isNull);
      // (leaving it out deletes nothing)
      expect(manifest.tombs.where((t) => t.kind == 'card'), isEmpty);
      if (!away) expect((await CardRepository(a.db).all()).length, 2);
    });
  }

  FolderSync folderOf(Device d, MemoryCloudFolder memory, FolderLayout layout) => FolderSync(
        folder: memory,
        library: d.library,
        book: d.book,
        settings: d.settings,
        deviceId: d.identity.id,
        deviceName: d.name,
        key: secret.cloudKey,
        encrypted: false,
        layout: layout,
      );

  String readable(MemoryCloudFolder memory) => [for (final f in memory.files.entries) '${f.key} ${utf8.decode(f.value, allowMalformed: true)}'].join('\n');

  for (final layout in FolderLayout.values) {
    test('a folder that is not sealed (${layout.name}) holds nothing of a locked open note, also not what was put there before', () async {
      final m = await make();
      final memory = MemoryCloudFolder();
      expect((await folderOf(a, memory, layout).run()).problems, isEmpty);
      for (final word in ['SECRETFRONT', 'SECRETPROMPT', 'SECRETSENTENCE', 'SECRETREF', 'SECRETQUOTE', 'SECRETEXAM', 'SECRETPOINT', 'SECRETCOACH', 'SECRETPICTURE']) {
        expect(readable(memory), contains(word));
      }

      await la.lockWithPasscode(m.note, '1234');
      expect((await folderOf(a, memory, layout).run()).problems, isEmpty);
      expect(readable(memory), isNot(contains('SECRET')));
      expect(readable(memory), contains('open question'));
      // and the next run finds nothing more to do
      final writes = memory.writes;
      expect((await folderOf(a, memory, layout).run()).problems, isEmpty);
      expect(memory.writes, writes);
    });
  }

  test('an exam of which one device keeps a part back settles: its versions do not count up at every sync', () async {
    final note = await a.repo.createNote(title: 'N');
    const key = 'mock_exam:r';
    final first = jsonEncode({'id': 'r', 'cards': ['c0', 'c1', 'c2'], 'q': {'c0': {'src': note}, 'c1': {'src': 'open'}, 'c2': {'src': 'open'}}});
    for (final d in [a, b]) {
      await d.settings.set(key, first);
    }
    // the tablet had the exam with everything before the note was locked on the laptop
    await a.db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [note]);
    Future<void> take(Device to, Device from) async => to.library.applySetting((await from.library.settingValue(key))!);
    Future<List<int>> versions() async => [for (final d in [a, b]) (await d.settings.versioned(key))!.hlc];
    Future<void> rounds() async {
      for (var i = 0; i < 3; i++) {
        await take(a, b);
        await take(b, a);
      }
    }

    final random = Random(7);
    for (var run = 0; run < 20; run++) {
      for (var step = 0; step < 8; step++) {
        final d = random.nextBool() ? a : b;
        if (random.nextInt(3) == 0) {
          await take(d, d == a ? b : a);
          continue;
        }
        final exam = (jsonDecode((await d.settings.get(key))!) as Map).cast<String, Object?>()..remove('_c');
        final answers = {...?(exam['answers'] as Map?)};
        final card = 'c${random.nextInt(3)}';
        switch (random.nextInt(3)) {
          case 0:
            answers[card] = 'v$run.$step';
          case 1:
            answers.remove(card);
          default:
            exam['title'] = 't$run.$step';
        }
        answers.isEmpty ? exam.remove('answers') : exam['answers'] = answers;
        await d.settings.set(key, jsonEncode(exam));
      }
      await rounds();
      final settled = await versions();
      await rounds();
      expect(await versions(), settled, reason: 'run $run');
      // what both give each other is the same on both
      final kept = [for (final d in [a, b]) jsonDecode((await d.settings.get(key))!) as Map];
      expect(kept[0]['title'], kept[1]['title'], reason: 'run $run');
      for (final card in ['c1', 'c2']) {
        expect((kept[0]['answers'] as Map?)?[card], (kept[1]['answers'] as Map?)?[card], reason: 'run $run, $card');
      }
    }
  });

  test('the content reaches the other device in the lock, also what is made while the note is open', () async {
    final m = await make();
    await la.lockWithPasscode(m.note, '1234');
    await meet();
    final onB = CardRepository(b.db);
    Future<String> plainOnB() async => jsonEncode([for (final t in ['review_cards', 'learning_items', 'settings', 'saved_graphs', 'mastery_log']) await b.db.query(t)]);
    expect(await plainOnB(), isNot(contains('SECRET')));

    expect(await lb.unlock(m.note, '1234'), isTrue);
    expect([for (final c in await onB.all()) c.card.front], containsAll(['SECRETFRONT', 'open front']));
    expect(await b.settings.get('mock_exam:e1'), contains('SECRETEXAM'));
    expect(await b.settings.get('quote_text:${m.note}/m1'), 'SECRETQUOTE');
    expect(await onB.picture(m.picture), utf8.encode('SECRETPICTURE'));
    final version = (await b.db.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [m.note])).single['hlc'];
    await lb.seal(m.note);
    expect((await b.db.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [m.note])).single['hlc'], version, reason: 'opened and put away is no edit');
    await meet();

    // a card made on the laptop while the note is open: no save of the note, it arrives all the same
    await CardRepository(a.db).insertNew(m.note, [const Flashcard('SECRETLATER', 'b')], now: DateTime(2026, 2));
    await meet();
    expect(await plainOnB(), isNot(contains('SECRET')));
    expect(await lb.unlock(m.note, '1234'), isTrue);
    expect([for (final c in await onB.all()) c.card.front], contains('SECRETLATER'));

    // a change of the exam on the tablet does not take the laptop's own questions away
    await lb.seal(m.note);
    final exam = (jsonDecode((await b.settings.get('mock_exam:e1'))!) as Map)..['title'] = 'Exam again';
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await b.settings.set('mock_exam:e1', jsonEncode(exam));
    await meet();
    expect(await a.settings.get('mock_exam:e1'), allOf(contains('Exam again'), contains('SECRETEXAM'), contains('SECRETEXAMANSWER'), contains('SECRETBAREANSWER')));

    // and nothing is left to take, on either side
    await meet();
    for (final (from, to) in [(a, b), (b, a)]) {
      final plan = await to.library.plan(from.identity.id, to.identity.id, await from.library.manifest());
      // (one by one: inside a record a matcher is only a value, which nothing equals)
      for (final left in <Iterable<Object?>>[plan.notes.keys, plan.cardDecks, plan.settings, plan.learnGroups]) {
        expect(left, isEmpty);
      }
    }
  });
}
