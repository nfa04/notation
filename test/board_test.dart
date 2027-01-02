import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/note_delta.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/link_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/note_export_service.dart';
import 'package:notes/export/note_markdown.dart';
import 'package:image/image.dart' as img;
import 'package:notes/export/image_export.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/canvas_view.dart';
import 'package:notation_content/models/connector.dart';
import 'package:notes/models/note_card.dart';
import 'package:notation_content/models/page_format.dart';
import 'package:notation_content/models/stroke_label.dart';
import 'package:notes/editor/board_controller.dart';
import 'package:notes/screens/board_new.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

TextBoxWidgetModel _card(String id, String noteId, String title, Offset at) =>
    TextBoxWidgetModel(id: id, position: at, size: const Size(noteCardWidth, noteCardHeight), initialText: noteCardText(noteId, title));

DrawingStroke _connector(String from, String to, {String? label, Offset at = Offset.zero}) => DrawingStroke(
      id: 'conn',
      color: Colors.black,
      width: 2,
      points: [at + const Offset(340, 156), at + const Offset(500, 156)],
      link: StrokeLink(from: LinkEnd.to(from), to: LinkEnd.to(to)),
      label: label == null ? null : StrokeLabel(text: label),
    );

NoteData _board() => NoteData(id: 'board', title: 'Board')
  ..pageFormat = PageFormat.board
  ..textBoxes = {
    0: [
      _card('c1', 'n1', 'Alpha', const Offset(100, 100)),
      _card('c2', 'n2', 'Beta', const Offset(500, 100)),
      TextBoxWidgetModel(id: 't', position: const Offset(100, 400), initialText: 'A loose idea'),
    ]
  }
  ..strokes = {0: [_connector('c1', 'c2', label: 'depends on')]};

void main() {
  setUpAll(AppDatabase.initFfi);

  group('a card', () {
    test('is a text box with one link to a note; anything else is not a card', () {
      expect(noteCardId(noteCardText('abc-1', 'My [note]')), 'abc-1');
      expect(noteCardId('  [x](note:abc)  \n'), 'abc');
      expect(noteCardId('text [x](note:abc)'), isNull);
      expect(noteCardId('[x](https://example.org)'), isNull);
      expect(noteCardId('[a](note:1) [b](note:2)'), isNull);
    });

    test('a board is an infinite canvas of its own kind, and not one of the papers', () {
      expect(PageFormat.board.isInfinite, isTrue);
      expect(PageFormat.board.isBoard, isTrue);
      expect(PageFormat.infinite.isBoard, isFalse);
      expect(PageFormat.papers, isNot(contains(PageFormat.board)));
    });

    test('the colour of a folder is the same every time', () {
      expect(folderColour('folder-1'), folderColour('folder-1'));
      expect(folderColour('folder-1'), isNot(folderColour('folder-2')));
    });
  });

  group('storage, files and sync', () {
    test('cards and the connector between them are saved and read back from the database', () async {
      final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      final id = await createBoard(repo);
      final note = (await repo.loadNote(id))!;
      expect(note.pageFormat, PageFormat.board);
      note.textBoxes = {0: [_card('c1', 'n1', 'Alpha', canvasOrigin + const Offset(100, 100)), _card('c2', 'n2', 'Beta', canvasOrigin + const Offset(500, 100))]};
      note.strokes = {0: [_connector('c1', 'c2', label: 'depends on', at: canvasOrigin)]};
      await repo.saveNote(note);
      final back = (await repo.loadNote(id))!;
      expect(back.pageFormat, PageFormat.board);
      expect([for (final b in back.textBoxes[0]!) noteCardId(b.text)], ['n1', 'n2']);
      expect(back.strokes[0]!.single.link!.from.item, 'c1');
      expect(back.strokes[0]!.single.link!.to.item, 'c2');
      expect(back.strokes[0]!.single.label!.text, 'depends on');
    });

    test('a .notation file keeps the board, its cards and the labelled connector', () {
      final parsed = decodeNoteFile(encodeNoteFile(NoteFileParts(_board())));
      final n = parsed.note;
      expect(n.pageFormat, PageFormat.board);
      expect([for (final b in n.textBoxes[0]!) noteCardId(b.text)], ['n1', 'n2', null]);
      expect(n.strokes[0]!.single.link!.to.item, 'c2');
      expect(n.strokes[0]!.single.label!.text, 'depends on');
    });

    test('cards and connectors go from one copy to another as elements, and a moved card is a change to that card', () {
      final a = Replica('a'), b = Replica('b');
      final noteA = _board(), noteB = NoteData(id: 'board');
      TextBoxWidgetModel makeBox(String id) => TextBoxWidgetModel(id: id, position: Offset.zero);
      bool take(CollabOp op) => b.apply(noteB, op, makeBox: makeBox, saveImage: (id, bytes, ext) => '', onNoteField: (f, d) => Replica.applyNoteField(noteB, f, d));
      for (final op in a.localChanges(noteA)) {
        expect(take(op), isTrue);
      }
      expect(noteB.pageFormat, PageFormat.board, reason: 'the kind of note is part of the setup that is sent');
      expect([for (final x in noteB.textBoxes[0]!) noteCardId(x.text)].whereType<String>().toSet(), {'n1', 'n2'});
      expect(noteB.strokes[0]!.single.link!.from.item, 'c1');
      expect(noteB.strokes[0]!.single.label!.text, 'depends on');

      noteA.textBoxes[0]!.firstWhere((x) => x.id == 'c2').position = const Offset(700, 300);
      final moved = a.localChanges(noteA);
      expect(moved.map((o) => Replica.keyOf(o.kind, o.id)), ['box:c2']);
      for (final op in moved) {
        take(op);
      }
      expect(noteB.textBoxes[0]!.firstWhere((x) => x.id == 'c2').position, const Offset(700, 300));
    });

    test('an offline copy: a card added there is a new element, a removed one a deletion', () {
      final base = NoteDelta.digests(_board());
      final copy = _board()
        ..textBoxes[0]!.removeWhere((b) => b.id == 'c2')
        ..textBoxes[0]!.add(_card('c3', 'n3', 'Gamma', const Offset(900, 100)));
      final ops = {for (final o in NoteDelta.changesSince(copy, base)) Replica.keyOf(o.kind, o.id): o};
      expect(ops.keys.toSet(), {'box:c3', 'box:c2'});
      expect(ops['box:c2']!.deleted, isTrue);
      expect(ops['box:c3']!.data['text'], noteCardText('n3', 'Gamma'));
    });
  });

  group('Markdown', () {
    test('lists the cards as [[Note]] links by their titles now, and the connectors with their labels', () async {
      final made = await noteToMarkdown(_board(), cardTitles: {'n1': 'Alpha renamed', 'n2': 'Beta'});
      final md = made.markdown;
      expect(md, contains('- [[Alpha renamed]]'));
      expect(md, contains('- [[Beta]]'));
      expect(md, contains('A loose idea'));
      expect(md, isNot(contains('note:n1')));
      expect(md, contains('## Connections'));
      expect(md, contains('- [[Alpha renamed]] -> [[Beta]]: depends on'));
    });

    test('the export service, which bulk export and the Markdown mirror use, gives the live titles', () async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      final repo = NoteRepository(db);
      final a = await repo.createNote(title: 'Alpha');
      await repo.renameNote(a, 'Alpha renamed');
      final id = await createBoard(repo);
      final note = (await repo.loadNote(id))!;
      note.textBoxes = {0: [_card('c1', a, 'Alpha', canvasOrigin), _card('c2', 'missing', 'Old', canvasOrigin + const Offset(300, 0))]};
      await repo.saveNote(note);
      final md = String.fromCharCodes((await NoteExportService(repo).exportMarkdown(id)).bytes);
      expect(md, contains('- [[Alpha renamed]]'));
      expect(md, contains('- (deleted note)'));
    });

    test('a card of a deleted note says so', () async {
      final md = (await noteToMarkdown(_board(), cardTitles: {'n1': 'Alpha', 'n2': null})).markdown;
      expect(md, contains('- (deleted note)'));
      expect(md, contains('- [[Alpha]] -> (deleted note): depends on'));
    });

    test('on an ordinary note a text that looks like a card stays as it is', () async {
      final note = NoteData(id: 'x')..textBoxes = {0: [_card('c1', 'n1', 'Alpha', Offset.zero)]};
      expect((await noteToMarkdown(note)).markdown, contains('[Alpha](note:n1)'));
    });
  });

  group('what the cards show', () {
    late NoteRepository repo;
    late Database db;
    late String a, b;

    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      a = await repo.createNote(title: 'Alpha plan');
      b = await repo.createNote(title: 'Beta');
      final note = (await repo.loadNote(a))!;
      note.textBoxes = {0: [TextBoxWidgetModel(id: 'x', position: Offset.zero, initialText: 'First we decide what to build.')]};
      await repo.saveNote(note);
    });

    test('the title and a few words of the note, read live: a rename is shown, and so is a deletion', () async {
      final cards = BoardController(repo);
      await cards.ensure([a, b, 'gone']);
      expect(cards.infoOf(a)!.title, 'Alpha plan');
      expect(cards.infoOf(a)!.preview, contains('First we decide'));
      expect(cards.infoOf('gone')!.exists, isFalse);
      var heard = 0;
      cards.addListener(() => heard++);

      await repo.renameNote(b, 'Beta two');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(cards.infoOf(b)!.title, 'Beta two');
      expect(heard, greaterThan(0));

      await repo.trashNote(b);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(cards.infoOf(b)!.exists, isFalse);
      cards.dispose();
    });

    test('a board counts as a link to the notes on its cards (a backlink)', () async {
      final id = await createBoard(repo);
      final board = (await repo.loadNote(id))!;
      board.textBoxes = {0: [_card('c1', a, 'Alpha plan', canvasOrigin)]};
      await repo.saveNote(board);
      final links = await LinkRepository(db).linksTo(a);
      expect(links.map((l) => l.noteId), [id]);
    });
  });

  group('the editor', () {
    late NoteRepository repo;
    late String boardId, a, b;
    final opened = <String>[];

    Future<void> pumpEditor(WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: UniqueKey(), noteId: boardId, repository: repo, onOpenNote: opened.add)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
      await tester.pumpAndSettle();
      // (the cards ask the notes what they show as they are first drawn)
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
    }

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      opened.clear();
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        a = await repo.createNote(title: 'Alpha plan');
        b = await repo.createNote(title: 'Beta');
        boardId = await createBoard(repo);
        final note = (await repo.loadNote(boardId))!;
        note.textBoxes = {
          0: [_card('c1', a, 'Alpha plan', canvasOrigin + const Offset(100, 100)), _card('c2', b, 'Beta', canvasOrigin + const Offset(500, 100))]
        };
        note.strokes = {0: [_connector('c1', 'c2', label: 'depends on', at: canvasOrigin)]};
        await repo.saveNote(note);
      });
      await pumpEditor(tester);
    }

    /// The cards read their notes again when one changes: the timers of that run in the test's clock, the database in real time.
    Future<void> settleCards(WidgetTester tester) async {
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      }
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
    }

    testWidgets('a board reopens with its two cards and the connector', (tester) async {
      await open(tester);
      expect(find.text('Alpha plan'), findsOneWidget);
      expect(find.text('Beta'), findsOneWidget);
      expect(find.textContaining('note:'), findsNothing, reason: 'a card is a card, not the text of its link');
      expect(find.byKey(const ValueKey('add-note-card')), findsOneWidget);
      await close(tester);
      await pumpEditor(tester);
      expect(find.text('Alpha plan'), findsOneWidget);
      expect(find.text('Beta'), findsOneWidget);
      final saved = await tester.runAsync(() => repo.loadNote(boardId));
      expect(saved!.strokes[0]!.single.link!.from.item, 'c1');
      await close(tester);
    });

    testWidgets('a double tap on a card opens its note', (tester) async {
      await open(tester);
      await settleCards(tester); // (a card opens once it knows its note is there: read from the database in real time)
      await tester.tap(find.text('Alpha plan'));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.text('Alpha plan'));
      // (the note is saved before the other one opens, in real time: a slow machine needs longer than 200 ms)
      for (var i = 0; i < 100 && opened.isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      expect(opened, [a]);
      await close(tester);
    });

    testWidgets('Enter opens the selected card', (tester) async {
      await open(tester);
      await tester.tap(find.text('Beta'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
      expect(opened, [b]);
      await close(tester);
    });

    testWidgets('a renamed note shows its new title, a deleted one is "Note deleted" and its card can be removed', (tester) async {
      await open(tester);
      await tester.runAsync(() => repo.renameNote(b, 'Beta renamed'));
      await settleCards(tester);
      expect(find.text('Beta renamed'), findsOneWidget);
      expect(find.text('Beta'), findsNothing);

      await tester.runAsync(() => repo.trashNote(b));
      await settleCards(tester);
      expect(find.text('Note deleted'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('remove-note-card')));
      await tester.pump();
      expect(find.text('Note deleted'), findsNothing);
      expect(find.text('Alpha plan'), findsOneWidget);
      await close(tester);
    });

    testWidgets('the picture of a board draws the cards and the connector without errors', (tester) async {
      await open(tester);
      final dir = Directory.systemTemp.createTempSync('boardexport');
      addTearDown(() => deleteTreeSync(dir));
      String? problem = 'not run';
      var done = false;
      final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;
      (state.exportImagesTo('${dir.path}/board.png', preset: ImagePreset.web, allPages: false, seeThrough: false) as Future<String?>).then((r) {
        problem = r;
        done = true;
      });
      for (var i = 0; i < 200 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(done, isTrue);
      expect(problem, isNull);
      final image = img.decodePng(File('${dir.path}/board.png').readAsBytesSync())!;
      // the card of a note that is in no folder has a grey stripe (and a title in dark letters on white): the text of the link is not drawn
      var stripe = 0, dark = 0;
      for (var y = 0; y < image.height; y++) {
        for (var x = 0; x < image.width; x++) {
          final px = image.getPixel(x, y);
          if (px.r == 0x9E && px.g == 0x9E && px.b == 0x9E) stripe++;
          if (px.r < 80 && px.g < 80 && px.b < 80) dark++;
        }
      }
      expect(stripe, greaterThan(100), reason: 'two card stripes');
      expect(dark, greaterThan(50), reason: 'titles and the line');
      await close(tester);
    });

    testWidgets('a card is added from a picker of the notes', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('add-note-card')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('pick-note-$boardId')), findsNothing, reason: 'not the board itself');
      await tester.tap(find.byKey(ValueKey('pick-note-$b')));
      await tester.pumpAndSettle();
      expect(find.text('Beta'), findsNWidgets(2));
      await close(tester);
      final saved = await tester.runAsync(() => repo.loadNote(boardId));
      expect([for (final x in saved!.textBoxes[0]!) noteCardId(x.text)].where((id) => id == b).length, 2);
    });
  });
}
