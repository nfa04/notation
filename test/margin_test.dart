import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/note_text_repository.dart' show InkRead;
import 'package:notes/ink/ink_prefetcher.dart';
import 'package:notes/ink/note_ink_reader.dart';
import 'package:notes/margin/margin_marks.dart';
import 'package:notation_content/models/canvas_models.dart' show DrawingStroke;
import 'package:notes/margin/margin_overlay.dart';
import 'package:notes/margin/margin_prefs.dart';
import 'package:notes/margin/margin_read.dart';
import 'package:notes/screens/margin_settings.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'ink_prefetch_test.dart' show FakeReader, until, word;
import 'support/temp_dir.dart';

/// A mark that is not about reading, to see rows with several marks and the quiet preset.
class _Fake implements MarginProvider {
  final String blockKey;
  final Rect bounds;
  _Fake(this.blockKey, this.bounds);

  @override
  String get kind => 'echo';
  @override
  bool get hasLens => false;
  @override
  List<LensItem> lens() => const [];
  @override
  List<MarginMark> marks() => [
        MarginMark(kind: 'echo', id: 'echo:$blockKey', page: 0, block: blockKey, bounds: bounds, glyph: 'E', label: 'Echo mark', body: (c, close) => const Text('echo body')),
      ];
}

/// Three marks of one page, each with a number and a long popover.
class _Many extends MarginProvider {
  @override
  String get kind => 'echo';
  @override
  List<MarginMark> marks() => [
        for (var i = 0; i < 3; i++)
          MarginMark(
            kind: 'echo',
            id: 'echo:$i',
            icon: Icons.hub,
            count: 2,
            label: 'Mark $i',
            body: (c, close) => Column(mainAxisSize: MainAxisSize.min, children: [for (var n = 0; n < 40; n++) SizedBox(height: 44, child: Text('line $n'))]),
          ),
      ];
}

void main() {
  setUpAll(AppDatabase.initFfi);

  Future<({InkPrefetcher p, List<(String, String)> fixes, List<String> edited, MarginModel model})> setup(WidgetTester tester, {List<MarginProvider> extra = const []}) async {
    // two blocks far apart: the first is read "λ = 2 on λ = 3" with the word "on" unsure, the second "fine"
    final strokes = {0: [...word('a', 100, 100), ...word('b', 100, 400)]};
    // (made in real time: the reader's timers would never run in the fake time of the test)
    final p = (await tester.runAsync(() async {
      final p = InkPrefetcher(strokes: () => strokes, idle: const Duration(milliseconds: 10));
      p.configure(text: FakeReader((s) => s.first.id.startsWith('a') ? 'λ = 2 on λ = 3' : 'fine', unsure: const ['on']));
      await until(() => p.readings().length == 2 && p.readings().every((r) => r.text != null));
      return p;
    }))!;
    addTearDown(p.dispose);
    final fixes = <(String, String)>[];
    final edited = <String>[];
    final reads = ReadMarks(
      readings: p.readings,
      unsureOf: p.unsureOf,
      couldNotRead: p.couldNotRead,
      alternatives: (w) => w == 'on' ? ['or', 'no'] : const [],
      correct: (k, t) {
        p.correctText(k, t);
        fixes.add((k, t));
      },
      edit: (k) async => edited.add(k),
    );
    final model = MarginModel(MarginRegistry()..register(reads));
    for (final e in extra) {
      model.registry.register(e);
    }
    addTearDown(model.dispose);
    model.refresh();
    return (p: p, fixes: fixes, edited: edited, model: model);
  }

  Future<void> show(WidgetTester tester, MarginModel model, {Size area = const Size(1400, 800), Rect page = const Rect.fromLTWH(200, 0, 800, 1000), double? rightLimit}) async {
    tester.view.physicalSize = area;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MarginOverlay(
          model: model,
          view: ValueNotifier(0),
          snapshot: () => MarginSnapshot(area: area, scale: 1, pageRect: (p) => p == 0 ? page : null, pages: const [0], rightLimit: rightLimit ?? area.width - 40),
          onLens: () => model.prefs = model.prefs.copyWith(lens: !model.prefs.lens),
        ),
      ),
    ));
  }

  group('the margin beside the page', () {
    testWidgets('a mark is at the row of the block it is about, only for a reading with unsure words', (tester) async {
      final s = await setup(tester);
      await show(tester, s.model);
      final first = s.p.readings().firstWhere((r) => r.text!.startsWith('λ')).block, second = s.p.readings().firstWhere((r) => r.text == 'fine').block;
      final mark = find.byKey(ValueKey('margin-mark-read:${first.key}'));
      expect(mark, findsOneWidget);
      expect(find.byKey(ValueKey('margin-mark-read:${second.key}')), findsNothing, reason: 'nothing unsure there');
      // 10 px outside the right edge of the page (1000), level with the middle of the block
      expect(tester.getTopLeft(mark).dx, 1010);
      expect(tester.getCenter(mark).dy, closeTo(first.bounds.center.dy, 0.5));
      expect(tester.getSize(mark), const Size(28, 28));
    });

    testWidgets('the popover shows the reading; choosing a word writes a correction and the mark goes', (tester) async {
      final s = await setup(tester);
      await show(tester, s.model);
      final key = s.p.readings().firstWhere((r) => r.text!.startsWith('λ')).block.key;
      await tester.tap(find.byKey(ValueKey('margin-mark-read:$key')));
      await tester.pump();
      expect(find.text('What the machine read'), findsOneWidget);
      expect(find.text('One word is unsure. Which is it?'), findsOneWidget);
      expect(find.byKey(const ValueKey('margin-edit')), findsOneWidget);
      expect(find.byKey(const ValueKey('margin-show-as-text')), findsNothing, reason: 'not offered yet');
      expect(find.byKey(const ValueKey('margin-ask')), findsNothing, reason: 'no assistant here');

      await tester.tap(find.byKey(const ValueKey('margin-alt-or')));
      await tester.pump();
      expect(s.fixes, [(key, 'λ = 2 or λ = 3')]);
      expect(s.p.isCorrectedText(key), isTrue);
      expect(s.p.textOfBlock(key)!.text, 'λ = 2 or λ = 3');
      s.model.refresh();
      await tester.pump();
      expect(find.byKey(ValueKey('margin-mark-read:$key')), findsNothing, reason: 'a corrected reading has no unsure word');
    });

    testWidgets('of two unsure words neither is taken as right until both were decided', (tester) async {
      final picked = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ReadPopoverBody(
            reading: 'form on form',
            unsure: const {'form', 'on'},
            // (the words are put in together: "from" is not looked at again)
            alternatives: (w) => w == 'form' ? ['on', 'from'] : ['or'],
            onPick: picked.add,
            onEdit: () {},
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('margin-alt-on')));
      await tester.pump();
      expect(picked, isEmpty);
      expect(find.byKey(const ValueKey('margin-decided-form')), findsOneWidget);
      expect(find.byKey(const ValueKey('margin-decided-on')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('margin-alt-or')));
      await tester.pump();
      expect(picked, ['on or on']);
    });

    testWidgets('a long popover scrolls inside the margin, and marks with a number do not overlap', (tester) async {
      final model = MarginModel(MarginRegistry()..register(_Many()));
      addTearDown(model.dispose);
      model.refresh();
      await show(tester, model, area: const Size(1400, 500));
      final boxes = [for (var i = 0; i < 3; i++) tester.getRect(find.byKey(ValueKey('margin-mark-echo:$i')))];
      expect(boxes[0].width, 40);
      expect(boxes[1].left, boxes[0].right + 6);
      expect(boxes[2].left, boxes[1].right + 6);
      await tester.tap(find.byKey(const ValueKey('margin-mark-echo:0')));
      await tester.pump();
      expect(tester.getRect(find.byKey(const ValueKey('margin-popover-echo:0'))).bottom, lessThanOrEqualTo(500));
      await tester.scrollUntilVisible(find.text('line 39'), 200, scrollable: find.descendant(of: find.byKey(const ValueKey('margin-popover-scroll')), matching: find.byType(Scrollable)));
      expect(tester.getRect(find.text('line 39')).bottom, lessThanOrEqualTo(500));

      // room for one of them and the rest behind "+2"
      await show(tester, model, area: const Size(1400, 500), rightLimit: 1010 + 80);
      expect(find.byKey(const ValueKey('margin-mark-echo:0')), findsOneWidget);
      expect(find.byKey(const ValueKey('margin-mark-echo:1')), findsNothing);
      expect(find.text('+2'), findsOneWidget);
    });

    testWidgets('Edit… asks for the text of the block', (tester) async {
      final s = await setup(tester);
      await show(tester, s.model);
      final key = s.p.readings().firstWhere((r) => r.text!.startsWith('λ')).block.key;
      await tester.tap(find.byKey(ValueKey('margin-mark-read:$key')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('margin-edit')));
      await tester.pump();
      expect(s.edited, [key]);
    });

    testWidgets('the lens draws the reading under the ink, at the bounds of the block', (tester) async {
      final s = await setup(tester);
      await show(tester, s.model);
      expect(find.byKey(const ValueKey('margin-lens')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('margin-lens')));
      await tester.pump();
      final first = s.p.readings().firstWhere((r) => r.text!.startsWith('λ')).block;
      final text = find.byWidgetPredicate((w) => w is Text && w.textSpan?.toPlainText() == 'λ = 2 on λ = 3');
      expect(text, findsOneWidget);
      expect(tester.getTopLeft(text).dx, closeTo(200 + first.bounds.left, 0.5));
      expect(tester.getTopLeft(text).dy, closeTo(first.bounds.bottom + 2, 0.5));
      expect(find.byWidgetPredicate((w) => w is Text && w.textSpan?.toPlainText() == 'fine'), findsOneWidget);
    });

    testWidgets('the keyboard reaches the lens and the marks with Tab, and Enter opens a mark', (tester) async {
      final s = await setup(tester);
      await show(tester, s.model);
      final key = s.p.readings().firstWhere((r) => r.text!.startsWith('λ')).block.key;
      bool inside(String k) {
        var found = false;
        FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
          if (e.widget.key == ValueKey(k)) found = true;
          return !found;
        });
        return found;
      }
      var lens = false, mark = false;
      for (var i = 0; i < 10 && !mark; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        lens = lens || inside('margin-lens');
        mark = inside('margin-mark-read:$key');
      }
      expect(lens, isTrue, reason: 'the lens button is in the Tab order');
      expect(mark, isTrue, reason: 'a mark is in the Tab order');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.text('What the machine read'), findsOneWidget);
    });

    testWidgets('settings: a kind turned off, the whole margin hidden, and the quiet preset leave the marks out', (tester) async {
      final s = await setup(tester);
      final key = s.p.readings().firstWhere((r) => r.text!.startsWith('λ')).block.key;
      final other = _Fake(key, s.p.readings().first.block.bounds);
      s.model.registry.register(other);
      s.model.refresh();
      await show(tester, s.model);
      expect(find.byKey(ValueKey('margin-mark-read:$key')), findsOneWidget);
      expect(find.byKey(ValueKey('margin-mark-echo:$key')), findsOneWidget);
      // two marks of one row stand side by side, 6 px apart
      expect(tester.getTopLeft(find.byKey(ValueKey('margin-mark-echo:$key'))).dx - tester.getTopLeft(find.byKey(ValueKey('margin-mark-read:$key'))).dx, 34);

      s.model.prefs = const MarginPrefs(off: {'read'});
      await tester.pump();
      expect(find.byKey(ValueKey('margin-mark-read:$key')), findsNothing);
      expect(find.byKey(ValueKey('margin-mark-echo:$key')), findsOneWidget);

      s.model.prefs = const MarginPrefs(quiet: true);
      await tester.pump();
      expect(find.byKey(ValueKey('margin-mark-read:$key')), findsOneWidget, reason: 'an unsure reading needs a look');
      expect(find.byKey(ValueKey('margin-mark-echo:$key')), findsNothing);

      s.model.prefs = const MarginPrefs(hidden: true);
      await tester.pump();
      expect(find.byKey(const ValueKey('margin')), findsNothing);
      expect(find.byKey(ValueKey('margin-mark-read:$key')), findsNothing);
    });

    testWidgets('on a phone there is a rail inside the page, and a row opens a sheet with 44 dp lines', (tester) async {
      final s = await setup(tester);
      final key = s.p.readings().firstWhere((r) => r.text!.startsWith('λ')).block.key;
      s.model.registry.register(_Fake(key, s.p.readings().first.block.bounds));
      s.model.refresh();
      await show(tester, s.model, area: const Size(400, 800), page: const Rect.fromLTWH(0, 0, 400, 1000));
      expect(find.byKey(const ValueKey('margin-rail-0')), findsOneWidget);
      expect(find.byKey(ValueKey('margin-mark-read:$key')), findsNothing, reason: 'no column without room');
      expect(tester.getSize(find.byKey(const ValueKey('margin-rail-0'))).width, 22);
      await tester.tap(find.byKey(ValueKey('margin-rail-row-0-$key')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('margin-sheet')), findsOneWidget);
      expect(tester.getSize(find.byKey(ValueKey('margin-sheet-read:$key'))).height, greaterThanOrEqualTo(44));
      expect(tester.getSize(find.byKey(ValueKey('margin-sheet-echo:$key'))).height, greaterThanOrEqualTo(44));
      await tester.tap(find.byKey(ValueKey('margin-sheet-read:$key')));
      await tester.pumpAndSettle();
      expect(find.text('What the machine read'), findsOneWidget);
    });

    testWidgets('on a phone the rail has the lens button, 48 dp, and it draws the readings', (tester) async {
      final s = await setup(tester);
      await show(tester, s.model, area: const Size(400, 800), page: const Rect.fromLTWH(0, 0, 400, 1000));
      final lens = find.byKey(const ValueKey('margin-lens'));
      expect(tester.getSize(lens), const Size(48, 48));
      expect(tester.getTopRight(lens).dx, lessThanOrEqualTo(360), reason: 'left of the page scrollbar');
      expect(find.byWidgetPredicate((w) => w is Text && w.textSpan?.toPlainText() == 'fine'), findsNothing);
      await tester.tap(lens);
      await tester.pump();
      expect(s.model.prefs.lens, isTrue);
      expect(find.byWidgetPredicate((w) => w is Text && w.textSpan?.toPlainText() == 'fine'), findsOneWidget);
      // a row of the rail takes a finger too
      final key = s.p.readings().firstWhere((r) => r.text!.startsWith('λ')).block.key;
      expect(tester.getSize(find.byKey(ValueKey('margin-rail-row-0-$key'))), const Size(48, 48));
    });

    test('the choice is kept as one setting, and an unreadable one is the standard', () {
      expect([for (final k in marginKinds) k.id], containsAll(['ai', 'cards']));
      const p = MarginPrefs(hidden: true, lens: true, quiet: true, off: {'echo', 'recall'});
      expect(MarginPrefs.parse(p.encode()), p);
      expect(MarginPrefs.parse(null), MarginPrefs.standard);
      expect(MarginPrefs.parse('not json'), MarginPrefs.standard);
      expect(MarginPrefs.standard.shows('read'), isTrue);
    });

    testWidgets('the settings turn a kind off and keep it', (tester) async {
      late NoteRepository repo;
      await tester.runAsync(() async => repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath)));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: MarginSettings(repository: repo)))));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('margin-setting-echo')));
      await tester.pump();
      final saved = await tester.runAsync(() => repo.settings.get(MarginPrefs.settingKey));
      expect(MarginPrefs.parse(saved).off, {'echo'});
    });
  });

  group('corrections and their time', () {
    const box = Rect.fromLTRB(0, 0, 10, 10);
    late NoteRepository repo;
    setUp(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      await repo.database.delete('notes');
    });

    InkText fix(String text, int at) => InkText(key: 'k', page: 0, text: text, bounds: box, corrected: true, ids: 'a', correctedAt: at);

    Future<Uint8List> exported(NoteFileService files, String note) async => (await files.exportBytes(note))!;

    test('of two corrections the later wins, whichever way the file goes; an older file does not undo a newer correction', () async {
      final dir = await Directory.systemTemp.createTemp('margin_fix_');
      addTearDown(() => deleteTree(dir));
      final files = NoteFileService(repo, supportDirectory: () async => dir);
      final tablet = await repo.createNote(title: 'Tablet'), laptop = await repo.createNote(title: 'Laptop');
      await repo.text.saveInkText(laptop, [fix('laptop fix', 1000)], {'k'});
      await repo.text.saveInkText(tablet, [fix('tablet fix', 2000)], {'k'});
      final fromTablet = await exported(files, tablet), fromLaptop = await exported(files, laptop);
      expect(decodeNoteFile(fromTablet).ink.texts.single.correctedAt, 2000);

      // tablet -> laptop: the tablet's is later, it wins
      await files.restoreInto(laptop, fromTablet);
      var kept = (await repo.text.inkTexts(laptop)).single;
      expect((kept.text, kept.correctedAt), ('tablet fix', 2000));
      // laptop -> tablet: the laptop's file (made before it took the tablet's) is the earlier, the tablet keeps its own
      await files.restoreInto(tablet, fromLaptop);
      kept = (await repo.text.inkTexts(tablet)).single;
      expect((kept.text, kept.correctedAt), ('tablet fix', 2000));

      // and the other way round: the later one is on the laptop
      final a = await repo.createNote(title: 'A'), b = await repo.createNote(title: 'B');
      await repo.text.saveInkText(a, [fix('newer', 5000)], {'k'});
      await repo.text.saveInkText(b, [fix('older', 3000)], {'k'});
      await files.restoreInto(b, await exported(files, a));
      expect((await repo.text.inkTexts(b)).single.text, 'newer');
      await files.restoreInto(a, await exported(files, b));
      expect((await repo.text.inkTexts(a)).single.text, 'newer');
    });

    test('a correction beats a machine reading from a file, and a machine reading never beats a correction', () async {
      final dir = await Directory.systemTemp.createTemp('margin_fix_');
      addTearDown(() => deleteTree(dir));
      final files = NoteFileService(repo, supportDirectory: () async => dir);
      final machine = await repo.createNote(title: 'M'), fixed = await repo.createNote(title: 'F');
      await repo.text.saveInkText(machine, [InkText(key: 'k', page: 0, text: 'machine', bounds: box)], {'k'});
      await repo.text.saveInkText(fixed, [fix('person', 10)], {'k'});
      await files.restoreInto(machine, await exported(files, fixed));
      expect((await repo.text.inkTexts(machine)).single.text, 'person');
      final other = await repo.createNote(title: 'Plain');
      await repo.text.saveInkText(other, [InkText(key: 'k', page: 0, text: 'machine two', bounds: box)], {'k'});
      await files.restoreInto(fixed, await exported(files, other));
      expect((await repo.text.inkTexts(fixed)).single.text, 'person');
    });

    test('a correction made here is stamped, the same words again keep their time, a file without the time opens', () async {
      final note = await repo.createNote(title: 'N');
      final before = DateTime.now().millisecondsSinceEpoch;
      await repo.text.saveInkText(note, [InkText(key: 'k', page: 0, text: 'mine', bounds: box, corrected: true, ids: 'a')], {'k'});
      final at = (await repo.text.inkTexts(note)).single.correctedAt;
      expect(at, greaterThanOrEqualTo(before));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await repo.text.saveInkText(note, [InkText(key: 'k', page: 0, text: 'mine', bounds: const Rect.fromLTRB(5, 5, 15, 15), corrected: true, ids: 'a')], {'k'});
      expect((await repo.text.inkTexts(note)).single.correctedAt, at);

      // an older note file: a correction with no time
      final dir = await Directory.systemTemp.createTemp('margin_fix_');
      addTearDown(() => deleteTree(dir));
      final files = NoteFileService(repo, supportDirectory: () async => dir);
      final old = await repo.createNote(title: 'Old');
      await repo.database.insert('ink_text', {'note_id': old, 'key': 'k', 'page_index': 0, 'text': 'from before', 'left': 0, 'top': 0, 'right': 1, 'bottom': 1, 'corrected': 1, 'ids': 'a'});
      final bytes = await exported(files, old);
      expect(decodeNoteFile(bytes).ink.texts.single.correctedAt, 0);
      final target = await repo.createNote(title: 'Target');
      await files.restoreInto(target, bytes);
      final got = (await repo.text.inkTexts(target)).single;
      expect((got.text, got.corrected, got.correctedAt), ('from before', true, 0));
      // ... and it does not win over a correction that has a time
      await files.restoreInto(note, bytes);
      expect((await repo.text.inkTexts(note)).single.text, 'mine');
    });

    test('a database of the version before gets the column and keeps its corrections', () async {
      final dir = await Directory.systemTemp.createTemp('margin_fix_');
      addTearDown(() => deleteTree(dir));
      final path = '${dir.path}/old.db';
      final fresh = await AppDatabase.open(path: path);
      await fresh.insert('notes', {'id': 'n', 'created_at': 1, 'updated_at': 1});
      await fresh.insert('ink_text', {'note_id': 'n', 'key': 'k', 'page_index': 0, 'text': 'kept', 'left': 0, 'top': 0, 'right': 1, 'bottom': 1, 'corrected': 1, 'ids': 'a', 'corrected_at': 7});
      await fresh.close();
      final raw = await databaseFactory.openDatabase(path);
      await raw.execute('ALTER TABLE ink_text DROP COLUMN corrected_at');
      await raw.execute('PRAGMA user_version = 84');
      await raw.close();
      final upgraded = await AppDatabase.open(path: path);
      addTearDown(upgraded.close);
      final got = (await NoteRepository(upgraded).text.inkTexts('n')).single;
      expect((got.text, got.corrected, got.correctedAt), ('kept', true, 0));
      expect(schemaVersion, greaterThanOrEqualTo(85));
    });
  });

  group('live sessions', () {
    NoteInkReader reader(Map<int, List<DrawingStroke>> strokes, {void Function(Map<String, Object?>)? fix}) => NoteInkReader(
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
          saveIndex: (id, read, alive) async {},
          saveReads: (id, reads) async {},
          loadSaved: (id) async => (texts: <String, String>{}, unsure: <String, String>{}, reads: const <InkRead>[]),
          loadCorrected: (id) async => <String, String>{},
          onProgress: () {},
          shareFix: fix,
        );

    test('a guest\'s correction is sent to the host, which takes it as a correction', () async {
      final strokes = {0: word('a', 100, 100)};
      final sent = <Map<String, Object?>>[];
      final guest = reader(strokes, fix: sent.add);
      addTearDown(guest.dispose);
      await guest.startIndex();
      await until(() => guest.prefetcher != null && guest.prefetcher!.readings().isNotEmpty && guest.prefetcher!.readings().first.text != null);
      final key = guest.prefetcher!.readings().first.block.key;
      guest.prefetcher!.correctText(key, 'right');
      guest.sendCorrection(key);
      expect(sent.single['texts'], {key: 'right'});
      expect(sent.single['corrected'], {key: 'a0,a1,a2,a3'});

      final host = reader(strokes);
      addTearDown(host.dispose);
      await host.startIndex();
      await until(() => host.prefetcher != null && host.prefetcher!.readings().isNotEmpty && host.prefetcher!.readings().first.text != null);
      host.takeShared(sent.single);
      expect(host.prefetcher!.readings().first.text, 'right');
      expect(host.prefetcher!.isCorrectedText(key), isTrue);
    });
  });
}
