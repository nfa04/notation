import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/fsrs.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/cited_places_repository.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/card_sync.dart';
import 'package:notes/data/learning_sync.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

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

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository repo;
  late CardRepository cards;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cited');
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    repo = NoteRepository(db);
    cards = CardRepository(db);
  });
  tearDown(() async {
    if (db.isOpen) await db.close();
    await deleteTree(dir);
  });

  NoteAiRow summary(String note, {String content = 'made', List<CitedPlace> cites = const []}) => NoteAiRow(noteId: note, kind: 'summary', content: content, createdAt: DateTime(2026), cites: cites);
  Future<int> rows() async => (await db.query('cited_places')).length;

  test('a made item keeps what it cites, and loses it with the item', () async {
    final a = await repo.createNote(title: 'A'), b = await repo.createNote(title: 'B');
    final places = [CitedPlace(a, page: 0, anchor: 's1,s2'), CitedPlace(b)];
    await repo.ai.put(summary(a, cites: places));
    expect((await repo.ai.of(a)).single.cites, unorderedEquals(places));
    expect([for (final r in await repo.cited.citing(b)) (r.madeKind, r.madeId)], [('ai', '$a/summary/')]);

    // written again without places: the same words keep theirs, other words lose them
    await repo.ai.put(summary(a));
    expect(await rows(), 2);
    await repo.ai.put(summary(a, content: 'other'));
    expect(await rows(), 0);

    await repo.ai.put(summary(a, cites: places));
    await repo.ai.delete(a, 'summary');
    expect(await rows(), 0);

    // ... also when the note it is kept with is deleted (the foreign key takes the item, the trigger what it cites)
    await repo.ai.put(summary(a, cites: places));
    await db.delete('notes', where: 'id = ?', whereArgs: [a]);
    expect(await rows(), 0);
  });

  test('cards and quiz questions cite their page, and lose it when they are removed', () async {
    final note = await repo.createNote(title: 'N');
    await cards.addAll(note, const [Flashcard('q', 'a', page: 2)], anchor: 's1');
    await cards.addAll('graph', const [Flashcard('q2', 'a')]);
    expect((await repo.cited.citing(note)).single.place, CitedPlace(note, page: 2, anchor: 's1'));
    await db.delete('review_cards');
    expect(await rows(), 0);

    final learning = LearningRepository(db);
    final q = await learning.put('q:1', 'question', {'prompt': 'p', 'noteId': note, 'page': 1});
    expect((await repo.cited.citing(note)).single.madeKind, CitedPlacesRepository.quiz);
    await learning.update(q.id, {'prompt': 'another'});
    expect(await rows(), 1);
    await learning.remove(q.id);
    expect(await rows(), 0);
  });

  test('a made item that goes with its note loses what it cites in other notes too', () async {
    final a = await repo.createNote(title: 'A'), b = await repo.createNote(title: 'B');
    await LearningRepository(db).put('mn:$a', 'made', {'kind': 'summary', 'content': 'x', 'cites': [CitedPlace(b).toJson()]});
    expect((await repo.cited.citing(b)).single.madeKind, CitedPlacesRepository.course);
    await repo.deleteNote(a);
    expect(await rows(), 0);
  });

  test('what a card and a course item cite goes with them to another device', () async {
    final note = await repo.createNote(title: 'N');
    await cards.addAll(note, const [Flashcard('q', 'a', page: 0)], anchor: 's1');
    final item = await LearningRepository(db).put('mc:f', 'made', {
      'kind': 'summary',
      'content': 'x',
      'cites': [CitedPlace(note).toJson()],
    });
    expect((await repo.cited.citing(note)).map((r) => r.madeKind), unorderedEquals(['card', 'course']));

    final other = await AppDatabase.open(path: '${dir.path}/other.db');
    addTearDown(other.close);
    final there = CardSync(other, scheduler: () async => Fsrs()), here = CardSync(db, scheduler: () async => Fsrs());
    await there.applyDeck(note, await here.deck(note));
    await LearningSync(other).applyRows('mc:f', await LearningSync(db).rows('mc:f'));
    final cited = CitedPlacesRepository(other);
    expect(await cited.of(CitedPlacesRepository.course, item.id), [CitedPlace(note)]);
    expect((await cited.citing(note)).where((r) => r.madeKind == 'card').single.place, CitedPlace(note, page: 0, anchor: 's1'));
    // (what a card cites is not part of the deck's digest: a device that drops it is not sent the deck again and again)
    await other.delete('cited_places');
    expect(await there.digests(), await here.digests());
  });

  test('the places of a made item go through a note file, and a file without them opens', () async {
    final files = NoteFileService(repo, supportDirectory: () async => dir);
    final a = await repo.createNote(title: 'A');
    await repo.ai.put(summary(a, cites: [CitedPlace(a, page: 0, anchor: 's1')]));
    final bytes = (await files.exportBytes(a))!;
    expect(decodeNoteFile(bytes).ai.single.cites, [CitedPlace(a, page: 0, anchor: 's1')]);

    final target = await repo.createNote(title: 'T');
    await files.restoreInto(target, bytes);
    // (it cites itself under the id it has here)
    expect((await repo.ai.of(target)).single.cites, [CitedPlace(target, page: 0, anchor: 's1')]);

    final plain = await repo.createNote(title: 'Old');
    await repo.ai.put(summary(plain));
    final old = (await files.exportBytes(plain))!;
    expect(decodeNoteFile(old).ai.single.cites, isEmpty);
    await files.restoreInto(target, old);
    expect((await repo.ai.of(target)).single.content, 'made');
  });

  test('a locked note that is put away leaves nothing of where it was cited, and its cards bring it back', () async {
    final locks = NoteLockService(repo, NoteFileService(repo, supportDirectory: () async => dir), deviceAuth: _NoDevice(), vault: _Vault(), iterations: 1000);
    final a = await repo.createNote(title: 'A'), secret = await repo.createNote(title: 'Secret');
    await repo.ai.put(summary(a, cites: [CitedPlace(a), CitedPlace(secret, page: 0, anchor: 's9')]));
    await cards.addAll(secret, const [Flashcard('q', 'a', page: 0)]);
    await LearningRepository(db).put('mc:f', 'made', {'content': 'SECRETMADE', 'cites': [CitedPlace(secret).toJson()]});
    await locks.lockWithPasscode(secret, '1234');
    await locks.seal(secret);

    expect(await repo.cited.citing(secret), isEmpty);
    expect(await cards.all(), isEmpty);
    expect((await db.query('learning_items')).join(), isNot(contains('SECRETMADE')));
    // (nothing new is written of it either)
    await repo.cited.put(CitedPlacesRepository.ai, CitedPlacesRepository.aiId(a, 'summary'), [CitedPlace(secret)], replace: false);
    expect(await repo.cited.citing(secret), isEmpty);

    expect(await locks.unlock(secret, '1234'), isTrue);
    expect((await repo.cited.citing(secret)).map((r) => r.madeKind), containsAll(['card', 'course']));
  });

  test('a database of the version before gets the table and keeps what was made', () async {
    final a = await repo.createNote(title: 'A');
    await repo.ai.put(summary(a));
    await db.close();
    final raw = await databaseFactory.openDatabase('${dir.path}/notes.db');
    for (final trigger in ['ai_gone', 'card_gone', 'item_gone', 'item_removed']) {
      await raw.execute('DROP TRIGGER cited_places_$trigger');
    }
    await raw.execute('DROP TABLE cited_places');
    await raw.execute('PRAGMA user_version = 85');
    await raw.close();

    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    final upgraded = NoteRepository(db);
    expect((await upgraded.ai.of(a)).single.content, 'made');
    await upgraded.ai.put(summary(a, content: 'again', cites: [CitedPlace(a)]));
    expect(await upgraded.cited.citing(a), hasLength(1));
    await upgraded.ai.delete(a, 'summary');
    expect(await upgraded.cited.citing(a), isEmpty);
    expect(schemaVersion, greaterThanOrEqualTo(86));
  });
}
