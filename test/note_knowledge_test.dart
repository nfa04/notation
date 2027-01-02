import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_lookup.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/notes_read_api.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/notes_agent_api.dart';
import 'package:notes/extensions/extension_manifest.dart';
import 'support/fake_model.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'note_sorting_test.dart' show FakeEmbedder;

void main() {
  setUpAll(AppDatabase.initFfi);

  Future<(NoteRepository, String, String, String)> notes() async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    String id = '';
    Future<String> make(String title, List<String> boxes) async {
      id = await repo.createNote(title: title);
      final n = (await repo.loadNote(id))!;
      n.textBoxes[0] = [for (var i = 0; i < boxes.length; i++) TextBoxWidgetModel(id: '$title$i', position: Offset(10, 10.0 + i * 50), initialText: boxes[i])];
      await repo.saveNote(n);
      return id;
    }

    final bio = await make('Biology', ['Mitochondria produce the energy of the cell, they make ATP.', 'The nucleus holds the DNA of the cell.']);
    final law = await make('Contract law', ['An offer and its acceptance form a contract; consideration is needed.']);
    final trip = await make('Holiday', ['Pack the sunscreen and book the train to Lisbon for the summer.']);
    return (repo, bio, law, trip);
  }

  test('the closest note and its best passage are found for a question', () async {
    final (repo, bio, law, _) = await notes();
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);

    final found = await knowledge.retrieve('Which organelle produces energy and ATP in the cell?', notes: 2);
    expect(found.notes.first.id, bio);
    expect(found.passages.first.text, contains('Mitochondria'));
    expect(found.render(2000), contains('[Biology - '));

    final other = await knowledge.retrieve('Is an acceptance of an offer binding as a contract?', notes: 1);
    expect(other.notes.single.id, law);
  });

  test('passages are made once and again only when the note changes', () async {
    final (repo, bio, _, _) = await notes();
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    expect(await knowledge.analyse(bio), greaterThan(1));
    final asked = embedder.calls;
    await knowledge.analyse(bio);
    expect(embedder.calls, asked);
    final n = (await repo.loadNote(bio))!;
    n.textBoxes[0]!.first.controller.text = 'Ribosomes make proteins.';
    await repo.saveNote(n);
    await knowledge.analyse(bio);
    expect(embedder.calls, greaterThan(asked));
    expect((await repo.knowledge.chunksOf(bio)).any((c) => c.text.contains('Ribosomes')), isTrue);
  });

  test('notes that say something like a text are found by their kept vectors; the note itself is left out; gaps fill in over time', () async {
    final (repo, bio, law, trip) = await notes();
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    const text = 'Mitochondria produce the energy of the cell, they make ATP. The nucleus holds the DNA.';

    // (the database is shared by the tests of this file: other notes are in it, and some have been read)
    expect((await knowledge.similarNotes(text, exceptNote: trip, learn: 0)).any((f) => f.noteId == bio), isFalse); // not read yet: not found
    final found = await knowledge.similarNotes(text, exceptNote: trip, learn: 50); // (the notes read now count at once)
    expect(found.map((f) => f.noteId), contains(bio));
    expect(found.any((f) => f.noteId == law), isFalse);
    expect(found.any((f) => f.noteId == trip), isFalse);

    // the note being written is never its own echo
    knowledge.forgetVectors(); // (and what was kept in the database is found again)
    final self = await knowledge.similarNotes(text, exceptNote: bio);
    expect(self.any((f) => f.noteId == bio), isFalse);

    // too short a text says nothing, and without the model there is nothing to read with
    expect(await knowledge.similarNotes('ATP', exceptNote: trip), isEmpty);
    final off = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    expect(await off.similarNotes(text, exceptNote: trip), isEmpty);
  });

  test('passages that say something like a text are found with their page and start; the best one of each note, not the note itself', () async {
    final (repo, bio, law, trip) = await notes();
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    const text = 'Mitochondria produce the energy of the cell, they make ATP.   The nucleus holds the DNA.';
    await knowledge.analyse(bio);
    await knowledge.analyse(law);
    knowledge.forgetVectors();

    final found = await knowledge.similarPassages(text, exceptNote: trip, max: 10, from: 0.3);
    expect(found.where((f) => f.noteId == bio), hasLength(1));
    final hit = found.firstWhere((f) => f.noteId == bio);
    expect(hit.page, 0);
    expect(hit.snippet, startsWith('Mitochondria'));
    expect(hit.snippet.length, lessThanOrEqualTo(124));
    expect(hit.snippet, isNot(contains('  ')));
    expect(found.map((f) => f.score), orderedEquals([...found.map((f) => f.score)]..sort((a, b) => b.compareTo(a))));

    // not the note being written, and a threshold keeps the weak ones out
    expect((await knowledge.similarPassages(text, exceptNote: bio, max: 10, from: 0.3)).any((f) => f.noteId == bio), isFalse);
    expect(await knowledge.similarPassages(text, exceptNote: trip, from: 0.999), isEmpty);
    expect(await knowledge.similarPassages('ATP', exceptNote: trip), isEmpty);
  });

  test('a note without passage vectors is matched by its whole-note vector, without page or snippet; a locked note is left out', () async {
    final (repo, bio, _, trip) = await notes();
    final embedder = FakeEmbedder();
    final sorter = NoteSorter(repo, embedder, ready: () => true);
    final knowledge = NoteKnowledge(repo, embedder, sorter, ready: () => true);
    await sorter.vectorOf(bio); // (only the whole note was read)
    knowledge.forgetVectors();
    const text = 'Mitochondria produce the energy of the cell, they make ATP. The nucleus holds the DNA of the cell.';
    final hit = (await knowledge.similarPassages(text, exceptNote: trip, max: 10, from: 0.3)).firstWhere((f) => f.noteId == bio);
    expect(hit.page, isNull);
    expect(hit.snippet, isEmpty);
  });

  test('the background reading makes the vectors of the notes that lack them, one at a time, and tells how far it is', () async {
    final (repo, bio, _, trip) = await notes();
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    expect(await knowledge.keptVectors(bio), isEmpty);
    final seen = <int>[];
    knowledge.indexProgress.addListener(() => seen.add(knowledge.indexProgress.value.done));
    final both = await Future.wait([knowledge.indexMissing(rest: Duration.zero), knowledge.indexMissing(rest: Duration.zero)]);
    expect(both.where((n) => n == 0), hasLength(1)); // (the second call finds one running)
    expect(both.reduce((a, b) => a + b), greaterThan(2));
    expect(knowledge.indexProgress.value.done, knowledge.indexProgress.value.total);
    expect(seen, isNotEmpty);
    expect(await knowledge.keptVectors(trip), isNotEmpty);
    expect(await knowledge.indexMissing(rest: Duration.zero), 0); // nothing left

    final off = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    expect(await off.indexMissing(), 0);
  });

  test('without a sentence model the words find the passages, and a locked note is not read', () async {
    final (repo, bio, _, _) = await notes();
    final knowledge = NoteKnowledge(repo, const NoEmbedder(), NoteSorter(repo, const NoEmbedder(), ready: () => false), ready: () => false);
    final found = await knowledge.retrieve('Where does the nucleus keep the DNA?', notes: 1);
    expect(found.notes.single.id, bio);
    expect(found.passages.first.text, contains('nucleus'));
    expect((await repo.knowledge.chunksOf(bio)).every((c) => c.vector == null), isTrue);
  });

  test('a question about the latest notes is answered from the notes changed last, with their dates', () async {
    final (repo, bio, law, trip) = await notes();
    final now = DateTime.now();
    // (the database is shared by the tests of this file: the notes of the others are made old)
    for (final n in await repo.listNotes()) {
      if (![bio, law, trip].contains(n.id)) await repo.setTimes(n.id, created: now.subtract(const Duration(days: 400)), edited: now.subtract(const Duration(days: 400)));
    }
    await repo.setTimes(bio, created: now.subtract(const Duration(days: 60)), edited: now.subtract(const Duration(days: 40)));
    await repo.setTimes(law, created: now.subtract(const Duration(days: 60)), edited: now.subtract(const Duration(days: 30)));
    await repo.setTimes(trip, created: now.subtract(const Duration(days: 2)), edited: now.subtract(const Duration(hours: 3)));
    final knowledge = NoteKnowledge(repo, const NoEmbedder(), NoteSorter(repo, const NoEmbedder(), ready: () => false), ready: () => false);
    expect(asksAboutRecent('Summarise my latest notes'), isTrue);
    expect(asksAboutRecent('Was habe ich gestern geschrieben?'), isTrue);
    expect(asksAboutRecent('What is ATP?'), isFalse);
    final found = await knowledge.retrieve('Summarise my latest notes', notes: 1);
    expect(found.notes.single.id, trip);
    expect(found.passages.map((p) => p.text).join(' '), contains('Lisbon'));
    expect(found.render(2000), contains('changed ${now.subtract(const Duration(hours: 3)).year}-'));
    // what the words say still counts among the recent ones
    final law2 = await knowledge.retrieve('What did I write about contracts recently?', notes: 1);
    expect(law2.notes.single.id, law);
  });

  test('the vectors kept for a note are handed out only for the model in use', () async {
    final (repo, bio, _, _) = await notes();
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    expect(await knowledge.keptVectors(bio), isEmpty); // never read
    await knowledge.analyse(bio);
    final kept = await knowledge.keptVectors(bio);
    expect(kept.keys.join(), contains('Mitochondria'));
    final off = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    expect(await off.keptVectors(bio), isEmpty);
    expect(await off.embed('x'), isNull);
  });

  Future<String> noteWith(NoteRepository repo, String title, List<String> boxes) async {
    final id = await repo.createNote(title: title);
    final n = (await repo.loadNote(id))!;
    n.textBoxes[0] = [for (var i = 0; i < boxes.length; i++) TextBoxWidgetModel(id: '$title$i', position: Offset(10, 10.0 + i * 50), initialText: boxes[i])];
    await repo.saveNote(n);
    return id;
  }

  NoteKnowledge wordsOnly(NoteRepository repo) => NoteKnowledge(repo, const NoEmbedder(), NoteSorter(repo, const NoEmbedder(), ready: () => false), ready: () => false);

  test('without a sentence model, the share of the question words a passage has is the floor: what the notes do not say finds nothing', () async {
    final (repo, bio, _, _) = await notes();
    final knowledge = wordsOnly(repo);
    final none = await knowledge.retrieve('quantum chromodynamics gluon confinement', relevant: true);
    expect(none.notes, isEmpty);
    expect(none.passages, isEmpty);
    final some = await knowledge.retrieve('Where does the nucleus keep the DNA?', relevant: true);
    expect(some.notes.first.id, bio);
  });

  test('the words and the vectors are fused: a passage found by both comes before one found by one', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    final both = await noteWith(repo, 'Both', ['Photosynthesis turns sunlight into glucose in the chloroplast.']);
    await noteWith(repo, 'Words', ['Photosynthesis is a word; the rest of this passage speaks about trains and timetables and tickets.']);
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    final found = await knowledge.retrieve('How does photosynthesis turn sunlight into glucose in the chloroplast?', notes: 2);
    expect(found.notes.first.id, both);
    expect(found.passages.first.noteId, both);
  });

  test('near-copies are left out, and a note gives three passages at most unless it is named', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    const twin = 'The enzyme amylase breaks starch into sugar in the mouth.';
    await noteWith(repo, 'Digestion A', [twin]);
    await noteWith(repo, 'Digestion B', [twin]);
    const names = ['alpha', 'bravo', 'charlie', 'delta', 'echo', 'foxtrot', 'golf'];
    final many = await noteWith(repo, 'Long note', [for (var i = 0; i < 7; i++) 'Enzyme ${names[i]} does something unique with the substrate.\n\n${'filler ' * 120}']);
    final knowledge = wordsOnly(repo);

    final dup = await knowledge.retrieve('amylase breaks starch into sugar', relevant: true);
    expect(dup.passages.where((p) => p.text == twin), hasLength(1));

    final capped = await knowledge.retrieve('Which enzyme does something with the substrate?', notes: 3, relevant: true, neighbours: false);
    expect(capped.passages.where((p) => p.noteId == many).length, lessThanOrEqualTo(3));
    final alone = await knowledge.retrieve('Which enzyme does something with the substrate?', notes: 1, passages: 8, relevant: true);
    expect(alone.passages.where((p) => p.noteId == many).length, greaterThan(3));
  });

  test('short names, numbers, a rare name, and the folder and the tags of a note are found; a new subject brings nothing of the last', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    await repo.database.delete('notes');
    final seven = await noteWith(repo, 'Lecture 7', ['Trees are balanced by rotation.']);
    final eight = await noteWith(repo, 'Lecture 8', ['Heaps keep the smallest on top.']);
    final os = await noteWith(repo, 'Monday', ['The OS schedules the threads.']);
    final rare = await noteWith(repo, 'Minutes', ['Budget approved by Kowalczyk after a long talk on chairs, lamps, carpets, windows, doors, paint, plants, and coffee for everyone in the building.']);
    for (var i = 0; i < 12; i++) {
      await noteWith(repo, 'Plan $i', ['The meeting about the budget and the plan number $i went on for long.']);
    }
    await repo.moveNote(eight, await repo.createFolder('Zoology'));
    await TagRepository(repo.database).setTags(seven, ['botany']);
    final embedder = FakeEmbedder();
    for (final knowledge in [wordsOnly(repo), NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true)]) {
      await knowledge.indexInBackground(batch: 100, pdf: false);
      Future<List<String>> ask(String q) async => [for (final p in (await knowledge.retrieve(q, relevant: true)).passages) p.noteId];
      expect((await ask('What was in lecture 7?')).first, seven);
      expect((await ask('What does the OS do?')).first, os);
      expect(await ask('What did Kowalczyk say in the meeting about the budget plan?'), contains(rare));
      expect(await ask('What did we do in zoology?'), contains(eight));
      expect(await ask('What did we do in botany?'), contains(seven));
      // (one word of a long question that is the name of a folder too lets nothing in)
      expect(await ask('Which famous painter visited the gigantic zoology pavilion near Vienna during autumn?'), isNot(contains(eight)));
    }
    expect((await wordsOnly(repo).retrieve('Which xylophone plays loudest?', relevant: true)).passages, isEmpty);
  });

  test('a question the notes say nothing about is given nothing, one that hardly fits a few passages with a doubt', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    await repo.database.delete('notes');
    await noteWith(repo, 'Biology', ['Mitochondria produce the energy of the cell, they make ATP.']);
    await noteWith(repo, 'Holiday', ['Pack the sunscreen and book the train to Lisbon for the summer.']);
    final embedder = _Named('multilingual-minilm');
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    // (not read yet, only the words are known: nothing is ruled out by them)
    expect((await knowledge.retrieve('Does the energy of a comet tail depend on solar wind?', relevant: true)).weak, isTrue);
    await knowledge.indexInBackground(batch: 100, pdf: false);
    final nothing = await knowledge.retrieve('Which xylophone plays loudest?', relevant: true);
    expect([...nothing.passages, ...nothing.notes], isEmpty);
    final good = await knowledge.retrieve('How do mitochondria produce energy and ATP in the cell?', relevant: true);
    expect(good.weak, isFalse);
    expect(good.passages.first.text, contains('Mitochondria'));
    // the title of a note is no weak match, and a list of hits is as it was
    expect((await knowledge.retrieve('biology', relevant: true)).weak, isFalse);
    expect((await knowledge.retrieve('Which xylophone plays loudest?')).weak, isFalse);
    // by the words alone
    final words = wordsOnly(repo);
    expect((await words.retrieve('Does the energy of a comet tail depend on solar wind?', relevant: true)).weak, isTrue);
    expect((await words.retrieve('energy of the cell', relevant: true)).weak, isFalse);
  });

  test('the passage before and after the best hit comes along', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    final id = await noteWith(repo, 'Chapter', ['${'Intro sentence. ' * 40}\n\n${'The zeppelin hangar is in Friedrichshafen. ' * 15}\n\n${'Closing remarks and thanks. ' * 25}']);
    final found = await wordsOnly(repo).retrieve('zeppelin hangar Friedrichshafen', notes: 1, relevant: true);
    expect(found.notes.single.id, id);
    expect(found.passages.map((p) => p.text).join('\n'), contains('zeppelin'));
    expect(found.passages.length, greaterThan(1));
  });

  test('the background makes the passages once and a question then needs no reading of notes', () async {
    final (repo, bio, law, trip) = await notes();
    // (the notes of the other tests have been read already)
    await repo.database.delete('notes', where: 'id NOT IN (?, ?, ?)', whereArgs: [bio, law, trip]);
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    final total = (await repo.listNotes()).length;
    expect(await knowledge.indexInBackground(batch: 2, pdf: false), total - 2);
    expect(await knowledge.indexInBackground(batch: 100, pdf: false), 0);
    expect(await repo.knowledge.chunkState(bio), isNotNull);
    expect(await repo.knowledge.chunkState(trip), isNotNull);
    final read = embedder.calls;
    final found = await knowledge.retrieve('Which organelle produces energy and ATP in the cell?', relevant: true);
    expect(found.notes.first.id, bio);
    expect(embedder.calls, read + 1, reason: 'only the question is read');
    // a changed note is made again
    final n = (await repo.loadNote(bio))!;
    n.textBoxes[0]!.first.controller.text = 'Ribosomes make proteins.';
    await repo.saveNote(n);
    expect(await knowledge.indexInBackground(pdf: false), 0);
    expect((await knowledge.retrieve('Ribosomes make proteins', relevant: true)).passages.first.text, contains('Ribosomes'));
  });

  test('the background holds no note to find out what changed, and takes the newest in once', () async {
    final (repo, _, _, _) = await notes();
    await repo.database.delete('notes', where: "title NOT IN ('Biology', 'Contract law', 'Holiday')");
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true, maxCachedNotes: 1);
    expect(await knowledge.indexInBackground(batch: 100, pdf: false), 0);
    expect(knowledge.cachedNoteCount, 1);
    final held = knowledge.cachedNoteIds;
    final read = embedder.calls;
    expect(await knowledge.indexInBackground(batch: 100, pdf: false), 0);
    expect(knowledge.cachedNoteIds, held);
    expect(embedder.calls, read);
  });

  test('a question reaches every note, also those the sentence model has not read, and reads nothing but itself', () async {
    final (repo, bio, _, _) = await notes();
    final old = await repo.createNote(title: 'Old');
    final n = (await repo.loadNote(old))!;
    n.textBoxes[0] = [TextBoxWidgetModel(id: 'old0', position: const Offset(10, 10), initialText: 'The quokka lives on Rottnest Island.')];
    await repo.saveNote(n);
    await repo.database.update('notes', {'updated_at': 1000}, where: 'id = ?', whereArgs: [old]);
    // (more notes than one question used to read or load)
    await repo.database.transaction((txn) async {
      final row = (await txn.query('notes', where: 'id = ?', whereArgs: [old])).single;
      for (var i = 0; i < 300; i++) {
        await txn.insert('notes', {...row, 'id': 'many$i', 'title': 'Shopping $i', 'updated_at': 100000 + i});
      }
    });
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    final found = await knowledge.retrieve('Where does the quokka live?', relevant: true);
    expect(found.notes.first.id, old);
    expect(found.byWords, greaterThan(300));
    expect(embedder.calls, 1, reason: 'only the question is read');

    // the background reads what a question looked in, and then nothing is left that is known by its words only
    await repo.database.delete('notes', where: "id LIKE 'many%'");
    expect(await knowledge.indexInBackground(batch: 1000, pdf: false), 0);
    expect((await knowledge.retrieve('Where does the quokka live?', relevant: true)).byWords, 0);

    // a changed line costs one passage; a new start of the app reads nothing again
    final b = (await repo.loadNote(bio))!;
    b.textBoxes[0]!.first.controller.text = 'Ribosomes make proteins.';
    await repo.saveNote(b);
    final before = embedder.calls;
    expect(await knowledge.indexInBackground(batch: 1000, pdf: false), 0);
    expect(embedder.calls, before + 1);
    final next = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    expect((await next.retrieve('Ribosomes make proteins', relevant: true)).byWords, 0);
    expect(embedder.calls, before + 2);
    await repo.database.delete('notes', where: 'id = ?', whereArgs: [old]);
  });

  test('retrieve and similarPassages offload scoring to an isolate above 500 passages and clearCache resets caches', () async {
    final (repo, bio, _, trip) = await notes();
    await repo.database.delete('notes', where: 'id != ? AND id != ?', whereArgs: [bio, trip]);
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    await knowledge.analyse(bio);
    final sampleVec = (await repo.knowledge.chunksOf(bio)).firstWhere((c) => c.vector != null).vector!;
    final filler = await repo.createNote(title: 'Big Filler');
    await repo.knowledge.saveChunks(
      filler,
      '${embedder.modelId}#2',
      123,
      [
        for (var i = 0; i < 520; i++)
          StoredChunk(i, 'Page ${i + 1}', 'Unrelated filler passage number $i about chairs and tables.', sampleVec),
      ],
    );
    await repo.database.transaction((txn) async {
      for (var i = 0; i < 520; i++) {
        await txn.insert('text_boxes', {
          'id': 'f$i',
          'note_id': filler,
          'page_index': i,
          'x': 0,
          'y': 0,
          'width': 100,
          'height': 40,
          'text': 'Unrelated filler passage number $i about chairs and tables.',
        });
      }
    });

    final retrieved = await knowledge.retrieve('Mitochondria produce energy and ATP in the cell', relevant: true);
    expect(retrieved.notes.first.id, bio);

    const text = 'Mitochondria produce the energy of the cell, they make ATP. The nucleus holds the DNA.';
    final similar = await knowledge.similarPassages(text, exceptNote: trip, max: 5, from: 0.3);
    expect(similar.any((p) => p.noteId == bio), isTrue);

    knowledge.clearCache();
    final again = await knowledge.retrieve('Mitochondria produce energy and ATP in the cell', relevant: true);
    expect(again.notes.first.id, bio);
  });

  test('text read from a PDF later is part of what the notes say, and a locked note never is', () async {
    final (repo, bio, _, _) = await notes();
    final knowledge = wordsOnly(repo);
    await knowledge.indexInBackground(batch: 100, pdf: false);
    expect((await knowledge.retrieve('stalactites stalagmites caverns', relevant: true)).passages, isEmpty);
    await repo.text.savePdfText(bio, ['Stalactites and stalagmites grow in caverns.']);
    final found = await knowledge.retrieve('stalactites stalagmites caverns', relevant: true);
    expect(found.passages.map((p) => p.text).join(' '), contains('Stalactites'));
    expect(found.notes.first.id, bio);
    await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [bio]);
    expect((await knowledge.retrieve('stalactites stalagmites caverns', relevant: true)).passages, isEmpty);
  });

  test('the assistant of all notes searches, asks before it files, and has no tools of an open note', () async {
    final (repo, bio, _, _) = await notes();
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    final model = FakeModel();
    final replies = <String>[
      '<tool>{"name":"notes.search","args":{"query":"Mitochondria"}}</tool>',
      '<tool>{"name":"note.insertText","args":{"text":"x"}}</tool>',
      '<tool>{"name":"notes.favorite","args":{"id":"$bio","on":true}}</tool>',
      'Starred it.',
    ];
    model.respond = (_) => replies.removeAt(0);
    var changed = 0;
    final chat = AssistantChat(
      ai: AiService(providers: [model]),
      knowledge: knowledge,
      agent: NoteAgent(api: NotesAgentApi(repo, isOpen: (_) => false)),
      granted: const {ExtensionPermission.notesReadAll},
      onChanged: () => changed++,
    );
    final done = chat.ask('Star my biology note');
    // (real database work is going on: wait until it asks, not for a number of turns)
    for (var i = 0; i < 200 && !(chat.messages.last.steps.isNotEmpty && chat.messages.last.steps.last.state == AgentStepState.asking); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    final steps = chat.messages.last.steps;
    expect(steps.map((s) => s.state), [AgentStepState.done, AgentStepState.failed, AgentStepState.asking], reason: 'reading is granted, the in-note tool does not exist, filing asks');
    expect(model.prompts.first.system, contains('no note is open'));
    expect(model.prompts.first.system, isNot(contains('note.insertText {')));
    chat.decide(AgentChoice.once);
    await done;
    expect(chat.messages.last.text, 'Starred it.');
    expect(changed, 1);
    expect((await repo.listNotes()).firstWhere((n) => n.id == bio).favorite, isTrue);
  });

  test('the answer says how many notes it looked at, kept with the conversation (and an older kept one without it still loads)', () async {
    final (repo, _, _, _) = await notes();
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
    final model = FakeModel()..respond = (_) => 'Mitochondria make ATP.';
    String? kept;
    final chat = AssistantChat(ai: AiService(providers: [model]), knowledge: knowledge, saveChat: (j) async => kept = j);
    await chat.ask('Which organelle produces energy and ATP in the cell?');
    expect(chat.messages.last.notesLooked, greaterThan(0));
    await chat.ask('thanks');
    expect(chat.messages.last.notesLooked, 0, reason: 'a greeting reads no note');
    final saved = jsonDecode(kept!) as List;
    expect([for (final m in saved) (m as Map)['n']], [null, chat.messages[1].notesLooked, null, 0]);
    final again = AssistantChat(ai: AiService(providers: [model]), knowledge: knowledge, loadChat: () async => kept);
    await again.restoreChat();
    expect(again.messages.map((m) => m.notesLooked), [null, chat.messages[1].notesLooked, null, 0]);
    final old = AssistantChat(ai: AiService(providers: [model]), knowledge: knowledge, loadChat: () async => '[{"u":true,"t":"hi"},{"u":false,"t":"hello"}]');
    await old.restoreChat();
    expect(old.messages.last.notesLooked, isNull);
  });

  test('a long note named with @ gives the passages that fit the question, at most a quarter of the room for all mentions', () async {
    final text = [for (var i = 0; i < 400; i++) i == 300 ? 'The zebra crossing rule is explained here in detail.' : 'Filler sentence number $i about nothing at all.'].join(' ');
    final model = FakeModel()..respond = (_) => 'ok';
    final chat = AssistantChat(
      ai: AiService(providers: [model]),
      index: () async => DocumentIndex(const []),
      lookup: NoteLookup(find: (q) async => const [], read: (id, limit) async => text.length > limit ? text.substring(0, limit) : text),
    );
    await chat.ask('What about the zebra crossing in @Long?', refs: const [NoteRef('n1', 'Long')]);
    final user = model.prompts.single.user;
    expect(user, contains('[Long (id n1)]'));
    expect(user, contains('zebra crossing rule'));
    expect(user, contains('read the rest with notes.read'));
    final from = user.indexOf('[Long (id n1)]');
    expect(user.length - from, lessThan(model.contextChars ~/ 4 + 500), reason: 'a quarter of the room, with the id and the hint');
  });

  group('the tools of the assistant of all notes are its way to the notes', () {
    Future<(NoteRepository, NoteKnowledge, NotesAgentApi, String)> setUp() async {
      final (repo, bio, _, _) = await notes();
      final embedder = FakeEmbedder();
      final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => true), ready: () => true);
      final api = NotesAgentApi(repo, isOpen: (_) => false)..notesKnowledge = knowledge;
      return (repo, knowledge, api, bio);
    }

    test('notes.search gives ranked passages with their page and score, from the passage search', () async {
      final (_, _, api, bio) = await setUp();
      final seen = <NoteHit>[];
      api.onNotesSeen = seen.addAll;
      final found = await api.searchNotes('Which organelle produces energy and ATP in the cell?', limit: 3);
      expect(found, isNotEmpty);
      expect(found.length, lessThanOrEqualTo(3));
      expect(found.first['id'], bio);
      expect(found.first['title'], 'Biology');
      expect(found.first['page'], 1);
      expect(found.first['snippet'], contains('Mitochondria'));
      expect(found.first['score'], isA<double>());
      expect(seen.first.label, 'Page 1');
      expect(seen.first.noteId, bio);
    });

    test('without a passage search it is the words; a locked note is read by neither', () async {
      final (repo, _, api, bio) = await setUp();
      final withModel = api.notesKnowledge;
      api.notesKnowledge = null;
      // (the database is shared by the tests: look at this note only)
      final found = (await api.searchNotes('mitochondria')).where((m) => m['id'] == bio);
      expect(found.single.containsKey('page'), isFalse);
      await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [bio]);
      expect((await api.searchNotes('mitochondria')).where((m) => m['id'] == bio), isEmpty);
      api.notesKnowledge = withModel;
      expect((await api.searchNotes('mitochondria energy ATP')).where((m) => m['id'] == bio), isEmpty);
      expect(() => api.readNote(bio), throwsA(isA<ExtensionError>()));
    });

    test('by the words alone: notes with all the telling words come first, then some of them, rare ones counting more', () async {
      final (repo, _, api, _) = await setUp();
      api.notesKnowledge = null;
      Future<String> add(String title, String text) async {
        final id = await repo.createNote(title: title);
        final note = (await repo.loadNote(id))!..documentText = text;
        await repo.saveNote(note);
        return id;
      }

      final all = await add('Zq one', 'The zyxel gadget has a frobnicator.');
      final rare = await add('Zq two', 'A wibblewort grows here.');
      final common = [for (var i = 0; i < 3; i++) await add('Zq common $i', 'The gadget, the gadget, the gadget.')];
      Future<List<Object?>> found(String query, [int limit = 20]) async => [for (final m in await api.searchNotes(query, limit: limit)) m['id']];

      // (a question asked as a sentence: its small words are nowhere asked for)
      final hits = await found('Where is the zyxel frobnicator and the gadget?');
      expect(hits.first, all);
      expect(hits, containsAll(common));
      final two = await found('gadget wibblewort');
      expect(two.first, rare);
      expect(two, containsAll([all, ...common]));
      // a note with all of them is not pushed out by ones with some
      expect(await found('zyxel gadget', 1), [all]);
      // accents and endings do not matter
      expect(await found('gädgets frobnicators zyxel', 1), [all]);
      // small words alone are looked for as before: all of them
      expect(await found('the has a'), contains(all));
      expect(await found('the has a'), isNot(contains(rare)));
    });

    test('notes.read goes page by page', () async {
      final (_, _, api, bio) = await setUp();
      final whole = await api.readNote(bio);
      expect(whole['pages'], 1);
      expect('${whole['text']}', contains('Page 1:'));
      final one = await api.readNote(bio, page: 1);
      expect('${one['text']}', contains('nucleus'));
      expect(() => api.readNote(bio, page: 0), throwsA(isA<ExtensionError>()));
      // (past the end is the last page, with a word about it, not a wasted call)
      final past = await api.readNote(bio, page: 38);
      expect(past['page'], 1);
      expect('${past['text']}', allOf(contains('there is no page 38'), contains('nucleus')));
      final hits = await api.searchNotes('mitochondria energy ATP');
      expect(hits.firstWhere((m) => m['id'] == bio)['pages'], 1);
    });

    AssistantChat chatWith(_ToolModel model, NoteKnowledge knowledge, NotesAgentApi api) =>
        AssistantChat(ai: AiService(providers: [model]), knowledge: knowledge, agent: NoteAgent(api: api), granted: const {ExtensionPermission.notesReadAll});

    test('in a chat about all notes "I do not find it" is not the answer before a search', () async {
      final (_, knowledge, api, _) = await setUp();
      final model = _ToolModel(chars: 48000)
        ..replies = [
          const AiToolReply('I do not find it.'),
          const AiToolReply('', [AiToolCall('1', 'notes_search', {'query': 'mitochondria'})]),
          const AiToolReply('In the mitochondria.'),
          // (after a look it stands)
          const AiToolReply('', [AiToolCall('2', 'notes_search', {'query': 'dragons'})]),
          const AiToolReply('Your notes say nothing about dragons.'),
        ];
      final chat = chatWith(model, knowledge, api);
      await chat.ask('Where is the energy of the cell made?');
      expect(chat.messages.last.text, 'In the mitochondria.');
      await chat.ask('And where do dragons live, by my reading?');
      expect(chat.messages.last.text, 'Your notes say nothing about dragons.');
      expect(model.replies, isEmpty);
    });

    test('in a chat about all notes there is no open note: a change to one is asked about, a new note is not', () async {
      final (_, knowledge, api, bio) = await setUp();
      final model = _ToolModel(chars: 48000)
        ..replies = [
          AiToolReply('', [AiToolCall('1', 'notes_create', const {'title': 'Sum', 'text': 'x'}), AiToolCall('2', 'notes_trash', {'id': bio})]),
          const AiToolReply('Left it.'),
        ];
      final chat = chatWith(model, knowledge, api);
      final done = chat.ask('Make a note that sums up what I read last and trash that one');
      for (var i = 0; i < 50 && !chat.messages.last.steps.any((s) => s.state == AgentStepState.asking); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect([for (final s in chat.messages.last.steps) (s.tool!.name, s.state)], [('notes.create', AgentStepState.done), ('notes.trash', AgentStepState.asking)]);
      chat.decide(AgentChoice.deny);
      await done;
    });

    for (final acting in [false, true]) {
      test('a model that takes tools is given the passages that fit and may search again, and what it found can be cited (${acting ? 'agent' : 'ask'})', () async {
        final (_, knowledge, api, bio) = await setUp();
        final model = _ToolModel(chars: 48000)
          ..replies = [
            const AiToolReply('', [AiToolCall('s1', 'notes_search', {'query': 'mitochondria energy ATP'})]),
            const AiToolReply('They make ATP [Biology - Page 1].'),
            // (asked for something to be written and nothing was: the model is told so once, and answers again)
            if (acting) const AiToolReply('They make ATP [Biology - Page 1].'),
          ];
        final chat = chatWith(model, knowledge, api);
        final done = chat.ask(acting ? 'Write down what mitochondria do' : 'What do mitochondria do?');
        for (var i = 0; i < 200 && chat.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          if (chat.messages.last.steps.any((s) => s.state == AgentStepState.asking)) chat.decide(AgentChoice.always);
        }
        await done;
        final first = model.prompts.first;
        expect(first.user, contains('Mitochondria produce'), reason: 'the passages that fit are given, so the usual question needs one round');
        expect(first.system, contains('passages'));
        final result = model.prompts.last.history.firstWhere((t) => t.resultOf == 's1').text;
        expect(result, contains('[Biology - Page 1]'));
        expect(result, matches(RegExp(r'note id id\d')));
        final answer = chat.messages.last;
        expect(answer.text, 'They make ATP [Biology - Page 1].');
        expect(answer.known.map((k) => k.mark), contains('Biology - Page 1'));
        expect(answer.sources.map((s) => s.noteId), contains(bio));
        expect(answer.given, contains('[Biology - Page 1]'));
        expect(answer.check?.unknown, isEmpty);
      });
    }

    test('a model that cannot call tools is given the passages as before', () async {
      final (_, knowledge, api, _) = await setUp();
      final model = FakeModel('They make ATP.');
      final chat = AssistantChat(ai: AiService(providers: [model]), knowledge: knowledge, agent: NoteAgent(api: api), granted: const {ExtensionPermission.notesReadAll});
      await chat.ask('What do mitochondria do with ATP and energy?');
      expect(model.prompts.single.user, contains('Mitochondria produce'));
    });

    test('a result is cut at a quarter of the room with a way to read on, and a turn has a budget for all of its results', () async {
      final (repo, knowledge, api, _) = await setUp();
      final id = await repo.createNote(title: 'Long');
      final n = (await repo.loadNote(id))!;
      n.textBoxes[0] = [TextBoxWidgetModel(id: 'long', position: const Offset(10, 10), initialText: List.filled(3000, 'lorem ipsum dolor').join(' '))];
      await repo.saveNote(n);
      final model = _ToolModel(chars: 20000)
        ..replies = [
          AiToolReply('', [AiToolCall('r0', 'notes_read', {'id': id})]),
          AiToolReply('', [AiToolCall('r1', 'notes_read', {'id': id, 'page': 1})]),
          const AiToolReply('', [AiToolCall('r2', 'notes_search', {'query': 'lorem ipsum'})]),
          const AiToolReply('Enough.'),
        ];
      final chat = AssistantChat(ai: AiService(providers: [model])..setInputSize(AiInputSize.full), knowledge: knowledge, agent: NoteAgent(api: api), granted: const {ExtensionPermission.notesReadAll});
      await chat.ask('Read the long note to me');
      final results = [for (final t in model.prompts.last.history) if (t.resultOf != null) t.text];
      expect(results, hasLength(3));
      expect(results[0].length, lessThan(5400));
      expect(results[0], contains('Truncated: 5000 of'));
      expect(results[0], contains('notes.read with "page" N'));
      expect(results[2], contains('not shown'));
      expect(chat.messages.last.text, 'Enough.');
    });
  });
}

class _Named extends FakeEmbedder {
  _Named(this.modelId);
  @override
  final String modelId;
}

class _ToolModel extends FakeModel implements ToolCalling {
  _ToolModel({this.chars = 3000});
  final int chars;
  @override
  int get contextChars => chars;
  List<AiToolReply> replies = [];

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    return replies.removeAt(0);
  }
}
