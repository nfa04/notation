import 'package:flutter/material.dart' hide Text;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/note_text_repository.dart' show InkRead;
import 'package:notes/ink/ink_clusters.dart';
import 'package:notes/ink/ink_prefetcher.dart';
import 'package:notes/ink/note_ink_reader.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/unread_ink_line.dart';
import 'package:notes/search/background_ink_reader.dart';
import 'package:notes/search/ink_indexer.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'ink_prefetch_test.dart' show FakeReader, until, word;

void main() {
  setUpAll(AppDatabase.initFfi);

  group('reading the library in the background', () {
    late Database db;
    late NoteRepository repo;
    late FakeReader text;
    late List<String> reads; // (the id of the first stroke of each block read, in order)
    var clock = DateTime(2026, 1, 1);
    var editorOpen = false, canRead = true;

    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      reads = [];
      text = FakeReader((s) {
        reads.add(s.first.id);
        return 'hello ${s.first.id}';
      });
      clock = DateTime(2026, 1, 1);
      editorOpen = false;
      canRead = true;
    });

    tearDown(() => db.close()); // (an in-memory database is shared while it is open)

    Future<String> note(String name, {Map<int, List<DrawingStroke>>? ink}) async {
      final id = await repo.createNote(title: name);
      final n = (await repo.loadNote(id))!;
      n.strokes
        ..clear()
        ..addAll(ink ?? {0: word(name, 100, 100)});
      await repo.saveNote(n);
      return id;
    }

    BackgroundInkReading background({Future<bool> Function()? onPower, Duration quiet = Duration.zero, FakeReader? maths}) => BackgroundInkReading(
          repository: repo,
          read: text.recognize,
          readMath: maths?.recognize,
          mathReady: () => maths != null,
          canRead: () => canRead,
          wanted: () async => await repo.settings.get(inkIndexSetting) != '0',
          onPower: onPower ?? () async => true,
          editorOpen: () => editorOpen,
          activity: UserActivity(now: () => clock),
          quiet: quiet,
        );

    test('a note that was never opened is read when the app is idle and charging, and the search finds it', () async {
      final id = await note('ghost');
      final b = background(onPower: () => backgroundReadingMayRun(platform: TargetPlatform.android, charging: () async => true));
      expect(await b.tick(), 1);
      final r = searchNow(const SearchQuery('hello'), await repo.text.searchSources(noteId: id));
      expect(r.hits, hasLength(1));
      expect(await b.tick(), 0, reason: 'a note that was read and did not change is not looked at again');
      expect(reads, hasLength(1));
    });

    test('a phone, a tablet or a laptop on the battery reads nothing; a computer with no battery reads', () async {
      await note('ghost');
      expect(await background(onPower: () => backgroundReadingMayRun(platform: TargetPlatform.android, charging: () async => false)).tick(), 0);
      expect(await background(onPower: () => backgroundReadingMayRun(platform: TargetPlatform.iOS, charging: () async => null)).tick(), 0);
      expect(reads, isEmpty);
      expect(await backgroundReadingMayRun(platform: TargetPlatform.linux, charging: () async => false), isFalse);
      expect(await backgroundReadingMayRun(platform: TargetPlatform.linux, charging: () async => null), isTrue);
      expect(await backgroundReadingMayRun(platform: TargetPlatform.linux, charging: () async => true), isTrue);
      expect(await backgroundReadingMayRun(platform: TargetPlatform.android, charging: () async => true), isTrue);
      expect(await background(onPower: () => backgroundReadingMayRun(platform: TargetPlatform.linux, charging: () async => null)).tick(), 1);
    });

    test('nothing is read with the search setting off, with a note open, while the person works, without a reader, or for a locked note', () async {
      final open = await note('ghost');
      await repo.settings.set(inkIndexSetting, '0');
      expect(await background().tick(), 0);
      await repo.settings.set(inkIndexSetting, '1');

      editorOpen = true;
      expect(await background().tick(), 0);
      editorOpen = false;

      expect(await background(quiet: const Duration(minutes: 2)).tick(), 0, reason: 'the person has just been at work');
      canRead = false;
      expect(await background().tick(), 0);
      canRead = true;
      expect(reads, isEmpty);

      await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [open]);
      expect(await background().tick(), 0, reason: 'a locked note is never read in the open');
      expect(reads, isEmpty);
    });

    test('the notes changed last come first, and giving way stops it between blocks', () async {
      await note('older');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await note('newer');
      final b = background();
      expect(await b.tick(), 2);
      expect(reads.first, startsWith('newer'));
      expect(reads.last, startsWith('older'));

      // the person starts working after the first block: it stops, and the rest is read the next time
      reads.clear();
      var blocks = 0;
      final shy = BackgroundInkReading(
        repository: repo,
        read: (s) async {
          blocks++;
          editorOpen = true;
          return 'x';
        },
        canRead: () => true,
        wanted: () async => true,
        onPower: () async => true,
        editorOpen: () => editorOpen,
        activity: UserActivity(now: () => clock),
        quiet: Duration.zero,
      );
      await note('another');
      expect(await shy.tick(), 1);
      expect(blocks, 1);
    });

    test('a block the text reader took for maths also gets the formula reader, when the maths check is off; a plain block does not', () async {
      final id = await note('maths', ink: {0: [...word('m', 100, 100), ...word('p', 100, 500)]});
      final maths = FakeReader((s) => r'\frac{1}{2}');
      final glm = FakeReader((s) => s.first.id.startsWith('m') ? r'$\frac{1}{3}$' : 'hello there');
      text = glm;
      final b = BackgroundInkReading(
        repository: repo,
        read: glm.recognize,
        readMath: maths.recognize,
        mathReady: () => true,
        canRead: () => true,
        wanted: () async => true,
        onPower: () async => true,
        editorOpen: () => false,
        activity: UserActivity(now: () => clock),
        quiet: Duration.zero,
      );
      await b.tick();
      expect(maths.calls, hasLength(1), reason: 'only the block that says maths');
      final formulas = await repo.text.inkReads(id);
      expect(formulas.single.latex, r'\frac{1}{2}');
      final texts = {for (final t in await repo.text.inkTexts(id)) t.text};
      expect(texts, {r'$\frac{1}{2}$', 'hello there'}, reason: 'the formula reader\'s reading replaces the text reader\'s LaTeX');
      // what the assistant and the cards are given has the formula once, as the formula reader read it
      final given = await repo.text.noteText(id);
      expect(given, contains(r'\frac{1}{2}'));
      expect(given, isNot(contains(r'\frac{1}{3}')));
      expect(await repo.text.inkFormulas(id), isEmpty, reason: 'it is in the text of the block already: not given twice');
    });
  });

  group('the open note reads formulas on the side', () {
    late FakeReader text, maths;
    late Map<int, List<DrawingStroke>> strokes;
    late List<(String, List<InkText>, Set<String>)> saved;
    late List<List<InkRead>> savedReads;
    var visible = 0;

    NoteInkReader reader({FakeReader? hw, FakeReader? math}) => NoteInkReader(
          noteId: 'n1',
          handwriting: hw ?? text,
          math: math,
          idle: const Duration(milliseconds: 20),
          strokes: () => strokes,
          visiblePage: () => visible,
          isQuiet: () => true,
          isOpen: () => true,
          isLocked: () => false,
          ready: () async {},
          indexWanted: () async => true,
          saveIndex: (id, read, alive) async => saved.add((id, read, alive)),
          saveReads: (id, reads) async => savedReads.add(reads),
          loadSaved: (id) async => (texts: <String, String>{}, unsure: <String, String>{}, reads: <InkRead>[]),
          onProgress: () {},
        );

    setUp(() {
      saved = [];
      savedReads = [];
      visible = 0;
      strokes = {0: [...word('m', 100, 100), ...word('p', 100, 500)]};
      text = FakeReader((s) => s.first.id.startsWith('m') ? r'$\frac{1}{3}$' : 'hello there');
      maths = FakeReader((s) => r'\frac{1}{2}');
    });

    test('with the maths check off, only the block that reads as maths goes to the formula reader, and its reading is what is kept', () async {
      final r = reader(math: maths);
      await r.restore();
      await r.startIndex();
      expect(r.checkOn, isFalse);
      r.prefetcher!.changed();
      await until(() => r.prefetcher!.readings().every((x) => x.text != null) && maths.calls.isNotEmpty);
      await until(() => r.prefetcher!.toKeep().formulas.isNotEmpty);
      expect(maths.calls, hasLength(1));
      await r.saveReadings();
      expect({for (final t in saved.last.$2) t.text}, {r'$\frac{1}{2}$', 'hello there'});
      expect(savedReads.last.single.latex, r'\frac{1}{2}');
      r.dispose();
    });

    test('the formula reader waits until all the text is read', () async {
      final order = <String>[];
      final slowText = FakeReader((s) {
        order.add('text');
        return s.first.id.startsWith('m') ? r'$x$' : 'hello there';
      });
      final tex = FakeReader((s) {
        order.add('math');
        return 'x';
      });
      final r = reader(hw: slowText, math: tex);
      await r.restore();
      await r.startIndex();
      r.prefetcher!.changed();
      await until(() => order.length >= 3);
      expect(order, ['text', 'text', 'math']);
      r.dispose();
    });
  });

  group('what is not read yet', () {
    late FakeReader text;
    late Map<int, List<DrawingStroke>> strokes;
    var visible = 0;

    NoteInkReader reader() => NoteInkReader(
          noteId: 'n1',
          handwriting: text,
          math: null,
          idle: const Duration(milliseconds: 20),
          strokes: () => strokes,
          visiblePage: () => visible,
          isQuiet: () => true,
          isOpen: () => true,
          isLocked: () => false,
          ready: () async {},
          indexWanted: () async => false,
          saveIndex: (id, read, alive) async {},
          saveReads: (id, reads) async {},
          loadSaved: (id) async => (texts: <String, String>{}, unsure: <String, String>{}, reads: <InkRead>[]),
          onProgress: () {},
        );

    setUp(() {
      visible = 0;
      strokes = {0: word('a', 100, 100), 3: word('b', 100, 100), 5: word('c', 100, 100)};
      text = FakeReader((s) => 'read ${s.first.id}');
    });

    test('the count is the blocks of handwriting not read, and Read now reads them', () async {
      final r = reader();
      expect(await r.unreadCount(), 3);
      expect(await r.readNow(), isNull);
      await until(() => r.prefetcher!.unreadBlocks().isEmpty);
      expect(text.calls, hasLength(3));
      expect(await r.unreadCount(), 0);
      r.dispose();
    });

    test('with no reader installed there is no count', () async {
      text = FakeReader((s) => 'x', installed: false);
      final r = reader();
      expect(await r.unreadCount(), 0);
      r.dispose();
    });

    test('Read now puts the blocks that were asked for in front of the queue', () async {
      visible = 5;
      final p = InkPrefetcher(strokes: () => strokes, idle: const Duration(milliseconds: 20), order: (c) => (c.page - visible).abs());
      p.configure(text: text);
      final first = clusterStrokes(0, strokes[0]!).single.key;
      p.readFirst([first]);
      await until(() => text.calls.length == 3);
      expect(text.calls.first.first, startsWith('a'), reason: 'page 0 is far from the page in view, but it was asked for');
      expect(text.calls.last.first, startsWith('b'));
      p.dispose();
    });
  });

  group('the line', () {
    testWidgets('shows how many parts are not read, reads them on Read now, and goes away when none are left', (tester) async {
      var n = 3, readNowCalls = 0;
      final changes = ChangeNotifier();
      final source = UnreadInk(
        count: () async => n,
        readNow: () async {
          readNowCalls++;
          n = 0;
        },
        changes: changes,
      );
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: UnreadInkLine(source: source))));
      await tester.pump();
      expect(find.text('3 handwritten parts not read yet'), findsOneWidget);
      expect(find.text('Read now'), findsOneWidget);
      await tester.tap(find.text('Read now'));
      await tester.pump();
      await tester.pump();
      expect(readNowCalls, 1);
      expect(find.byKey(const ValueKey('unread-ink-line')), findsNothing);
    });

    testWidgets('is not there for none, and says one in the singular', (tester) async {
      var n = 0;
      final source = UnreadInk(count: () async => n, readNow: () async {});
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: UnreadInkLine(source: source))));
      await tester.pump();
      expect(find.byKey(const ValueKey('unread-ink-line')), findsNothing);
      n = 1;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: UnreadInkLine(key: UniqueKey(), source: source))));
      await tester.pump();
      expect(find.text('1 handwritten part not read yet'), findsOneWidget);
    });
  });
}
