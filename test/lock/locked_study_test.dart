import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/card_sync.dart';
import 'package:notes/devicesync/learning_sync.dart';
import 'package:notes/ai/fsrs.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notes/review/quiz.dart';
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
    await settings.set('mock_exam:e1', jsonEncode({'id': 'e1', 'title': 'Exam', 'min': 10, 'cards': ['m1'], 'answers': {'m1': 'SECRETEXAMANSWER'}, 'q': {'m1': {'src': note, 'f': 'SECRETEXAM', 'b': 'b', 'k': 'basic'}}}));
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
    expect(await settings.get('mock_exam:e1'), allOf(contains('SECRETEXAM'), contains('SECRETEXAMANSWER')));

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

  test('taking the lock off keeps the cards', () async {
    final m = await make();
    await locks.lockWithPasscode(m.note, '1234');
    expect(await locks.removeLock(m.note), isTrue);
    expect(await cards.database.query('locked_study'), isEmpty);
    expect(await cards.all(), hasLength(1));
  });

  test('a normal export of an open locked note holds no study content', () async {
    final m = await make();
    await locks.lockWithPasscode(m.note, '1234');
    final Uint8List bytes = (await locks.files.exportBytes(m.note))!;
    expect(latin1.decode(bytes), isNot(contains('study.json')));
  });
}
