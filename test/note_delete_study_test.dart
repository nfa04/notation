import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/review/quiz.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  Future<(NoteRepository, CardRepository, QuizRepository, Database)> open() async {
    final dir = Directory.systemTemp.createTempSync('note_delete_study_');
    addTearDown(() => deleteTreeSync(dir));
    final db = await AppDatabase.open(path: '${dir.path}/notes.db');
    addTearDown(db.close);
    return (NoteRepository(db), CardRepository(db), QuizRepository(LearningRepository(db)), db);
  }

  QuizItem q(String note) => QuizItem(type: QuizType.free, prompt: 'Q $note', answer: 'a', noteId: note);

  test('deleting a note for good takes its cards, answers, picture and own quizzes, and leaves the rest', () async {
    final (notes, cards, quizzes, db) = await open();
    final a = await notes.createNote(title: 'A'), b = await notes.createNote(title: 'B');
    final png = Uint8List.fromList(List.generate(64, (i) => i));
    final pic = await cards.putPicture(png, width: 8, height: 8);
    await cards.addAll(a, [const Flashcard('fa', 'ba'), RegionCard(picture: pic, width: 8, height: 8).card(answer: 'x')]);
    await cards.addAll(b, [const Flashcard('fb', 'bb')]);
    await cards.addAll('anki:Deck', [const Flashcard('fk', 'bk')]);
    final mine = (await db.query('review_cards', where: 'source = ?', whereArgs: [a])).map((r) => r['id'] as String).toList();
    expect(mine, hasLength(2));
    await db.insert('review_log', {'card_id': mine.first, 'at': 5, 'recall': 3});
    final only = await quizzes.create(name: 'only a', questions: [q(a)]);
    final mixed = await quizzes.create(name: 'mixed', questions: [q(a), q(b)]);
    final other = await quizzes.create(name: 'only b', questions: [q(b)]);

    // the trash keeps everything
    await notes.trashNote(a);
    expect(await db.query('review_cards', where: 'source = ?', whereArgs: [a]), hasLength(2));
    await notes.restoreNote(a);
    await notes.trashNote(a);
    expect(await db.query('review_cards', where: 'source = ?', whereArgs: [a]), hasLength(2));

    expect(await notes.purgeTrash(keep: Duration.zero), 1);
    expect(await db.query('review_cards', where: 'source = ?', whereArgs: [a]), isEmpty);
    expect(await db.query('review_log'), isEmpty);
    expect(await db.query('card_pictures'), isEmpty);
    expect((await db.query('sync_tombstones', where: 'kind = ?', whereArgs: ['card'])).map((r) => r['id']).toSet(), mine.toSet());
    expect(await db.query('review_cards', columns: ['source'], orderBy: 'source'), hasLength(2));
    expect(await quizzes.load(only), isNull);
    expect(await quizzes.load(mixed), isNotNull);
    expect(await quizzes.load(other), isNotNull);
  });
}
