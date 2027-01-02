import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/ink_read.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/ink/glm_ocr_service.dart';
import 'package:notes/ink/note_ink_reader.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'ink_prefetch_test.dart' show FakeReader, until, word;
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  group('which reader made a reading', () {
    test('an empty tag is the plain reader, so readings kept before the tag existed stay good for it', () {
      expect(sameInkReader('', 'glm'), isTrue);
      expect(sameInkReader(null, ''), isTrue);
      expect(sameInkReader('glm', 'glm'), isTrue);
      expect(sameInkReader('glm+lora120-abc', 'glm+lora120-abc'), isTrue);
      expect(sameInkReader('glm+lora120-abc', 'glm+lora120-abd'), isFalse); // (same steps, another training)
      expect(sameInkReader('glm+lora120-abc', 'glm'), isFalse); // (the adapter was removed)
      expect(sameInkReader('', 'glm+lora120-abc'), isFalse); // (an adapter was trained)
    });

    test('the tag is kept with the readings and comes back from the database (it is text, not a hash)', () async {
      final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      final id = await repo.createNote(title: 'Tags');
      const box = Rect.fromLTRB(0, 0, 10, 10);
      await repo.text.saveInkText(id, [
        const InkText(key: 'a', page: 0, text: 'old', bounds: box, reader: 'glm'),
        const InkText(key: 'b', page: 0, text: 'mine', bounds: box, corrected: true, ids: 's1', reader: 'glm'),
      ], {'a', 'b'});
      final texts = {for (final t in await repo.text.inkTexts(id)) t.key: t};
      expect(texts['a']!.reader, 'glm');
      expect(texts['b']!.corrected, isTrue);

      // a reading under the same tag is a hit, under another one it counts as stale, and a correction is kept either way
      const now = 'glm+lora64-1x';
      bool fresh(InkText t) => t.corrected || sameInkReader(t.reader, now);
      expect(fresh(texts['a']!), isFalse);
      expect(fresh(texts['b']!), isTrue);
      expect(sameInkReader(texts['a']!.reader, 'glm'), isTrue);

      // the stale row stays in the table (the search still finds it) until it is read again under the new tag; nothing is thrown away
      await repo.text.saveInkText(id, [const InkText(key: 'a', page: 0, text: 'new', bounds: box, reader: now)], {'a', 'b'});
      final after = {for (final t in await repo.text.inkTexts(id)) t.key: t};
      expect((after['a']!.text, after['a']!.reader), ('new', now));
      expect((after['b']!.text, after['b']!.corrected), ('mine', true));
    });

    test('conversions of a selection read by another reader are read again, the formulas stay', () async {
      final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      final id = await repo.createNote(title: 'Reads');
      await repo.text.saveInkReads(id, [
        (key: 'f', ids: '', text: null, latex: r'\frac{1}{2}', place: (page: 0, top: 1.0, left: 2.0)),
        (key: 'p1', ids: 'a,b', text: 'picked', latex: null, place: null),
        (key: 'p2', ids: 'c', text: 'picked too', latex: r'x^2', place: null),
      ], reader: 'glm');

      var reads = {for (final r in await repo.text.inkReads(id, reader: 'glm')) r.key: r};
      expect(reads.keys, {'f', 'p1', 'p2'});
      expect(reads['p1']!.text, 'picked');

      reads = {for (final r in await repo.text.inkReads(id, reader: 'glm+lora64-1x')) r.key: r};
      expect(reads['f']!.latex, r'\frac{1}{2}');
      expect(reads.containsKey('p1'), isFalse); // (nothing left of it)
      expect((reads['p2']!.text, reads['p2']!.latex), (null, r'x^2'));
      // without a tag everything is given, as the export and the assistant want it
      expect((await repo.text.inkReads(id)).length, 3);
    });
  });

  group('a new adapter while the note is open', () {
    late Map<int, List<DrawingStroke>> strokes;
    late List<List<InkText>> saved;

    NoteInkReader open(FakeReader hw, {Map<String, String> kept = const {}, Map<String, String> fixed = const {}}) => NoteInkReader(
          noteId: 'n1',
          handwriting: hw,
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
          loadCorrected: (id) async => fixed,
          onProgress: () {},
        );

    setUp(() {
      strokes = {0: word('a', 100, 100), 1: word('b', 100, 100)};
      saved = [];
    });

    test('readings under the same tag are not read again; under a new tag they are, and are kept with it', () async {
      var n = 0;
      final hw = FakeReader((s) => 'reading ${++n}')..tag = 'glm';
      final r = open(hw);
      addTearDown(r.dispose);
      await r.restore();
      await r.startIndex();
      await until(() => r.prefetcher!.readings().length == 2 && r.prefetcher!.readings().every((x) => x.text != null));
      expect(hw.calls.length, 2);
      await r.saveReadings();
      expect(saved.last.map((t) => t.reader).toSet(), {'glm'});

      // nothing changed: asking again reads nothing
      hw.notifyListeners();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(hw.calls.length, 2);

      // an adapter was trained: both are read again (one at a time, by the usual pacing), and carry the new tag
      hw.tag = 'glm+lora64-1x';
      hw.notifyListeners();
      await until(() => hw.calls.length == 4);
      await until(() => r.prefetcher!.readings().every((x) => x.text != null && x.text!.startsWith('reading') && x.text != 'reading 1' && x.text != 'reading 2'));
      await r.saveReadings();
      expect(saved.last.map((t) => t.reader).toSet(), {'glm+lora64-1x'});

      // and the adapter is removed again: read again once more
      hw.tag = 'glm';
      hw.notifyListeners();
      await until(() => hw.calls.length == 6);
    });

    test('a start with the dictionaries loading late keeps the readings of a German writer: nothing dropped, nothing read again', () async {
      final dir = await Directory.systemTemp.createTemp('glm_start');
      addTearDown(() => deleteTree(dir));
      GlmOcrService service() => GlmOcrService(modelDirectory: () async => dir);

      // the first run: the dictionaries are known, the readings are made and kept with the German prompt
      final first = service()..usePromptFor(const ['de_DE']);
      final hw1 = _GlmTagged(first, (s) => 'reading');
      final r1 = open(hw1);
      addTearDown(r1.dispose);
      await r1.restore();
      await r1.startIndex();
      await until(() => r1.prefetcher!.readings().length == 2 && r1.prefetcher!.readings().every((x) => x.text != null));
      await r1.saveReadings();
      expect(saved.last.map((t) => t.reader).toSet(), {'glm/p-de'});
      final kept = {for (final t in saved.last) t.key: t.text};

      // the next start: the reader asks for its tag at once, the dictionaries come 300 ms later
      final second = service()..waitForPrompt();
      final hw2 = _GlmTagged(second, (s) => 'again');
      final r2 = open(hw2, kept: kept);
      addTearDown(r2.dispose);
      final restored = r2.restore();
      final indexing = r2.startIndex();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(hw2.calls, isEmpty, reason: 'nothing is read or judged before the prompt is known');
      second.usePromptFor(const ['de_DE']);
      await restored;
      await indexing;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(hw2.calls, isEmpty, reason: 'the kept readings are of the same reader, so none is read again');
      expect(r2.prefetcher!.readings().map((x) => x.text).toSet(), {'reading'});
      expect(r2.readerTag, 'glm/p-de');
    });

    test('what the person corrected is not read again, and is saved still corrected', () async {
      final hw = FakeReader((s) => 'machine')..tag = 'glm';
      final r = open(hw);
      addTearDown(r.dispose);
      await r.restore();
      await r.startIndex();
      await until(() => r.prefetcher!.readings().length == 2 && r.prefetcher!.readings().every((x) => x.text != null));
      final key = r.prefetcher!.readings().first.block.key;
      r.prefetcher!.correctText(key, 'mine');

      hw.tag = 'glm+lora64-1x';
      hw.notifyListeners();
      await until(() => hw.calls.length == 3); // (only the other block)
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(hw.calls.length, 3);
      expect(r.prefetcher!.readings().firstWhere((x) => x.block.key == key).text, 'mine');
      await r.saveReadings();
      final mine = saved.last.firstWhere((t) => t.key == key);
      expect((mine.text, mine.corrected), ('mine', true));
    });
  });
}

/// A fake reader whose tag is the real service's (the prompt and the adapter in it).
class _GlmTagged extends FakeReader {
  _GlmTagged(this.service, String Function(List<DrawingStroke>) say) : super(say) {
    service.addListener(notifyListeners);
  }
  final GlmOcrService service;
  @override
  Future<String> readerTag() => service.readerTag();
}
