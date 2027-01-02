import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/note_merge.dart';
import 'package:notes/export/pdf_ink_text.dart';
import 'package:notes/ink/ink_clusters.dart';
import 'package:notes/ink/ink_looks.dart';
import 'package:notes/ink/ink_recognizer.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/widgets/shown_ink_text.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'ink_prefetch_test.dart' show word;
import 'support/temp_dir.dart';

class _Reader extends InkRecognizer {
  @override
  Future<String> recognize(List<DrawingStroke> strokes) async => 'hello there';
  @override
  HandwritingStatus get status => HandwritingStatus.installed;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  int get sizeMb => 1;
  @override
  Future<void> load() async {}
  @override
  Future<void> install() async {}
  @override
  Future<void> remove() async {}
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

class _Device implements DeviceAuth {
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> authenticate(String reason) async => true;
}

/// A note with the word "a" at (100, 100) shown as [text].
({NoteData note, InkLook look}) shownNote({String id = 'n', String text = 'hello', int at = 1000, bool edited = false}) {
  final strokes = word('a', 100, 100);
  var look = makeInkLook(strokes, text, strokes, at: at);
  if (edited) look = look.copyWith(edited: true);
  final note = NoteData(id: id, title: 'T', inkLooks: {look.id: look});
  note.strokes = {0: strokes};
  return (note: note, look: look);
}

void move(DrawingStroke s, Offset by) {
  final moved = [for (final p in s.points) p + by];
  s.points
    ..clear()
    ..addAll(moved);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  group('which writing is shown as text', () {
    test('the writing of a look is hidden and its text stands where it is', () {
      final (:note, :look) = shownNote();
      final found = pageLooks(note.inkLooks, note.strokes[0]!);
      expect(found.shown.single.look.text, 'hello');
      expect(found.hidden, hasLength(4));
      expect(found.changed, isEmpty);
      expect(found.at(found.shown.single.bounds.center)?.look.id, look.id);
    });

    test('a stroke erased brings the ink back and says so; put back, the text is there again', () {
      final (:note, look: _) = shownNote();
      final strokes = note.strokes[0]!;
      final erased = strokes.removeLast();
      var found = pageLooks(note.inkLooks, strokes);
      expect(found.shown, isEmpty);
      expect(found.hidden, isEmpty);
      expect(found.changed, hasLength(1));
      strokes.add(erased); // (undo)
      found = pageLooks(note.inkLooks, strokes);
      expect(found.shown, hasLength(1));
      expect(found.changed, isEmpty);
    });

    test('writing added to the block is a change; writing that was beside it already, or is far away, is not', () {
      final strokes = word('a', 100, 100);
      final beside = word('b', 185, 100, n: 1).single;
      final look = makeInkLook(strokes, 'hello', [...strokes, beside], at: 1);
      final looks = {look.id: look};
      final far = word('c', 100, 500, n: 1).single;
      expect(pageLooks(looks, [...strokes, beside, far]).shown, hasLength(1));
      final added = word('d', 185, 102, n: 1).single;
      final found = pageLooks(looks, [...strokes, beside, added]);
      expect(found.shown, isEmpty);
      expect(found.changed, hasLength(1));
      // (the line being drawn counts for nothing until it is finished)
      expect(pageLooks(looks, [...strokes, beside, added], skip: added).shown, hasLength(1));
    });

    test('moving the whole block with its text is not a change, also onto other writing', () {
      final (:note, :look) = shownNote();
      final strokes = note.strokes[0]!;
      final there = word('b', 300, 400, n: 1).single;
      for (final s in strokes) {
        move(s, const Offset(200, 300));
      }
      final found = pageLooks(note.inkLooks, [...strokes, there]);
      expect(found.shown, hasLength(1));
      expect(note.inkLooks[look.id]!.x, closeTo(look.x + 200, 0.01));
      expect(note.inkLooks[look.id]!.at, look.at, reason: 'no choice was made');
    });

    test('a selected look, or one on a hidden layer, is left as ink with nothing said', () {
      final (:note, :look) = shownNote();
      final strokes = note.strokes[0]!;
      expect(pageLooks(note.inkLooks, strokes, open: {strokes.first.id}).isEmpty, isTrue);
      expect(pageLooks(note.inkLooks, strokes, visible: (_) => false).isEmpty, isTrue);
      expect(note.inkLooks[look.id]!.shown, isTrue);
    });

    test('of two looks over the same strokes the later choice has them, also when it was ink', () {
      final strokes = word('a', 100, 100);
      final whole = makeInkLook(strokes, 'whole', strokes, at: 10);
      final part = makeInkLook(strokes.sublist(0, 2), 'part', strokes, at: 20);
      expect(pageLooks({whole.id: whole, part.id: part}, strokes).shown.single.look.text, 'part');
      final inked = part.copyWith(shown: false, at: 30);
      expect(pageLooks({whole.id: whole, part.id: inked}, strokes).isEmpty, isTrue);
      final looks = {whole.id: whole};
      putInkLook(looks, part);
      expect(looks[whole.id]!.shown, isFalse);
      expect(looks[whole.id]!.at, 20);
    });

    test('a look is named by the ids of its strokes, the same in every run and order', () {
      expect(InkLook.idOf(['b', 'a']), InkLook.idOf(['a', 'b']));
      expect(InkLook.idOf(['a', 'b']).length, 24);
    });
  });

  group('kept with the note', () {
    late Directory dir;
    late NoteRepository repo;
    late NoteFileService files;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('show_as_text');
      addTearDown(() => deleteTreeSync(dir));
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('notes');
      repo = NoteRepository(db);
      files = NoteFileService(repo, supportDirectory: () async => dir);
    });

    Future<String> saved({bool edited = false, String text = 'hello'}) async {
      final id = await repo.createNote(title: 'T');
      final (:note, :look) = shownNote(id: id, edited: edited, text: text);
      await repo.saveNote(note);
      return id;
    }

    test('it round-trips through a save and the note file, and a file without it opens', () async {
      final id = await saved();
      final loaded = (await repo.loadNote(id))!;
      expect(loaded.inkLooks.values.single.text, 'hello');
      expect(pageLooks(loaded.inkLooks, loaded.strokes[0]!).shown, hasLength(1), reason: 'the strokes read back are the ones it was made of');

      final bytes = (await files.exportBytes(id))!;
      expect(decodeNoteFile(bytes).note.inkLooks.values.single.ids, loaded.inkLooks.values.single.ids);
      final copy = await files.importBytes(bytes, id: 'copy-of-it');
      final there = (await repo.loadNote(copy.noteId))!;
      expect(pageLooks(there.inkLooks, there.strokes[0]!).shown, hasLength(1));

      loaded.inkLooks.clear();
      await repo.saveNote(loaded);
      expect((await repo.loadNote(id))!.inkLooks, isEmpty);
      expect(decodeNoteFile((await files.exportBytes(id))!).note.inkLooks, isEmpty);
    });

    test('what is not a look is left out', () {
      expect(inkLooksFromJson('nonsense'), isEmpty);
      expect(inkLooksFromJson([{'ids': [], 'print': 'x', 'text': 'y', 'at': 1}, 3]), isEmpty);
    });

    test('a merge of two devices keeps the later choice and every stroke; a look an older app left out is kept', () async {
      final id = await saved();
      final base = (await files.exportBytes(id))!;
      Future<Uint8List> changed(void Function(NoteData n) change) async {
        await files.restoreDeliberately(id, base);
        final n = (await repo.loadNote(id))!;
        change(n);
        await repo.saveNote(n);
        return (await files.exportBytes(id))!;
      }

      final edited = await changed((n) => n.inkLooks.updateAll((_, l) => l.copyWith(text: 'edited here', at: 5000)));
      final inked = await changed((n) => n.inkLooks.updateAll((_, l) => l.copyWith(shown: false, at: 9000)));
      for (final (local, theirs) in [(edited, inked), (inked, edited)]) {
        final merged = NoteMerge.merge(base: NoteMerge.slim(base)!, local: local, theirs: theirs)!;
        final note = decodeNoteFile(merged.bytes).note;
        expect(note.inkLooks.values.single.shown, isFalse);
        expect(note.strokes[0], hasLength(4));
        expect(merged.conflicts, 0);
      }

      final olderApp = await changed((n) {
        n.inkLooks.clear();
        n.title = 'renamed by an older app';
      });
      final merged = NoteMerge.merge(base: NoteMerge.slim(base)!, local: edited, theirs: olderApp)!;
      final note = decodeNoteFile(merged.bytes).note;
      expect(note.inkLooks.values.single.text, 'edited here');
      expect(note.title, 'renamed by an older app');

      // (put in without a merge, as when nothing was changed here: the look stays; a backup put back on purpose is taken as it is)
      await files.restoreDeliberately(id, edited);
      await files.restoreInto(id, olderApp);
      expect((await repo.loadNote(id))!.inkLooks.values.single.text, 'edited here');
      await files.restoreDeliberately(id, olderApp);
      expect((await repo.loadNote(id))!.inkLooks, isEmpty);
    });

    test('a live session passes a look on, both ways', () {
      final host = shownNote().note;
      final guest = NoteData(id: 'g');
      final a = Replica('host'), b = Replica('guest');
      void pass(Replica from, NoteData source, Replica to, NoteData target) {
        for (final op in from.localChanges(source)) {
          to.apply(target, op, makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero), saveImage: (_, _, _) => '', onNoteField: (_, _) {});
        }
      }

      pass(a, host, b, guest);
      expect(guest.inkLooks.values.single.text, 'hello');
      guest.inkLooks.updateAll((_, l) => l.copyWith(shown: false, at: 7000));
      pass(b, guest, a, host);
      expect(host.inkLooks.values.single.shown, isFalse);
    });

    test('words typed over writing that is no block are found; a locked note gives nothing away', () async {
      final id = await saved(edited: true, text: 'xylophone');
      expect([for (final t in await repo.text.typedLookTexts(id)) t.text], ['xylophone']);
      expect((await repo.text.searchSources(noteId: id)).map((s) => s.text), contains('xylophone'));

      final locks = NoteLockService(repo, files, deviceAuth: _Device(), vault: _Vault(), iterations: 1000);
      await locks.lockEncrypted(id, 'open sesame');
      expect(await repo.text.typedLookTexts(id), isEmpty);
      final row = (await repo.database.query('notes', where: 'id = ?', whereArgs: [id])).single;
      expect(row['ink_looks'], isNull);
      expect((await repo.text.searchSources()).map((s) => s.text), isNot(contains('xylophone')));
    });
  });

  test('a PDF has the text once: nothing is put under writing that is printed as text', () async {
    final strokes = [...word('a', 100, 100), ...word('b', 100, 500)];
    final clusters = clusterStrokes(0, strokes);
    final text = PdfInkText(known: {for (final c in clusters) c.key: c.strokes.first.id.startsWith('a') ? 'first' : 'second'});
    final hidden = Set<DrawingStroke>.identity()..addAll(strokes.where((s) => s.id.startsWith('a')));
    expect([for (final l in await text.pageLines(0, strokes)) l.text], ['first', 'second']);
    expect([for (final l in await text.pageLines(0, strokes, hidden: hidden)) l.text], ['second']);
  });

  group('in the editor', () {
    late NoteRepository repo;
    late String id;

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        repo = NoteRepository(db);
        await repo.settings.set('index_handwriting', '0');
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!..strokes = {0: word('a', 150, 300)};
        await repo.saveNote(note);
      });
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, cards: CardRepository(repo.database), handwriting: _Reader())));
      await settleEditor(tester);
    }

    Offset at(WidgetTester tester, double x, double y) {
      final page = find.byKey(const ValueKey('page-0'));
      return tester.getTopLeft(page) + Offset(x, y) * (tester.getSize(page).width / 800);
    }

    Future<void> showByLasso(WidgetTester tester) async {
      await tester.tap(find.text('Draw'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'));
      await tester.pumpAndSettle();
      final g = await tester.startGesture(at(tester, 100, 250), kind: PointerDeviceKind.touch);
      for (final p in [(100.0, 250.0), (520.0, 250.0), (520.0, 420.0), (100.0, 420.0), (100.0, 255.0)]) {
        await g.moveTo(at(tester, p.$1, p.$2));
        await tester.pump();
      }
      await g.up();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('selection-showAsText')));
      for (var i = 0; i < 20 && find.byType(ShownInkText).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pumpAndSettle();
      }
    }

    Future<NoteData> stored(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 3));
      // (a save is several steps, each needing real time and a pump for what follows it)
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      return (await tester.runAsync(() => repo.loadNote(id)))!;
    }

    testWidgets('Show as text keeps the ink, a tap shows it, Show ink switches it back, and no text box is made', (tester) async {
      await open(tester);
      await showByLasso(tester);
      expect(find.byType(ShownInkText), findsOneWidget);
      var note = await stored(tester);
      expect(note.strokes[0], hasLength(4));
      expect(note.inkLooks.values.single.text, 'hello there');
      expect(note.textBoxes.values.expand((b) => b), isEmpty);

      await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them')); // (the pen again)
      await tester.pumpAndSettle();
      await tester.tapAt(at(tester, 180, 310), kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ShownInkText), findsNothing);
      expect(find.byKey(const ValueKey('ink-look-bar')), findsOneWidget);
      expect((await stored(tester)).strokes[0], hasLength(4), reason: 'the tap wrote no dot');
      // (it closes by itself)
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.byType(ShownInkText), findsOneWidget);

      await tester.tapAt(at(tester, 180, 310), kind: PointerDeviceKind.touch);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ink-look-show-ink')));
      await tester.pumpAndSettle();
      expect(find.byType(ShownInkText), findsNothing);
      note = await stored(tester);
      expect(note.inkLooks.values.single.shown, isFalse);
      await closeEditor(tester);
    });

    testWidgets('the first pass of the eraser shows the ink and takes nothing', (tester) async {
      await open(tester);
      await showByLasso(tester);
      await tester.tap(find.byTooltip('Eraser (drawings only)'));
      await tester.pumpAndSettle();
      await tester.tapAt(at(tester, 157, 310), kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 100));
      expect((await stored(tester)).strokes[0], hasLength(4));
      expect(find.byType(ShownInkText), findsNothing, reason: 'the ink is shown');
      await tester.tapAt(at(tester, 157, 310), kind: PointerDeviceKind.touch); // (seen now: it is erased)
      await tester.pumpAndSettle();
      expect((await stored(tester)).strokes[0]!.length, lessThan(4));
      expect(find.byType(ShownInkText), findsNothing);
      await closeEditor(tester);
    });
  });
}
