import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/note_ai.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/knowledge_repository.dart';
import 'package:notes/data/locked_study.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/sync/caldav_remote.dart';
import 'package:notes/review/study_generate.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_schedule.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/card_sync.dart';
import 'package:notes/data/learning_sync.dart';
import 'package:notes/core/fsrs.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notes/review/quiz.dart';
import '../fake_study_calendar.dart';
import '../support/fake_model.dart';
import '../support/temp_dir.dart';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _Device implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> authenticate(String reason) async => false;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late NoteRepository repo;
  late NoteLockService locks;
  late CardRepository cards;
  late QuizRepository quizzes;
  late SettingsRepository settings;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lockstudy');
    final db = await AppDatabase.open(path: '${dir.path}/notes.db');
    repo = NoteRepository(db);
    locks = NoteLockService(repo, NoteFileService(repo, supportDirectory: () async => dir), deviceAuth: _Device(), vault: _Vault(), iterations: 1000);
    cards = CardRepository(db);
    quizzes = QuizRepository(LearningRepository(db));
    settings = SettingsRepository(db);
  });
  tearDown(() => deleteTree(dir));

  /// Everything the database holds in plain of the tables study content is kept in.
  Future<String> plain() async => jsonEncode([
        for (final t in ['review_cards', 'learning_items', 'settings', 'locked_study']) await cards.database.query(t),
      ]);

  Future<({String note, String card, String own, String mixed})> make() async {
    final note = await repo.createNote(title: 'Diary');
    final card = (await cards.insertNew(note, [const Flashcard('SECRETFRONT', 'SECRETBACK')], now: DateTime(2026))).single;
    final own = await quizzes.create(name: 'SECRETNAME', questions: [QuizItem(type: QuizType.free, prompt: 'SECRETPROMPT', answer: 'SECRETANSWER', noteId: note)]);
    final mixed = await quizzes.create(name: 'Mixed', questions: [
      QuizItem(type: QuizType.free, prompt: 'SECRETOTHER', answer: 'x', noteId: note),
      const QuizItem(type: QuizType.free, prompt: 'open question', answer: 'y'),
    ]);
    final q = (await quizzes.load(own))!.questions.single.id;
    await quizzes.addAttempt(own, QuizAttempt(at: DateTime(2026), answers: [QuizAnswer(questionId: q, correct: false, answer: 'SECRETTYPED')]));
    await settings.set('mock_exam:e1', jsonEncode({'id': 'e1', 'title': 'Exam', 'min': 10, 'cards': ['m1', card], 'answers': {'m1': 'SECRETEXAMANSWER', card: 'SECRETBAREANSWER'}, 'q': {'m1': {'src': note, 'f': 'SECRETEXAM', 'b': 'b', 'k': 'basic'}}}));
    return (note: note, card: card, own: own, mixed: mixed);
  }

  test('putting a locked note away takes its cards and quiz questions into the block, and opening it brings them back', () async {
    final m = await make();
    await locks.lockWithPasscode(m.note, '1234');
    await locks.seal(m.note);

    expect(await plain(), isNot(contains('SECRET')));
    expect(await cards.all(), isEmpty);
    expect(await quizzes.load(m.own), isNull);
    expect((await quizzes.load(m.mixed))!.questions.single.prompt, 'open question');
    expect(latin1.decode((await repo.locks.lockRow(m.note))!.data!), isNot(contains('SECRET')));

    expect(await locks.unlock(m.note, '1234'), isTrue);
    expect((await cards.all()).single.card.front, 'SECRETFRONT');
    final own = (await quizzes.load(m.own))!;
    expect((own.quiz.name, own.questions.single.prompt, own.attempts.single.answers.single.answer), ('SECRETNAME', 'SECRETPROMPT', 'SECRETTYPED'));
    expect((await quizzes.load(m.mixed))!.questions, hasLength(2));
    // (the answer typed to the card goes too, though the exam keeps no question for it)
    expect(await settings.get('mock_exam:e1'), allOf(contains('SECRETEXAM'), contains('SECRETEXAMANSWER'), contains('SECRETBAREANSWER')));

    // a second round, with a card made while it was open: the note counts as changed, so that other devices take the new block
    final before = (await repo.noteTimes(m.note))!.edited;
    await cards.insertNew(m.note, [const Flashcard('SECRETNEW', 'b')], now: DateTime(2026));
    await locks.seal(m.note);
    expect((await repo.noteTimes(m.note))!.edited.isAfter(before), isTrue);
    expect(await plain(), isNot(contains('SECRET')));
    expect(await locks.unlock(m.note, '1234'), isTrue);
    expect(await cards.all(), hasLength(2));
  });

  test('while the note is put away, nothing made from it is taken in from another device', () async {
    final m = await make();
    final cardSync = CardSync(cards.database, scheduler: () async => Fsrs());
    final learnSync = LearningSync(cards.database);
    final deck = await cardSync.deck(m.note);
    final own = await learnSync.rows('q:${m.own}');
    await locks.lockEncrypted(m.note, 'correct horse');

    expect(await cardSync.applyDeck(m.note, deck), 0);
    expect(await learnSync.applyRows('q:${m.own}', own), 0);
    expect(await plain(), isNot(contains('SECRET')));

    // a removal holds nothing and is taken: the question stays removed when the note is opened
    final question = own.firstWhere((r) => r['kind'] == 'question');
    expect(await learnSync.applyRows('q:${m.own}', [{...question, 'data': <String, Object?>{}, 'removed': 1, 'hlc': (question['hlc'] as int) + 1}]), 1);
    expect(await locks.unlock(m.note, 'correct horse'), isTrue);
    expect((await quizzes.load(m.own))!.questions, isEmpty);
  });

  test('a note left open when the app stopped: what its block holds is taken out, what changed since stays', () async {
    final m = await make();
    await locks.lockWithPasscode(m.note, '1234');
    await cards.insertNew(m.note, [const Flashcard('later card', 'b')], now: DateTime(2026));

    await repo.locks.purgeLeftOpen();
    expect([for (final c in await cards.all()) c.card.front], ['later card']);
    expect(await plain(), isNot(contains('SECRET')));
  });

  for (final earlier in [false, true]) {
    test('the order of the fields of an exam question does not count${earlier ? ', nor against a digest written when it did' : ''}', () async {
      final m = await make();
      await locks.lockWithPasscode(m.note, '1234');
      final db = cards.database;
      final exam = (jsonDecode((await settings.get('mock_exam:e1'))!) as Map).cast<String, Object?>();
      final questions = (exam['q'] as Map).cast<String, Object?>();
      final answers = exam['answers'] as Map;
      if (earlier) {
        for (final MapEntry(key: card, value: q) in questions.entries) {
          final part = {'q': q, if (answers[card] != null) 'a': answers[card]};
          await db.update('locked_study', {'hash': sha1.convert(utf8.encode(jsonEncode(part))).toString()}, where: "kind = 'exam' AND id = ?", whereArgs: ['e1/$card']);
        }
      } else {
        exam['q'] = {for (final MapEntry(key: card, value: q) in questions.entries) card: Map.fromEntries((q as Map).entries.toList().reversed)};
        await settings.set('mock_exam:e1', jsonEncode(exam));
      }
      expect(await repo.locks.study.stale(m.note), isFalse);
      await repo.locks.purgeLeftOpen();
      expect(await plain(), isNot(contains('SECRET')));
    });
  }

  test('who leaves a note while its lock is being set waits for it, and then it is put away', () async {
    final m = await make();
    final locking = locks.lockWithPasscode(m.note, '1234');
    expect(locks.isOpen(m.note), isFalse);
    await locks.underWay(m.note);
    expect(locks.isOpen(m.note), isTrue);
    await locking;
    await locks.seal(m.note);
    expect(locks.underWay(m.note), isNull);

    final other = await repo.createNote(title: 'Other');
    final second = locks.lockWithPasscode(other, '1234');
    await locks.sealAll();
    await second;
    expect(locks.isOpen(other), isFalse);
  });

  /// Every row of every table, as text.
  Future<String> everything() async {
    final db = cards.database;
    final out = StringBuffer();
    for (final t in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")) {
      for (final r in await db.query(t['name'] as String)) {
        out.writeln([for (final v in r.values) v is Uint8List ? latin1.decode(v) : '$v'].join('|'));
      }
    }
    return out.toString();
  }

  /// A summary made from a note "A" and a note "Secret", kept with A.
  Future<({String a, String secret, NoteAi ai})> madeFromTwo() async {
    final a = await repo.createNote(title: 'A'), secret = await repo.createNote(title: 'Secret');
    for (final id in [a, secret]) {
      final n = (await repo.loadNote(id))!;
      n.textBoxes[0] = [TextBoxWidgetModel(id: 't$id', position: const Offset(10, 10), initialText: 'Something about cells.')];
      await repo.saveNote(n);
    }
    final ai = NoteAi(repo, AiService(providers: [FakeModel('HIDDENSUMMARY of both.')]));
    await ai.makeFromSources(NoteAiKind.summary, {a, secret}, noteId: a);
    return (a: a, secret: secret, ai: ai);
  }

  Future<Map<String, String>?> sourcesOf(NoteAi ai, String note) async => (await ai.madeFromSources(noteId: note)).singleOrNull?.sources;

  test('what is kept with a note and drew on a locked one goes into its block, out of every table, and comes back', () async {
    final m = await madeFromTwo();
    await locks.lockWithPasscode(m.secret, '1234');
    await locks.seal(m.secret);
    expect(await everything(), isNot(contains('HIDDENSUMMARY')));
    expect(await m.ai.madeFromSources(noteId: m.a), isEmpty);

    expect(await locks.unlock(m.secret, '1234'), isTrue);
    expect(await sourcesOf(m.ai, m.a), {m.a: 'A', m.secret: 'Secret'});
    expect((await repo.cited.citing(m.secret)).single.madeKind, 'course');
  });

  test('locking the note it is kept with takes it out too', () async {
    final m = await madeFromTwo();
    await locks.lockEncrypted(m.a, 'correct horse');
    expect(await everything(), isNot(contains('HIDDENSUMMARY')));
    expect(await locks.unlock(m.a, 'correct horse'), isTrue);
    expect(await sourcesOf(m.ai, m.a), hasLength(2));
  });

  for (final (name, first, second) in [('the one locked first', true, false), ('the one locked last', false, true)]) {
    test('with two locked sources, opening $name does not bring it back, opening both does', () async {
      final m = await madeFromTwo();
      await locks.lockEncrypted(m.a, 'correct horse');
      await locks.lockEncrypted(m.secret, 'battery staple');
      final a = (id: m.a, phrase: 'correct horse'), secret = (id: m.secret, phrase: 'battery staple');
      final one = first ? a : secret, other = second ? a : secret;

      expect(await locks.unlock(one.id, one.phrase), isTrue);
      expect(await everything(), isNot(contains('HIDDENSUMMARY')));
      // (put away and opened again: the block still holds it)
      await locks.seal(one.id);
      expect(await locks.unlock(one.id, one.phrase), isTrue);
      expect(await everything(), isNot(contains('HIDDENSUMMARY')));

      expect(await locks.unlock(other.id, other.phrase), isTrue);
      expect(await sourcesOf(m.ai, m.a), {m.a: 'A', m.secret: 'Secret'});

      // and once more round
      await locks.sealAll();
      expect(await everything(), isNot(contains('HIDDENSUMMARY')));
      expect(await locks.unlock(other.id, other.phrase), isTrue);
      expect(await locks.unlock(one.id, one.phrase), isTrue);
      expect(await sourcesOf(m.ai, m.a), hasLength(2));
    });
  }

  test('two locks set while both notes are open lose nothing', () async {
    final m = await madeFromTwo();
    await locks.lockWithPasscode(m.a, '1111');
    await locks.lockWithPasscode(m.secret, '2222');
    await locks.seal(m.secret);
    await locks.seal(m.a);
    expect(await everything(), isNot(contains('HIDDENSUMMARY')));
    expect(await locks.unlock(m.a, '1111'), isTrue);
    expect(await everything(), isNot(contains('HIDDENSUMMARY')));
    expect(await locks.unlock(m.secret, '2222'), isTrue);
    expect(await sourcesOf(m.ai, m.a), hasLength(2));
  });

  test('what is kept with a note travels by sync and backup, and goes when the note is deleted for good', () async {
    final m = await madeFromTwo();
    final grp = 'mn:${m.a}';

    final otherDb = await AppDatabase.open(path: '${dir.path}/other.db');
    addTearDown(otherDb.close);
    final rows = await LearningSync(cards.database).rows(grp);
    expect(await LearningSync(otherDb).applyRows(grp, rows), 1);
    expect((await LearningRepository(otherDb).list(grp)).single.data['content'], 'HIDDENSUMMARY of both.');

    final path = '${dir.path}/b.notationbackup';
    await LibraryBackup(repo, locks.files).write(path);
    final restoredDb = await AppDatabase.open(path: '${dir.path}/restored.db');
    addTearDown(restoredDb.close);
    final restored = NoteRepository(restoredDb);
    await LibraryBackup(restored, NoteFileService(restored, supportDirectory: () async => dir)).restore(path);
    expect((await LearningRepository(restoredDb).list(grp)).single.data['content'], 'HIDDENSUMMARY of both.');

    // in the trash it stays; deleted for good it goes, and does not come back from a device that still has it
    await repo.deleteNote(m.a);
    expect(await LearningRepository(cards.database).list(grp), isEmpty);
    expect(await everything(), isNot(contains('HIDDENSUMMARY')));
    expect(await repo.cited.citing(m.secret), isEmpty);
    expect(await LearningSync(cards.database).applyRows(grp, rows), 0);
  });

  test('taking the lock off keeps the cards', () async {
    final m = await make();
    await locks.lockWithPasscode(m.note, '1234');
    expect(await locks.removeLock(m.note), isTrue);
    expect(await cards.database.query('locked_study'), isEmpty);
    expect(await cards.all(), hasLength(1));
  });

  group('taking the lock off a note that holds what another locked note also went into', () {
    /// Both locked, "A" first, so that only its block has the summary; "A" opened again, "Secret" still put away.
    Future<({String a, String secret, NoteAi ai})> held() async {
      final m = await madeFromTwo();
      await locks.lockEncrypted(m.a, 'correct horse');
      await locks.lockEncrypted(m.secret, 'battery staple');
      expect(await locks.unlock(m.a, 'correct horse'), isTrue);
      return m;
    }

    test('is refused unless what would go is named, and then changes nothing', () async {
      final m = await held();
      final before = await everything();
      expect(await locks.heldBy(m.a), hasLength(1));
      await expectLater(locks.removeLock(m.a), throwsA(isA<HeldItemsException>()));
      await expectLater(locks.removeLock(m.a, delete: {'another'}), throwsA(isA<HeldItemsException>()));
      expect(await everything(), before);
      expect(locks.isOpen(m.a), isTrue);
      expect(await repo.locks.lockModeOf(m.a), isNot(0));
      // the block still has it
      expect(await locks.unlock(m.secret, 'battery staple'), isTrue);
      await locks.sealAll();
      expect(await locks.unlock(m.a, 'correct horse'), isTrue);
      expect(await locks.unlock(m.secret, 'battery staple'), isTrue);
      expect(await sourcesOf(m.ai, m.a), hasLength(2));
    });

    test('deletes those items and nothing else when that is said', () async {
      final m = await held();
      final card = (await cards.insertNew(m.a, [const Flashcard('front', 'back')], now: DateTime(2026))).single;
      expect(await locks.removeLock(m.a, delete: await locks.heldBy(m.a)), isTrue);
      expect(await repo.locks.lockModeOf(m.a), 0);
      expect(await everything(), isNot(contains('HIDDENSUMMARY')));
      expect([for (final c in await cards.all()) c.id], [card]);
      expect((await repo.loadNote(m.a))!.textBoxes[0], hasLength(1));
      expect(await locks.unlock(m.secret, 'battery staple'), isTrue);
      expect(await m.ai.madeFromSources(noteId: m.a), isEmpty);
    });

    test('keeps them when the other note is opened first', () async {
      final m = await held();
      expect(await locks.unlock(m.secret, 'battery staple'), isTrue);
      expect(await locks.heldBy(m.a), isEmpty);
      expect(await locks.removeLock(m.a), isTrue);
      expect(await sourcesOf(m.ai, m.a), {m.a: 'A', m.secret: 'Secret'});
    });

    test('keeps them through a new passphrase', () async {
      final m = await held();
      expect(await locks.changeSecret(m.a, 'new passphrase'), isTrue);
      await locks.seal(m.a);
      expect(await locks.unlock(m.a, 'new passphrase'), isTrue);
      expect(await locks.heldBy(m.a), hasLength(1));
    });

    test('keeps them when a passcode note is turned into an encrypted one', () async {
      final m = await madeFromTwo();
      await locks.lockWithPasscode(m.a, '1234');
      await locks.seal(m.a);
      await locks.lockEncrypted(m.secret, 'battery staple');
      expect(await locks.unlock(m.a, '1234'), isTrue);
      await locks.upgradeToEncrypted(m.a, 'correct horse');
      expect(await locks.unlock(m.a, 'correct horse'), isTrue);
      expect(await locks.heldBy(m.a), hasLength(1));
    });

    test('keeps them when another version of the note, or a file of it, is put over its content', () async {
      final m = await held();
      final files = NoteFileService(repo, supportDirectory: () async => dir);
      await files.restoreInto(m.a, (await files.exportBytes(m.a))!);
      await locks.seal(m.a);
      expect(await locks.unlock(m.a, 'correct horse'), isTrue);
      expect(await locks.heldBy(m.a), hasLength(1));
    });
  });

  test('a normal export of an open locked note holds no study content', () async {
    final m = await make();
    await locks.lockWithPasscode(m.note, '1234');
    final Uint8List bytes = (await locks.files.exportBytes(m.note))!;
    expect(latin1.decode(bytes), isNot(contains('study.json')));
  });

  test('graphs and chats say nothing of a locked note that is put away, and graph edits on it go into the block', () async {
    final note = await repo.createNote(title: 'Diary');
    final knowledge = KnowledgeRepository(cards.database);
    final graph = KnowledgeGraph(
      mode: 'facts',
      builtAt: DateTime(2026),
      nodes: [
        GraphNode(id: '1', kind: GraphNodeKind.fact, label: 'SECRETLABEL', detail: 'SECRETSENTENCE', noteId: note, cluster: 0),
        GraphNode(id: '2', kind: GraphNodeKind.fact, label: 'open', detail: 'open fact', noteId: 'other', cluster: 1),
        GraphNode(id: '3', kind: GraphNodeKind.fact, label: 'open too', detail: 'another', noteId: 'other', cluster: 1),
      ],
      edges: [GraphEdge(0, 1, 1, GraphEdgeKind.values.first), GraphEdge(1, 2, 1, GraphEdgeKind.values.first)],
      clusters: [const GraphCluster(0, 'SECRETTOPIC', 1), const GraphCluster(1, 'Open', 2)],
    ).encode();
    final id = await knowledge.saveGraph(name: 'G', mode: 'facts', folderId: null, payload: graph);
    await knowledge.saveGraph(name: 'G', mode: 'facts', folderId: null, payload: graph, replace: id);
    final uid = (await knowledge.graphUid(id))!;
    final edits = LearningRepository(cards.database);
    await edits.put('g:$uid', 'gpatch', {'a': {'t': 'fact', 'id': '1', 'n': note, 's': 'SECRETSENTENCE'}, 'detail': 'SECRETEDIT'}, id: 'e1');
    await settings.set('assistant_chat:$note', 'SECRETCHAT');

    await locks.lockWithPasscode(note, '1234');
    await locks.seal(note);
    final left = jsonEncode([for (final t in ['saved_graphs', 'graph_versions', 'learning_items', 'settings']) await cards.database.query(t)]);
    expect(left, isNot(contains('SECRET')));
    final kept = KnowledgeGraph.decode((await knowledge.loadGraph(id))!)!;
    expect(kept.nodes.map((n) => n.label), ['open', 'open too']);
    expect((kept.edges.single.a, kept.edges.single.b, kept.clusters.single.label, kept.nodes.first.cluster), (0, 1, 'Open', 0));

    // a graph that comes from a device that does not know of the lock yet loses its points too
    await knowledge.applySyncedGraph(SavedGraph(id: 0, uid: 'u2', name: 'H', mode: 'facts', folderId: null, builtAt: DateTime(2026), updatedAt: 5), graph);
    expect(jsonEncode(await cards.database.query('saved_graphs')), isNot(contains('SECRET')));

    expect(await locks.unlock(note, '1234'), isTrue);
    expect((await edits.list('g:$uid')).single.data['detail'], 'SECRETEDIT');
  });

  test('what a graph was made of keeps no hash of a note that is locked, or deleted for good', () async {
    final locked = await repo.createNote(title: 'Diary');
    final gone = await repo.createNote(title: 'Old');
    final open = await repo.createNote(title: 'Open');
    await settings.set('graph_from:u', jsonEncode({'at': 1, 'notes': {locked: ['s', 111], gone: ['s', 222], open: ['s', 333]}}));
    await locks.lockWithPasscode(locked, '1234');
    await locks.seal(locked);
    await repo.deleteNote(gone);
    expect((jsonDecode((await settings.get('graph_from:u'))!) as Map)['notes'], {gone: ['', 0], open: ['s', 333]});
  });

  test('a concept that a locked note shares keeps only what the other note says', () async {
    final note = await repo.createNote(title: 'Diary');
    final knowledge = KnowledgeRepository(cards.database);
    final graph = KnowledgeGraph(
      mode: 'concepts',
      builtAt: DateTime(2026),
      nodes: [
        GraphNode(id: 'c:a', kind: GraphNodeKind.concept, label: 'Heap', detail: 'SECRETDEF', noteId: note, places: [
          GraphPlace(noteId: note, name: 'Heap (SECRETNAME)', quote: 'SECRETQUOTE', definition: 'SECRETDEF'),
          const GraphPlace(noteId: 'other', name: 'Heap', quote: 'a heap'),
        ]),
      ],
      edges: const [],
      clusters: const [],
    ).encode();
    final id = await knowledge.saveGraph(name: 'G', mode: 'concepts', folderId: null, payload: graph);
    await knowledge.saveGraph(name: 'G', mode: 'concepts', folderId: null, payload: graph, replace: id);
    await locks.lockWithPasscode(note, '1234');
    await locks.seal(note);
    expect(jsonEncode([for (final t in ['saved_graphs', 'graph_versions']) await cards.database.query(t)]), isNot(contains('SECRET')));
    final kept = KnowledgeGraph.decode((await knowledge.loadGraph(id))!)!;
    expect((kept.nodes.single.label, kept.nodes.single.detail, kept.nodes.single.noteId), ('Heap', '', 'other'));
  });

  test('a study plan renames the parts of a locked note for good, in to-dos and events too, and keeps their summaries with the note', () async {
    final note = await repo.createNote(title: 'Diary');
    final tasks = TaskRepository(cards.database);
    final calendar = FakeStudyCalendar();
    final start = DateTime(2030, 1, 1, 16);
    final items = [const SessionItem(WorkKind.learn, unitId: 'u1', minutes: 30)];
    final taskId = await tasks.createTask('16:00 Plan: SECRETHEADING', dueDate: DateTime(2030, 1, 1), auto: true);
    final eventId = await calendar.create('phone:study', NewEvent(title: 'Plan: SECRETHEADING', start: start, end: start.add(const Duration(minutes: 30)), description: 'SECRETHEADING'));
    final entry = StudyPlanEntry(
      id: 'p',
      name: 'Plan',
      exam: DateTime(2030, 2, 1),
      target: const CalendarTarget.calendar('phone:study'),
      units: [StudyUnit(id: 'u1', noteId: note, title: 'SECRETHEADING', minutes: 30, sections: const ['SECRETSECTION'])],
      material: const {'u1': UnitMaterial(points: ['SECRETPOINT'])},
      sessions: [BookedSession(PlannedSession(start, 30, items), 'Plan: SECRETHEADING', taskId: taskId, eventId: eventId, eventTarget: 'phone:study')],
    );
    await settings.set('${StudyPlanner.planPrefix}p', jsonEncode(entry.toJson()));
    final planner = StudyPlanner(settings, cards, tasks, calendar: calendar)..lockedNotes = () => LockedStudy.closedNotes(cards.database);
    await planner.load();

    await locks.lockWithPasscode(note, '1234');
    await locks.seal(note);
    await planner.hideLocked();

    expect(await settings.get('${StudyPlanner.planPrefix}p'), isNot(contains('SECRET')));
    expect(planner.plans.single.units.single.title, 'Locked note, part 1');
    expect((await tasks.listTasks()).single.title, '16:00 Plan: Locked note, part 1');
    final event = calendar.written.values.single.$2;
    expect('${event.title} ${event.description}', allOf(isNot(contains('SECRET')), contains('Locked note, part 1')));
    expect(planner.plans.single.sessions.single.eventId, calendar.written.keys.single);

    expect(await locks.unlock(note, '1234'), isTrue);
    await planner.hideLocked();
    expect(planner.plans.single.material['u1']!.points, ['SECRETPOINT']);
    expect(planner.plans.single.units.single.title, 'Locked note, part 1');
  });
}
