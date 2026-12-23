import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/fsrs.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/picture_refs.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/card_sync.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_library.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notes/review/deck_share.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/review/quiz.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'cloudsync/memory_cloud_folder.dart';
import 'devicesync/harness.dart';
import 'support/temp_dir.dart';

/// What is kept with written answers as it travels and is put away: the pictures of a wrong card, of a quiz attempt and of a practice exam.

/// The cards of a device of a version that sends no picture with them.
class _NoPictures extends CardSync {
  _NoPictures(super.db) : super(scheduler: () async => Fsrs());

  @override
  Future<({Uint8List png, int width, int height})?> picture(String id) async => null;
}

/// The cards of a device that takes none of the decks it is sent.
class _TakesNoCards extends CardSync {
  _TakesNoCards(super.db) : super(scheduler: () async => Fsrs());

  @override
  Future<int> applyDeck(String source, List<Object?> theirs) async => 0;
}

class _WithCards extends SyncLibrary {
  final CardSync other;
  _WithCards(super.base, this.other) : super.sharing();

  @override
  CardSync get cards => other;
}

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _NoBiometrics implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> authenticate(String reason) async => false;
}

final _t0 = DateTime(2026, 12, 1, 10);

/// A picture of its own for each [n] (what is in it does not matter to what carries it).
Future<String> _picture(Database db, int n) => CardRepository(db).putPicture(Uint8List.fromList([137, 80, 78, 71, n]), width: 2, height: 2);

Future<Set<String>> _pictures(Database db) async => {for (final r in await db.query('card_pictures', columns: ['id'])) r['id'] as String};

/// A card got wrong, a quiz attempt and a practice exam of the note [note], each with a picture of its own.
Future<({String card, String quiz, Set<String> pictures})> _written(Database db, String note) async {
  final cards = CardRepository(db);
  final card = (await cards.insertNew(note, const [Flashcard('Why?', 'Because')], now: _t0)).single;
  final byCard = await _picture(db, 1), byAttempt = await _picture(db, 2), byExam = await _picture(db, 3);
  await cards.setInkPicture(card, byCard);
  final quizzes = QuizRepository(LearningRepository(db));
  final quiz = await quizzes.create(name: 'q', questions: [QuizItem(type: QuizType.free, prompt: 'p', answer: 'a', noteId: note)]);
  final question = (await quizzes.load(quiz))!.questions.single.id;
  await quizzes.addAttempt(quiz, QuizAttempt(at: _t0, answers: [QuizAnswer(questionId: question, correct: false, answer: 'b', picture: byAttempt)]));
  await MockExamRepository(SettingsRepository(db))
      .save(MockExam(id: 'e1', title: 'Exam', minutes: 10, cardIds: [card], startedAt: _t0, answers: {card: 'c'}, pictures: {card: byExam}));
  return (card: card, quiz: quiz, pictures: {byCard, byAttempt, byExam});
}

/// That [db] has the card, the attempt and the exam of [_written], each still naming its picture.
Future<void> _named(Database db, ({String card, String quiz, Set<String> pictures}) w) async {
  final card = (await CardRepository(db).byIds([w.card]))[w.card]!;
  final answer = (await QuizRepository(LearningRepository(db)).load(w.quiz))!.attempts.single.answers.single;
  final exam = (await MockExamRepository(SettingsRepository(db)).load('e1'))!;
  expect({card.card.media?[inkMediaKey], answer.picture, exam.pictures[w.card]}, w.pictures);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late SyncSecret secret;
  late String room;
  late Device a, b;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('inkpictures_');
    secret = SyncSecret.create(Random(21));
    room = (await secret.roomKeys()).room;
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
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

  group('device sync', () {
    test('cards, attempts and exams arrive with their pictures, also when only the pictures are missing', () async {
      final w = await _written(a.db, await a.note('Cells', 'text'));
      await meet();
      await meet();
      expect(await _pictures(b.db), w.pictures);
      await _named(b.db, w);

      // the rows are the same on both now: no row is sent, and the pictures come all the same
      await b.db.delete('card_pictures');
      await meet();
      expect(await _pictures(b.db), w.pictures);
      expect(await _pictures(a.db), w.pictures);
    });

    test('what a device that sends no pictures sends is taken in', () async {
      final w = await _written(a.db, await a.note('Cells', 'text'));
      final whole = a.library;
      a.library = _WithCards(whole, _NoPictures(a.db));
      await meet();
      await meet();
      await _named(b.db, w);
      expect(await _pictures(b.db), isEmpty);
      // the next meeting with a version that does send them brings them
      a.library = whole;
      await meet();
      expect(await _pictures(b.db), w.pictures);
    });

    test('a picture of what is not taken in is not stored', () async {
      final card = (await CardRepository(a.db).insertNew('n1', const [Flashcard('Why?', 'Because')], now: _t0)).single;
      await CardRepository(a.db).setInkPicture(card, await _picture(a.db, 1));
      b.library = _WithCards(b.library, _TakesNoCards(b.db));
      await meet();
      await meet();
      expect(await b.db.query('review_cards'), isEmpty);
      expect(await _pictures(b.db), isEmpty);
    });
  });

  for (final encrypted in [true, false]) {
    test('the pictures go through a cloud folder, and missing ones are fetched (${encrypted ? 'sealed' : 'plain'})', () async {
      final cloud = MemoryCloudFolder();
      Future<void> run(Device d) async {
        final r = await FolderSync(folder: cloud, library: d.library, book: d.book, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, key: secret.cloudKey, encrypted: encrypted).run();
        expect(r.problems, isEmpty);
      }

      final w = await _written(a.db, await a.note('Cells', 'text'));
      await run(a);
      await run(b);
      expect(await _pictures(b.db), w.pictures);
      await _named(b.db, w);
      // (the folder has nothing new, and the pictures that are named and not here are fetched)
      await b.db.delete('card_pictures');
      await run(b);
      expect(await _pictures(b.db), w.pictures);
    });
  }

  test('a shared deck gives no writing away, and an update of it keeps the receiver\'s own', () async {
    final aCards = CardRepository(a.db, settings: a.settings), bCards = CardRepository(b.db, settings: b.settings);
    final group = '${CardRepository.handPrefix}${await aCards.handDeck('Waves')}';
    final asked = await aCards.createCard(group, 'What is a wave?', 'A disturbance');
    await aCards.createCard(group, 'Unit of frequency?', 'Hertz');
    final aPicture = await _picture(a.db, 1);
    await aCards.setInkPicture(asked, aPicture);
    Future<DeckBundle> bundle() async => (await DeckShare(a.db, a.settings).bundleOf(group, folder: 'f', course: false, owner: 'Alice'))!;
    final share = DeckShare(b.db, b.settings);

    final first = await bundle();
    expect(first.pictures, isEmpty);
    expect(first.encode(), isNot(contains(aPicture)));
    for (final c in first.cards) {
      expect(c['m'] == null ? const {} : jsonDecode(c['m'] as String) as Map, isNot(contains(inkMediaKey)));
    }
    expect(await share.import(first), 2);
    expect(await _pictures(b.db), isEmpty);

    Future<ReviewCard> mine(String front) async {
      final followed = (await share.followed()).values.single;
      return (await bCards.byIds(await bCards.cardIdsIn(followed.group))).values.singleWhere((c) => c.card.front == front);
    }

    final own = await _picture(b.db, 2);
    final card = await mine('What is a wave?');
    await bCards.setInkPicture(card.id, own);
    expect(await share.import(await bundle()), 0, reason: 'the writing is not a change of the deck');

    await aCards.editCard(asked, 'What is a wave? (physics)', 'A disturbance');
    final second = await bundle();
    expect(second.encode(), isNot(contains(aPicture)));
    expect(await share.import(second), 1);
    expect((await mine('What is a wave? (physics)')).card.media?[inkMediaKey], own);
    expect(await share.import(second), 0);
    await bCards.prunePictures();
    expect(await _pictures(b.db), {own});
  });

  test('a picture named only by an attempt stays, and goes with its quiz', () async {
    final cards = CardRepository(a.db);
    final quizzes = QuizRepository(LearningRepository(a.db));
    final quiz = await quizzes.create(name: 'q', questions: const [QuizItem(type: QuizType.free, prompt: 'p', answer: 'a')]);
    final question = (await quizzes.load(quiz))!.questions.single.id;
    final picture = await _picture(a.db, 1);
    await quizzes.addAttempt(quiz, QuizAttempt(at: _t0, answers: [QuizAnswer(questionId: question, correct: true, picture: picture)]));
    await cards.prunePictures();
    expect(await _pictures(a.db), {picture});
    await quizzes.delete(quiz);
    expect(await _pictures(a.db), isEmpty);
  });

  test('the pictures of a locked note are put away with it and come back', () async {
    final db = a.db;
    final locks = NoteLockService(a.repo, NoteFileService(a.repo, supportDirectory: () async => a.dir), deviceAuth: _NoBiometrics(), vault: _Vault(), iterations: 1000);
    final note = await a.note('Diary', 'text');
    final w = await _written(db, note);
    // (the exam also keeps a question made of the note that is no card of it)
    final inline = await _picture(db, 4);
    final settings = SettingsRepository(db);
    final exam = jsonDecode((await settings.get('mock_exam:e1'))!) as Map<String, dynamic>;
    exam['cards'] = [w.card, 'm1'];
    exam['q'] = {'m1': {'src': note, 'f': 'f', 'b': 'b', 'k': 'basic'}};
    exam['pics'] = {...exam['pics'] as Map, 'm1': inline};
    await settings.set('mock_exam:e1', jsonEncode(exam));
    final all = {...w.pictures, inline};

    Future<String> open() async => jsonEncode([
          for (final t in ['review_cards', 'learning_items', 'settings', 'locked_study']) await db.query(t),
        ]);
    await locks.lockWithPasscode(note, '1234');
    await locks.seal(note);
    expect(await _pictures(db), isEmpty);
    final left = await open();
    for (final id in all) {
      expect(left, isNot(contains(id)));
    }

    expect(await locks.unlock(note, '1234'), isTrue);
    expect(await _pictures(db), all);
    await _named(db, w);
    expect((await MockExamRepository(settings).load('e1'))!.pictures['m1'], inline);
  });
}
