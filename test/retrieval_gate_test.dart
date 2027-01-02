import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/rank_terms.dart';
import 'package:notes/ai/retrieval_gate.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'note_sorting_test.dart' show FakeEmbedder;

void main() {
  setUpAll(AppDatabase.initFfi);

  group('retrievalNeed', () {
    test('greetings and thanks need no notes', () {
      for (final s in ['thanks', 'Thank you!', 'ok', 'Danke', 'merci', 'hello', 'what can you do?', 'Who are you', 'Was kannst du?', 'que peux-tu faire ?']) {
        expect(retrievalNeed(s, hasAnswer: false), RetrievalNeed.none, reason: s);
      }
    });

    test('work on the answer just given needs no notes, but only when there is an answer', () {
      for (final s in ['translate that', 'make it shorter', 'Übersetze das', 'rephrase it please', 'continue']) {
        expect(retrievalNeed(s, hasAnswer: true), RetrievalNeed.none, reason: s);
      }
      expect(retrievalNeed('translate that', hasAnswer: false), RetrievalNeed.focused);
    });

    test('a question about the notes is focused, a summary or overview broad', () {
      expect(retrievalNeed('What did I write about mitochondria?', hasAnswer: true), RetrievalNeed.focused);
      expect(retrievalNeed('translate the abstract of my thesis note into French', hasAnswer: true), RetrievalNeed.focused);
      expect(retrievalNeed('Summarize all my notes on contracts', hasAnswer: false), RetrievalNeed.broad);
      expect(retrievalNeed('give me an overview', hasAnswer: false), RetrievalNeed.broad);
    });

    test('notes named with @ are enough for a message with nothing to look up', () {
      expect(retrievalNeed('explain this', hasAnswer: false, hasMentions: true), RetrievalNeed.none);
      expect(retrievalNeed('how does this relate to the cell membrane', hasAnswer: false, hasMentions: true), RetrievalNeed.focused);
    });
  });

  test('the words a search goes by: endings and accents do not matter, short names and numbers do', () {
    expect(rankTerms('exams').single, rankTerms('Exam').single);
    expect(rankTerms('Prüfungen').single, rankTerms('Prufung').single);
    expect(rankTerms('produces').single, rankTerms('producing').single);
    expect(rankTerms('contract').single, isNot(rankTerms('contrast').single));
    expect(rankTerms('What is in lecture 7 on the OS, pH and C++?'), ['lectur', '7', 'os', 'ph', 'c++']);
    expect(rankTerms('it is IT'), ['it']);
    expect(questionTerms('What do my notes say about cells?'), {'cell'});
  });

  test('what an overview is about, and the two sides of a comparison', () {
    expect(overviewSubject('Summarise this course'), '');
    expect(overviewSubject('Give me an overview of all my notes, please'), '');
    expect(overviewSubject('Fasse alle meine Notizen zusammen'), '');
    expect(overviewSubject('What are the key points?'), '');
    for (final q in [
      'Make a summary of this course', 'Write me a short summary of this course', 'I need an overview of this course', 'Fasse diesen Kurs zusammen', //
      'Erstelle eine Zusammenfassung dieses Kurses', 'Gib mir eine Übersicht', 'Fais un résumé de ce cours', 'Resume este curso', 'Hazme un resumen de mis apuntes', 'Riassumi questo corso',
    ]) {
      expect(retrievalNeed(q, hasAnswer: false), RetrievalNeed.broad, reason: q);
      expect(overviewSubject(q), '', reason: q);
    }
    expect(overviewSubject('Fasse Vorlesung 7 zusammen'), 'Vorlesung 7');
    expect(retrievalNeed('Where did I put my resume?', hasAnswer: false), RetrievalNeed.focused);
    expect(overviewSubject('Summarize my notes on contract law'), 'contract law');
    expect(broadQuery('Summarise this course', 'Explain the Krebs cycle'), 'Summarise this course');
    expect(broadQuery('Give me an overview of that', 'Explain the Krebs cycle'), contains('Krebs'));
    expect(comparedSides('Compare mitosis with meiosis'), ('mitosis', 'meiosis'));
    expect(comparedSides('Unterschied zwischen Osmose und Diffusion?')?.$1, 'Osmose');
    expect(comparedSides('Compare my notes'), isNull);
    expect(comparedSides('Summarise mitosis and meiosis'), isNull);
  });

  group('rewriteQuery', () {
    test('a short follow-up gets the words of the last question, a full question stands alone', () {
      expect(rewriteQuery('and the deadline?', 'When is the thesis on mitochondria due?'), allOf(contains('deadline'), contains('mitochondria'), contains('thesis')));
      expect(rewriteQuery('what about it', 'Explain the Krebs cycle'), contains('Krebs'));
      expect(rewriteQuery('und dort?', 'Wie funktioniert die Zellatmung'), contains('Zellatmung'));
      expect(rewriteQuery('et pour la deuxième', 'Parle de la photosynthèse'), contains('photosynthèse'));
      expect(rewriteQuery('is it used in the second chapter', 'Explain the Krebs cycle'), contains('Krebs'), reason: 'it leans on the last question');
      const full = 'Which organelle produces most of the energy in a eukaryotic cell?';
      expect(rewriteQuery(full, 'Explain the Krebs cycle'), full);
      expect(rewriteQuery('and the deadline?', ''), 'and the deadline?');
      expect(rewriteQuery('What is mitosis?', 'Is an offer binding as a contract?'), 'What is mitosis?', reason: 'short, but a subject of its own');
      expect(rewriteQuery('Was ist das Ohmsche Gesetz?', 'Explain the Krebs cycle'), 'Was ist das Ohmsche Gesetz?');
      expect(rewriteQuery('why', 'Explain the Krebs cycle').split(' '), contains('Krebs'));
    });
  });

  test('prefer gives the notes of the last answer a small push for a follow-up, and changes nothing when empty', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    Future<String> make(String title, String text) async {
      final id = await repo.createNote(title: title);
      final n = (await repo.loadNote(id))!;
      n.textBoxes[0] = [TextBoxWidgetModel(id: '${title}0', position: const Offset(10, 10), initialText: text)];
      await repo.saveNote(n);
      return id;
    }

    final a = await make('Report', 'The deadline for the report is Friday.');
    final b = await make('Report', 'The deadline for the report is Friday.');
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    expect((await knowledge.retrieve('deadline report', notes: 1, prefer: {a})).notes.first.id, a);
    expect((await knowledge.retrieve('deadline report', notes: 1, prefer: {b})).notes.first.id, b);
    await repo.deleteNote(a);
    await repo.deleteNote(b);
  });

  test('with relevant, a question the notes say nothing about finds nothing, and a narrow one finds only what fits', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    Future<String> make(String title, String text) async {
      final id = await repo.createNote(title: title);
      final n = (await repo.loadNote(id))!;
      n.textBoxes[0] = [TextBoxWidgetModel(id: '${title}0', position: const Offset(10, 10), initialText: text)];
      await repo.saveNote(n);
      return id;
    }

    final bio = await make('Biology', 'Mitochondria produce the energy of the cell, they make ATP.');
    await make('Contract law', 'An offer and its acceptance form a contract; consideration is needed.');
    await make('Holiday', 'Pack the sunscreen and book the train to Lisbon for the summer.');
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);

    final none = await knowledge.retrieve('zebra quantum xylophone', notes: 4, relevant: true);
    expect(none.notes, isEmpty);
    expect(none.passages, isEmpty);

    final narrow = await knowledge.retrieve('Which organelle produces energy and ATP in the cell?', notes: 4, relevant: true);
    expect(narrow.notes.first.id, bio);
    expect(narrow.notes.length, lessThan(3));
  });
}
