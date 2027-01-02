// History where the PDF's pages change: restoring, switching branches and merging take the pages along, and ink stays on its page.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/history/pdf_page_merge.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notes/history/pdf_pages_change.dart' show pdfPagePrints;
import 'package:notes/pdf/pdf_pages.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart' show Pdfrx;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/history_fixture.dart';
import 'support/native_libs.dart';
import 'support/temp_dir.dart';

/// A "PDF" for the tests here: its pages by name, `p1|p2|p3`, and each page is what its name says.
Future<List<PagePrint>> fakePrints(Uint8List bytes, String sum) async =>
    [for (final page in utf8.decode(bytes).split('|')) PagePrint(page, size: '595x842', words: {for (var i = 0; i < 8; i++) '$page-$i'})];

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the pages of a note from a PDF', () {
    late Bench bench;
    late NoteHistory history;
    late String id;
    var files = 0;

    File pdfFile(List<int> bytes) => File('${bench.support}/pdfs/${files++}.pdf')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes, flush: true);

    /// Gives the note the PDF with [pages] (another file, as moving or taking out a page makes) and the ink on them.
    void give(NoteData n, List<String> pages, Map<String, int> ink) {
      final bytes = utf8.encode(pages.join('|'));
      n
        ..pdfName = 'a.pdf'
        ..pdfPath = pdfFile(bytes).path
        ..pdfSha256 = '${sha256.convert(bytes)}'
        ..pdfPageCount = pages.length
        ..pdfs = null
        ..strokes = {};
      for (final e in ink.entries) {
        (n.strokes[e.value] ??= []).add(line(e.key, 100));
      }
    }

    /// Makes the note what a change from history says, as the editor does.
    Future<void> take(List<CollabOp> changes, PdfPagesChange? pages) async {
      final note = await bench.load(id);
      if (pages != null) {
        final made = [for (final f in pages.files) NotePdf(name: f.name, path: pdfFile(f.bytes).path, sha256: f.sha256, pages: f.pages)];
        note
          ..pdfName = made.first.name
          ..pdfPath = made.first.path
          ..pdfSha256 = made.first.sha256
          ..pdfPageCount = pages.layout.length
          ..pdfs = pages.isSingle ? null : NotePdfs(made, pages.layout);
      }
      applyOps(note, changes, saveImage: await history.pictureSaver());
      await bench.notes.saveNote(note);
    }

    /// The pages of the note by name, and the page each piece of ink is on.
    Future<List<Object>> shown() async {
      final note = await bench.load(id);
      final names = [for (final f in note.pdfs?.files ?? [NotePdf(name: '', path: note.pdfPath!, sha256: '', pages: note.pdfPageCount!)]) File(f.path).readAsStringSync().split('|')];
      final layout = note.pdfs?.layout ?? [for (var i = 0; i < note.pdfPageCount!; i++) PdfPageRef(0, i)];
      final pages = [for (final r in layout) r.isBlank ? 'blank' : names[r.file][r.page]];
      return [pages, {for (final e in note.strokes.entries) for (final s in e.value) s.id: pages[e.key]}];
    }

    Future<NoteVersion> keep() async {
      bench.clock = bench.clock.add(const Duration(minutes: 1));
      return (await history.snapshot(id))!;
    }

    Future<void> goTo(NoteVersion version) async {
      final plan = await history.restorePlan(version, await bench.load(id));
      await take(plan.changes, plan.pages);
    }

    setUp(() async {
      bench = await Bench.open();
      history = NoteHistory(bench.db, bench.notes, now: () => bench.clock, supportDirectory: () async => Directory(bench.support), pagePrints: fakePrints);
      id = await bench.notes.createNote(title: 'Slides');
      await bench.change(id, (n) => give(n, ['p1', 'p2', 'p3'], {'a': 0, 'b': 1, 'c': 2}));
    });
    tearDown(() async {
      history.dispose();
      await bench.close();
    });

    test('a page taken out on a branch comes back on switching back, is taken out by the merge, and returns by reverting', () async {
      await keep();
      await history.createBranch(id, 'short');
      await bench.change(id, (n) => give(n, ['p1', 'p3'], {'a': 0, 'c': 1}));
      final without = await keep();

      await goTo((await history.switchTo(id, 'main'))!);
      expect(await shown(), [['p1', 'p2', 'p3'], {'a': 'p1', 'b': 'p2', 'c': 'p3'}]);

      await bench.change(id, (n) => n.strokes[2]!.add(line('d', 300)));
      await keep();
      final merge = await history.mergeChanges(id, 'short', await bench.load(id));
      expect(merge.pages, isNotNull);
      expect(merge.conflicts, 0);
      await take(merge.changes, merge.pages);
      expect(await shown(), [['p1', 'p3'], {'a': 'p1', 'c': 'p3', 'd': 'p3'}]);
      await history.completeMerge(id, 'short', merge.head);

      // what the branch changed is taken back: the page, and what was drawn on it
      final back = await history.prepareRevert(without);
      final now = await bench.load(id);
      final result = back.run(now);
      expect(result.isEmpty, isFalse);
      await take(result.ops, back.pagesChange(now, result));
      expect(await shown(), [['p1', 'p2', 'p3'], {'a': 'p1', 'b': 'p2', 'c': 'p3', 'd': 'p3'}]);
    });

    test('a page with nothing on it taken out is a change to merge, though nothing else is', () async {
      await bench.change(id, (n) => give(n, ['p1', 'p2', 'empty'], {'a': 0}));
      await keep();
      await history.createBranch(id, 'short');
      await bench.change(id, (n) => give(n, ['p1', 'p2'], {'a': 0}));
      await keep();
      await goTo((await history.switchTo(id, 'main'))!);
      final merge = await history.mergeChanges(id, 'short', await bench.load(id));
      expect(merge.changes, isEmpty);
      expect(merge.isEmpty, isFalse);
      await take(merge.changes, merge.pages);
      expect((await shown()).first, ['p1', 'p2']);
    });

    test('a page edited on a branch and another taken out here: both are in the note, with their ink', () async {
      await keep();
      await history.createBranch(id, 'edited');
      // (a drawing on the edited page is what says it is that page, edited)
      await bench.change(id, (n) => give(n, ['p1', 'p2x', 'p3'], {'a': 0, 'b': 1, 'c': 2, 'e': 1}));
      await keep();
      await goTo((await history.switchTo(id, 'main'))!);
      await bench.change(id, (n) => give(n, ['p1', 'p2'], {'a': 0, 'b': 1}));
      await keep();
      final merge = await history.mergeChanges(id, 'edited', await bench.load(id));
      await take(merge.changes, merge.pages);
      expect(await shown(), [['p1', 'p2x'], {'a': 'p1', 'b': 'p2x', 'e': 'p2x'}]);
    });

    test('pages left out of a pick leave what is on pages only they have', () async {
      await keep();
      await bench.change(id, (n) => give(n, ['p1', 'new', 'p2', 'p3'], {'a': 0, 'n': 1, 'b': 2, 'c': 3, 'm': 0}));
      final added = await keep();
      await bench.change(id, (n) => give(n, ['p1', 'p2', 'p3'], {'a': 0, 'b': 1, 'c': 2}));
      await keep();
      final pick = await history.prepareCherryPick(added);
      final now = await bench.load(id);
      final without = pick.run(now, only: {'stroke:m', 'stroke:n'});
      expect(pick.pagesChange(now, without), isNull);
      await take(without.ops, null);
      expect(await shown(), [['p1', 'p2', 'p3'], {'a': 'p1', 'b': 'p2', 'c': 'p3', 'm': 'p1'}]);
    });

    test('a note without a PDF and one with it cannot be put into each other', () async {
      final with_ = await keep();
      final plain = await bench.notes.createNote(title: 'Plain');
      await expectLater(history.restorePlan(with_, await bench.load(plain)), throwsA(isA<PdfPagesDiffer>()));
    });
  });

  // needs PDFium, which only a built app bundles (see pdf_arrange_test.dart)
  final pdfium = pdfiumLibrary();
  final skip = !pdfium.existsSync();

  Future<Uint8List> threePages(List<String> words) async {
    final doc = pw.Document();
    for (final text in words) {
      doc.addPage(pw.Page(pageFormat: pdf.PdfPageFormat.a4, build: (_) => pw.Text(text, style: const pw.TextStyle(fontSize: 40))));
    }
    return doc.save();
  }

  test('a page is known again after the pages were moved and another added', skip: skip, () async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    final dir = await Directory.systemTemp.createTemp('prints_');
    addTearDown(() => deleteTree(dir));
    final file = File('${dir.path}/a.pdf')..writeAsBytesSync(await threePages(['one', 'two', 'three']));
    final before = await pdfPagePrints(file.readAsBytesSync(), 'a');
    expect({for (final p in before) p.hash}, hasLength(3));
    final moved = await arrangePdfFile(file.path, [2, 0, null], fileName: 'b.pdf');
    final after = await pdfPagePrints(File(moved.path).readAsBytesSync(), moved.sha256);
    expect([after[0].hash, after[1].hash], [before[2].hash, before[0].hash]);
    expect(before.map((p) => p.hash), isNot(contains(after[2].hash)));
  });

  testWidgets('restoring in the editor brings back a page that was taken out, with its ink', skip: skip, timeout: const Timeout(Duration(minutes: 3)), (tester) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late Directory dir;
    late Database db;
    late NoteRepository repo;
    late NoteHistory history;
    late String id;
    late NoteVersion before;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('restore_pages_');
      Directory('${dir.path}/support/pdfs').createSync(recursive: true);
      db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
      history = NoteHistory(db, repo, supportDirectory: () async => Directory('${dir.path}/support'));
      id = await repo.createNote(title: 'Slides');
      final file = File('${dir.path}/support/pdfs/a.pdf')..writeAsBytesSync(await threePages(['alpha', 'bravo']));
      final note = (await repo.loadNote(id))!
        ..pdfName = 'a.pdf'
        ..pdfPath = file.path
        ..pdfSha256 = '${sha256.convert(file.readAsBytesSync())}'
        ..pdfPageCount = 2
        ..strokes = {1: [line('s1', 100)]};
      await repo.saveNote(note);
      before = (await history.snapshot(id, manual: true, label: 'Both pages'))!;
      final moved = await arrangePdfFile(file.path, [1], fileName: 'b.pdf');
      await repo.saveNote((await repo.loadNote(id))!
        ..pdfPath = moved.path
        ..pdfSha256 = moved.sha256
        ..pdfPageCount = 1
        ..strokes = {0: [line('s1', 100)]});
      await history.snapshot(id);
    });
    addTearDown(() => tester.runAsync(() => deleteTree(dir)));

    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 1));
    }

    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, history: history)));
    await settle();
    await tester.ensureVisible(find.byKey(const ValueKey('history-button')));
    await tester.tap(find.byKey(const ValueKey('history-button')));
    await settle();
    await tester.tap(find.byKey(const ValueKey('history-manual')));
    await settle();
    await tester.tap(find.byKey(ValueKey('version-menu-${before.id}')));
    await settle();
    await tester.tap(find.text('Restore').last);
    await settle();
    await tester.tap(find.byKey(const ValueKey('version-restore-ok')));
    NoteData? now;
    for (var i = 0; i < 30 && now?.pdfPageCount != 2; i++) {
      await settle();
      await tester.runAsync(() async => now = await repo.loadNote(id));
    }
    expect(now!.pdfPageCount, 2);
    expect(now!.pdfs, isNull);
    expect([for (final s in now!.strokes[1]!) s.id], ['s1']);
    expect(now!.strokes[0] ?? const [], isEmpty);
    await tester.runAsync(() async => expect('${sha256.convert(await File(now!.pdfPath!).readAsBytes())}', now!.pdfSha256, reason: 'the file it names is there, and is that file'));
  });

  /// A note from a PDF saying [base] with a branch "other" whose PDF says [other], then [main] on the main line; the merge of the
  /// branch is opened for review in the editor. [check] gets the note as stored.
  Future<void> mergeInEditor(WidgetTester tester,
      {required List<String> base,
      required List<String> other,
      required List<String> main,
      required Future<void> Function(Future<void> Function(Finder) until) review,
      required Future<void> Function(NoteData note) check}) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late Directory dir;
    late NoteRepository repo;
    late NoteHistory history;
    late String id;
    var n = 0;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('merge_pages_');
      Directory('${dir.path}/support/pdfs').createSync(recursive: true);
      final db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
      history = NoteHistory(db, repo, supportDirectory: () async => Directory('${dir.path}/support'));
      await repo.settings.set('settings_advanced', 'true');
      id = await repo.createNote(title: 'Slides');
      Future<void> give(List<String> words) async {
        final file = File('${dir.path}/support/pdfs/${n++}.pdf')..writeAsBytesSync(await threePages(words));
        await repo.saveNote((await repo.loadNote(id))!
          ..pdfName = 'a.pdf'
          ..pdfPath = file.path
          ..pdfSha256 = '${sha256.convert(file.readAsBytesSync())}'
          ..pdfPageCount = words.length
          ..pdfs = null);
      }

      await give(base);
      await history.snapshot(id);
      await history.createBranch(id, 'other');
      await give(other);
      await history.snapshot(id);
      await history.switchTo(id, 'main');
      await give(main);
      await history.snapshot(id);
    });
    addTearDown(() => tester.runAsync(() => deleteTree(dir)));

    Future<void> turn() async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pump(const Duration(milliseconds: 150));
    }

    Future<void> until(Finder finder) async {
      for (var i = 0; i < 120 && finder.evaluate().isEmpty; i++) {
        await turn();
      }
      expect(finder, findsWidgets, reason: 'on screen: ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList()}');
      await tester.pump(const Duration(seconds: 1));
    }

    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, history: history)));
    await until(find.byKey(const ValueKey('history-button')));
    await tester.ensureVisible(find.byKey(const ValueKey('history-button')));
    await tester.tap(find.byKey(const ValueKey('history-button')));
    await until(find.byKey(const ValueKey('branch-select')));
    for (var i = 0; i < 80 && tester.widget<DropdownButton<String>>(find.byKey(const ValueKey('branch-select'))).items!.length < 2; i++) {
      await turn();
    }
    await tester.tap(find.byKey(const ValueKey('branch-select')));
    await until(find.text('other'));
    await tester.tap(find.text('other').last);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const ValueKey('branch-menu')));
    await until(find.text('Merge "other" into "main"'));
    await tester.tap(find.text('Merge "other" into "main"'));
    await until(find.byKey(const ValueKey('review-pdf-pages')));
    await review(until);
    await tester.tap(find.byKey(const ValueKey('review-apply')));
    await until(find.text('1 change was put into the note'));
    await tester.runAsync(() async => check((await repo.loadNote(id))!));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 31));
      await turn();
    }
  }

  testWidgets('a merge that only adds a page leaves a note with both files, stored as such', skip: skip, timeout: const Timeout(Duration(minutes: 4)), (tester) async {
    await mergeInEditor(tester,
        base: ['alpha', 'bravo'],
        other: ['alpha', 'bravo', 'delta'],
        main: ['alpha', 'bravo', 'echo'],
        review: (_) async {},
        check: (note) async {
          expect(note.pdfPageCount, 4);
          expect(note.pdfs!.files, hasLength(2));
          for (final f in note.pdfs!.files) {
            expect('${sha256.convert(await File(f.path).readAsBytes())}', f.sha256);
          }
        });
  });

  testWidgets('two orders of pages wait for a choice', skip: skip, timeout: const Timeout(Duration(minutes: 4)), (tester) async {
    await mergeInEditor(tester,
        base: ['alpha', 'bravo', 'charlie'],
        other: ['bravo', 'alpha', 'charlie'],
        main: ['charlie', 'alpha', 'bravo'],
        review: (until) async {
          await until(find.byKey(const ValueKey('review-pdf-conflict')));
          expect(tester.widget<FilledButton>(find.byKey(const ValueKey('review-apply'))).onPressed, isNull, reason: 'nothing is chosen yet');
          await tester.tap(find.text('Take theirs'));
          for (var i = 0; i < 40 && tester.widget<FilledButton>(find.byKey(const ValueKey('review-apply'))).onPressed == null; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
            await tester.pump(const Duration(milliseconds: 150));
          }
        },
        check: (note) async {
          final prints = await pdfPagePrints(await File(note.pdfPath!).readAsBytes(), note.pdfSha256!);
          final order = note.pdfs?.layout.map((r) => r.page).toList() ?? [0, 1, 2];
          expect([for (final i in order) prints[i].words.single], ['bravo', 'alpha', 'charlie']);
        });
  });
}
