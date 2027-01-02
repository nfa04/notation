import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/note_text_repository.dart' show InkRead;
import 'package:notes/ink/ink_prefetcher.dart';
import 'package:notes/ink/ink_training.dart';
import 'package:notes/ink/note_ink_reader.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'ink_prefetch_test.dart' show FakeReader, until, word;
import 'devicesync/harness.dart';
import 'support/temp_dir.dart';

/// The person can say what their handwriting reads: kept with the strokes, used by the search and the PDF text at once, never undone by a
/// reader, taken to the other devices by the sync, and kept as a pair to train the reader on.
void main() {
  setUpAll(AppDatabase.initFfi);

  const box = Rect.fromLTRB(0, 0, 10, 10);
  late NoteRepository repo;
  setUp(() async {
    repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    await repo.database.delete('notes'); // (an in-memory database is shared by the tests of a file)
  });

  Future<int> versionOf(String id) async => (await repo.noteHlc(id))!;

  group('storage', () {
    test('a correction is searched at once, and a machine reading of the same strokes does not replace it', () async {
      final id = await repo.createNote(title: 'Lecture');
      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'Pythagoras thorem', bounds: box)], {'k'});
      expect((await repo.text.searchSources(noteId: id)).where((s) => s.place == SearchPlace.handwriting).single.text, 'Pythagoras thorem');

      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'Pythagoras theorem', bounds: box, corrected: true, ids: 'a,b')], {'k'});
      expect((await repo.text.searchSources(noteId: id)).where((s) => s.place == SearchPlace.handwriting).single.text, 'Pythagoras theorem');
      expect(await repo.text.noteText(id), contains('theorem'));

      // another reading of the same strokes (the indexer, an export, a file of another device)
      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'Pythagoras thorem again', bounds: box)], {'k'});
      final kept = (await repo.text.inkTexts(id)).single;
      expect(kept.text, 'Pythagoras theorem');
      expect(kept.corrected, isTrue);
      expect(kept.ids, 'a,b');

      // a later correction replaces it; strokes that changed (the key is not alive any more) drop it
      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'Pythagoras', bounds: box, corrected: true, ids: 'a,b')], {'k'});
      expect((await repo.text.inkTexts(id)).single.text, 'Pythagoras');
      await repo.text.saveInkText(id, const [], {'other'});
      expect(await repo.text.inkTexts(id), isEmpty);
    });

    test('a correction moves the version of the note on (so that the sync takes it away), a machine reading does not', () async {
      final id = await repo.createNote(title: 'Lecture');
      final v0 = await versionOf(id);
      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'read', bounds: box)], {'k'});
      expect(await versionOf(id), v0);
      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'fixed', bounds: box, corrected: true, ids: 'a')], {'k'});
      final v1 = await versionOf(id);
      expect(v1, greaterThan(v0));
      // the same correction kept again (a block that was moved) is no new edit
      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'fixed', bounds: const Rect.fromLTRB(5, 5, 15, 15), corrected: true, ids: 'a')], {'k'});
      expect(await versionOf(id), v1);
    });

    test('the pairs to train on: corrected writing of notes that are not locked or in the trash, with text, that is not only a formula', () async {
      Future<String> noteWith(String title, List<InkText> texts) async {
        final id = await repo.createNote(title: title);
        await repo.text.saveInkText(id, texts, {for (final t in texts) t.key});
        return id;
      }

      InkText fixed(String key, String text, {String ids = 'a,b'}) => InkText(key: key, page: 0, text: text, bounds: box, corrected: true, ids: ids);
      final good = await noteWith('good', [fixed('k1', 'hello world'), fixed('k2', 'two words'), fixed('empty', ''), fixed('maths', r'$x^2+1$'), fixed('noids', 'no strokes', ids: ''), InkText(key: 'plain', page: 0, text: 'machine', bounds: box)]);
      final locked = await noteWith('locked', [fixed('l1', 'secret')]);
      final trashed = await noteWith('trashed', [fixed('t1', 'gone')]);
      await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [locked]);
      await repo.trashNote(trashed);

      final pairs = await repo.text.inkTrainingPairs();
      expect({for (final p in pairs) p.key}, {'k1', 'k2'});
      final p = pairs.firstWhere((p) => p.key == 'k1');
      expect(p.noteId, good);
      expect(p.text, 'hello world');
      expect(p.strokeIds, ['a', 'b']);
    });
  });

  group('the file and the sync', () {
    test('a correction travels in the note file and counts as a change of the note; a machine reading still does not', () async {
      final id = await repo.createNote(title: 'Lecture');
      final dir = await Directory.systemTemp.createTemp('ink_fix_');
      addTearDown(() => deleteTree(dir));
      final files = NoteFileService(repo, supportDirectory: () async => dir);
      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'read', bounds: box)], {'k'});
      final plain = (await files.exportBytes(id))!;
      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'fixed', bounds: box, corrected: true, ids: 'a,b')], {'k'});
      final withFix = (await files.exportBytes(id))!;
      expect(noteContentDigest(plain), isNot(noteContentDigest(withFix)));
      expect(sameNoteContent(plain, withFix), isFalse);
      final t = decodeNoteFile(withFix).ink.texts.single;
      expect((t.corrected, t.ids, t.text), (true, 'a,b', 'fixed'));
      // (what an older file has: no flag)
      expect(decodeNoteFile(plain).ink.texts.single.corrected, isFalse);

      // another correction of the same strokes is another change; a machine reading is still none
      await repo.text.saveInkText(id, [InkText(key: 'k', page: 0, text: 'fixed again', bounds: box, corrected: true, ids: 'a,b')], {'k'});
      expect(noteContentDigest((await files.exportBytes(id))!), isNot(noteContentDigest(withFix)));
    });

    test('a correction made on one device wins over the machine reading of another, and a machine reading in a file does not undo it', () async {
      final tablet = await repo.createNote(title: 'Tablet');
      final dir = await Directory.systemTemp.createTemp('ink_fix_');
      addTearDown(() => deleteTree(dir));
      final files = NoteFileService(repo, supportDirectory: () async => dir);
      await repo.text.saveInkText(tablet, [InkText(key: 'k', page: 0, text: 'tablet reding', bounds: box)], {'k'});
      final machine = (await files.exportBytes(tablet))!;
      await repo.text.saveInkText(tablet, [InkText(key: 'k', page: 0, text: 'tablet reading', bounds: box, corrected: true, ids: 'a')], {'k'});
      final corrected = (await files.exportBytes(tablet))!;

      // the laptop read it its own way; the tablet's correction arrives and wins
      final laptop = await repo.createNote(title: 'Laptop');
      await repo.text.saveInkText(laptop, [InkText(key: 'k', page: 0, text: 'laptop rading', bounds: box)], {'k'});
      await files.restoreInto(laptop, corrected);
      expect((await repo.text.inkTexts(laptop)).single.text, 'tablet reading');
      expect((await repo.text.inkTexts(laptop)).single.corrected, isTrue);
      expect((await repo.text.inkTexts(laptop)).single.ids, 'a');

      // an older file with the machine reading arrives later: the correction stays
      await files.restoreInto(laptop, machine);
      final kept = (await repo.text.inkTexts(laptop)).single;
      expect((kept.text, kept.corrected), ('tablet reading', true));

      // and a file made to the person's search: the corrected word is found on the laptop
      expect((await repo.text.searchSources(noteId: laptop)).where((s) => s.place == SearchPlace.handwriting).single.text, 'tablet reading');
    });
  });

  group('between two devices', () {
    test('a correction on one device is a newer version of the note, and when it is taken in on the other it wins over what that device read', () async {
      final root = await Directory.systemTemp.createTemp('ink_sync_');
      addTearDown(() => deleteTree(root));
      final laptop = await Device.create('Laptop', root), tablet = await Device.create('Tablet', root);
      addTearDown(() async {
        await laptop.db.close();
        await tablet.db.close();
      });
      Future<void> give(Device from, Device to, String id) async {
        final info = (await from.library.noteInfo(id))!;
        await to.library.applyNote(from.identity.id, info, await from.library.noteBytes(id), data: true, meta: true);
      }

      final n = await laptop.note('Lecture', 'text');
      await laptop.repo.text.saveInkText(n, [InkText(key: 'k', page: 0, text: 'laptop rading', bounds: box)], {'k'});
      await give(laptop, tablet, n);
      await tablet.repo.text.saveInkText(n, [InkText(key: 'k', page: 0, text: 'tablet raiding', bounds: box)], {'k'});
      final before = (await laptop.library.noteInfo(n))!.version;

      await Future<void>.delayed(const Duration(milliseconds: 5));
      await laptop.repo.text.saveInkText(n, [InkText(key: 'k', page: 0, text: 'what I wrote', bounds: box, corrected: true, ids: 'a,b')], {'k'});
      final after = (await laptop.library.noteInfo(n))!;
      expect(after.version, greaterThan(before), reason: 'the sync sees a newer note');
      await give(laptop, tablet, n);

      final got = (await tablet.repo.text.inkTexts(n)).single;
      expect((got.text, got.corrected, got.ids), ('what I wrote', true, 'a,b'));
      // the tablet's reader reads it again later: the correction stays
      await tablet.repo.text.saveInkText(n, [InkText(key: 'k', page: 0, text: 'tablet raiding', bounds: box)], {'k'});
      expect((await tablet.repo.text.inkTexts(n)).single.text, 'what I wrote');
    });
  });

  group('the schema', () {
    test('a database of the version before gets the columns and keeps its readings', () async {
      final dir = await Directory.systemTemp.createTemp('ink_fix_');
      addTearDown(() => deleteTree(dir));
      final path = '${dir.path}/old.db';
      final fresh = await AppDatabase.open(path: path);
      await fresh.insert('notes', {'id': 'n', 'created_at': 1, 'updated_at': 1});
      await fresh.insert('ink_text', {'note_id': 'n', 'key': 'k', 'page_index': 0, 'text': 'old reading', 'left': 0, 'top': 0, 'right': 1, 'bottom': 1});
      await fresh.close();
      final raw = await databaseFactory.openDatabase(path);
      await raw.execute('ALTER TABLE ink_text DROP COLUMN corrected');
      await raw.execute('ALTER TABLE ink_text DROP COLUMN ids');
      await raw.execute('PRAGMA user_version = 81');
      await raw.close();

      final upgraded = await AppDatabase.open(path: path);
      addTearDown(upgraded.close);
      final row = (await upgraded.query('ink_text')).single;
      expect(row['text'], 'old reading');
      expect(row['corrected'], 0);
      expect(row['ids'], isNull);
      final text = NoteRepository(upgraded).text;
      expect((await text.inkTexts('n')).single.corrected, isFalse);
      expect(schemaVersion, greaterThanOrEqualTo(82));
    });
  });

  group('in the editor\'s reader', () {
    test('what the person corrects stays while the strokes are the same: a reader does not read it again, and it is kept with the strokes', () async {
      var reads = 0;
      final reader = FakeReader((s) {
        reads++;
        return 'machine';
      });
      final strokes = {0: word('a', 100, 100)};
      final p = InkPrefetcher(strokes: () => strokes, idle: const Duration(milliseconds: 10));
      addTearDown(p.dispose);
      p.configure(text: reader);
      await until(() => p.readings().isNotEmpty && p.readings().first.text != null);
      final key = p.readings().first.block.key;
      expect(p.textOfBlock(key)!.text, 'machine');
      expect(p.isCorrectedText(key), isFalse);

      expect(p.correctText(key, ' fixed text '), isTrue);
      expect(p.readings().first.text, 'fixed text');
      expect(p.isCorrectedText(key), isTrue);
      p.changed();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(reads, 1, reason: 'nothing is read again');
      expect(p.lookupText(strokes[0]!), 'fixed text');
      final keep = p.toKeep();
      expect(keep.texts.single.text, 'fixed text');
      expect(keep.corrected, {key: 'a0,a1,a2,a3'});

      // a correction that is kept from another time or device replaces a machine reading made here
      final other = InkPrefetcher(strokes: () => strokes, idle: const Duration(milliseconds: 10));
      addTearDown(other.dispose);
      other.configure(text: FakeReader((s) => 'machine two'));
      await until(() => other.readings().isNotEmpty && other.readings().first.text != null);
      other.seed(texts: {key: 'from the tablet'}, corrected: {key: 'a0,a1,a2,a3'});
      expect(other.readings().first.text, 'from the tablet');
      expect(other.isCorrectedText(key), isTrue);
      // and a plain kept text does not
      final third = InkPrefetcher(strokes: () => strokes, idle: const Duration(milliseconds: 10));
      addTearDown(third.dispose);
      third.configure(text: FakeReader((s) => 'machine three'));
      await until(() => third.readings().isNotEmpty && third.readings().first.text != null);
      third.seed(texts: {key: 'kept machine'});
      expect(third.readings().first.text, 'machine three');
    });

    test('the reader saves the correction with the ids of the strokes', () async {
      final saved = <List<InkText>>[];
      var kept = <String, String>{};
      var keptFixed = <String, String>{};
      final strokes = {0: word('a', 100, 100)};
      final r = NoteInkReader(
        noteId: 'n1',
        handwriting: FakeReader((s) => 'machine'),
        math: null,
        idle: const Duration(milliseconds: 20),
        strokes: () => strokes,
        visiblePage: () => 0,
        isQuiet: () => true,
        isOpen: () => true,
        isLocked: () => false,
        ready: () async {},
        indexWanted: () async => true,
        saveIndex: (id, read, alive) async => saved.add(read),
        saveReads: (id, reads) async {},
        loadSaved: (id) async => (texts: kept, unsure: <String, String>{}, reads: const <InkRead>[]),
        loadCorrected: (id) async => keptFixed,
        onProgress: () {},
      );
      addTearDown(r.dispose);
      await r.startIndex();
      await until(() => r.prefetcher != null && r.prefetcher!.readings().isNotEmpty && r.prefetcher!.readings().first.text != null);
      final key = r.prefetcher!.readings().first.block.key;
      r.prefetcher!.correctText(key, 'right');
      await r.saveReadings();
      final last = saved.last.single;
      expect((last.text, last.corrected, last.ids), ('right', true, 'a0,a1,a2,a3'));
      kept = {key: 'right'};
      keptFixed = {key: 'a0,a1,a2,a3'};
    });
  });

  group('the picture of a pair', () {
    testWidgets('is drawn as the reader draws it: a line of the text for a line of the writing', (tester) async {
      await tester.runAsync(() async {
        final strokes = [...word('l1', 100, 100), ...word('l2', 100, 160)];
        final two = await inkTrainingSamples((key: 'k', noteId: 'n', strokeIds: [for (final s in strokes) s.id], text: 'first\nsecond'), strokes);
        expect(two.map((s) => s.text), ['first', 'second']);
        expect(two.first.picture.gridHeight, 10);
        final one = await inkTrainingSamples((key: 'k', noteId: 'n', strokeIds: [for (final s in strokes) s.id], text: 'one line'), strokes, rows: 8);
        expect(one.single.picture.gridHeight, 8);
        // lines that are not as many as the writing's cannot be told apart
        final three = await inkTrainingSamples((key: 'k', noteId: 'n', strokeIds: [for (final s in strokes) s.id], text: 'a\nb\nc'), strokes);
        expect(three, isEmpty);
      });
    });

    testWidgets('loads its strokes from the database by their ids', (tester) async {
      await tester.runAsync(() async {
        final id = await repo.createNote(title: 'Ink');
        final n = (await repo.loadNote(id))!;
        final w = word('w', 100, 100);
        n.strokes[0] = [...w, ...word('other', 100, 400)];
        await repo.saveNote(n);
        final pair = (key: 'k', noteId: id, strokeIds: [for (final s in w) s.id], text: 'word');
        final loaded = await strokesOfTrainingPair(repo.text, pair);
        expect(loaded.map((s) => s.id).toSet(), {for (final s in w) s.id});
        final samples = await inkTrainingSamplesOf(repo.text, pair);
        expect(samples.single.text, 'word');
        await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);
        expect(await strokesOfTrainingPair(repo.text, pair), isEmpty, reason: 'a locked note gives nothing');
      });
    });
  });
}
