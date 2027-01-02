// An old slide that the new file lacks stays when anything of the person's is kept about it, also what is not drawn on it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/pdf/slide_mine.dart';
import 'package:notes/pdf/slide_replace.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/quiz.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  final kinds = <String, Future<void> Function(NoteRepository notes, CardRepository cards, MasteryRepository mastery, String note)>{
    'a card': (notes, cards, mastery, n) => cards.addAll(n, const [Flashcard('q', 'a', page: 1)]),
    'a quiz result': (notes, cards, mastery, n) => mastery.add(MasteryEntry.now(n, 0.5, page: 1)),
    'a quiz question': (notes, cards, mastery, n) async {
      await QuizRepository(LearningRepository(notes.database)).create(name: 'quiz', questions: [QuizItem(type: QuizType.free, prompt: 'p', answer: 'a', noteId: n, page: 1)]);
    },
    'a kept answer that cites it': (notes, cards, mastery, n) => notes.keepAi(NoteAiRow(noteId: n, kind: 'saved', key: 'k', content: 'an answer', createdAt: DateTime.now(), cites: [CitedPlace(n, page: 1)])),
    'a page the coach was on': (notes, cards, mastery, n) => LearningRepository(notes.database).putCoach(n, 'page', {'v': true, 'g': [1]}, id: '${LearningRepository.coachGroup(n)}:p1'),
    'a question to the coach': (notes, cards, mastery, n) => LearningRepository(notes.database).putCoach(n, 'page', {
          'q': [['why', 'because']],
        }, id: '${LearningRepository.coachGroup(n)}:p1'),
  };

  Future<(NoteRepository, CardRepository, MasteryRepository)> open() async {
    final dir = Directory.systemTemp.createTempSync('slide_mine_');
    addTearDown(() => deleteTreeSync(dir));
    final db = await AppDatabase.open(path: '${dir.path}/notes.db');
    addTearDown(db.close);
    return (NoteRepository(db), CardRepository(db), MasteryRepository(db));
  }

  for (final MapEntry(key: kind, value: make) in kinds.entries) {
    test('a slide with only $kind stays, an empty one goes', () async {
      final (notes, cards, mastery) = await open();
      final n = await notes.createNote();
      await make(notes, cards, mastery, n);
      final mine = await pagesWithRecords(notes, n, cards: cards, mastery: mastery);
      expect(mine, {1});
      // three slides, none of them in the new file
      final plan = planReplacement(count: 3, slideOf: {0: 0, 1: 1, 2: 2}, choice: [null, null, null], stuff: mine, slides: 1);
      expect(plan.keptOld, [1]);
      expect(plan.items, [(slide: null, page: 1), (slide: 0, page: null)]);
    });
  }

  test('what the coach only taught ahead does not keep a slide', () async {
    final (notes, cards, mastery) = await open();
    final n = await notes.createNote();
    final learning = LearningRepository(notes.database);
    await learning.putCoach(n, 'page', {'g': [0]}, id: '${LearningRepository.coachGroup(n)}:p0');
    expect(await pagesWithRecords(notes, n, cards: cards, mastery: mastery), isEmpty);
  });
}
