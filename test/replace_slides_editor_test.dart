// The slides of a note replaced by a corrected file: what is written on them goes with its slide, as one step to take back.
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/bookmark_repository.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notes/pdf/pdf_page_loader.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_file_picker.dart';
import 'support/native_libs.dart';
import 'support/temp_dir.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String dir;
  _Paths(this.dir);

  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

DrawingStroke _stroke() => DrawingStroke(color: Colors.black, width: 3, points: [for (var i = 0; i < 20; i++) Offset(100.0 + i * 5, 300.0 + i)]);

// invented slides
const _trees = ['Balanced trees', 'rotations keep the height logarithmic', 'insertion walks from root to leaf'];
const _graphs = ['Shortest paths', 'relax every edge in the frontier', 'negative weights break this greedy rule'];
const _heaps = ['Binary heaps', 'parent smaller than both children', 'sifting restores order after removal'];
const _queues = ['Circular queues', 'head and tail wrap around', 'capacity stays fixed forever'];
const _intro = ['Course outline', 'welcome to the fourth lecture', 'questions are answered on Friday'];
const _heapsNow = ['Binary heaps', 'a new remark about arrays stands here', 'parent smaller than both children', 'sifting restores order after removal'];

Future<String> _pdf(Directory dir, String name, List<List<String>> slides) async {
  final doc = pw.Document();
  for (final lines in slides) {
    doc.addPage(pw.Page(build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [for (final l in lines) pw.Text(l)])));
  }
  return (File('${dir.path}/$name.pdf')..writeAsBytesSync(await doc.save())).path;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  // needs PDFium, which only a built app bundles (see pdf_page_loader_test.dart)
  final pdfium = pdfiumLibrary();

  for (final several in [false, true]) {
    testWidgets('replacing the slides keeps the ink, highlights, bookmarks, cards and evidence (${several ? 'one of two files' : 'one file'})',
        skip: !pdfium.existsSync(), timeout: const Timeout(Duration(minutes: 4)), (tester) async {
      Pdfrx.pdfiumModulePath = pdfium.absolute.path;
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late NoteRepository repo;
      late String id;
      late Directory dir;
      late String corrected;
      late CardRepository cards;
      late MasteryRepository mastery;
      late BookmarkRepository marks;
      late Rect marked;
      late Database db;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('rs_');
        final old = await _pdf(dir, 'lecture', [_trees, _graphs, _heaps, _queues]);
        corrected = await _pdf(dir, 'lecture-corrected', [_intro, _trees, _graphs, _heapsNow]);
        final other = await _pdf(dir, 'sheet', [['Exercise sheet', 'solve all of it at home']]);
        // (a database of this test's own: the one in memory is the same for all who open it)
        db = await AppDatabase.open(path: '${dir.path}/notes.db');
        repo = NoteRepository(db);
        cards = CardRepository(db);
        mastery = MasteryRepository(db);
        marks = BookmarkRepository(db);
        id = await repo.createNote();
        // the first word of the second line of the heaps slide is highlighted
        final doc = await PdfDocument.openFile(old);
        final words = await loadPdfWords(await doc.pages[2].ensureLoaded());
        final w = words.lines[1].words.first;
        final k = basePageWidth / words.pageWidth;
        marked = Rect.fromLTRB(w.xMin * k, w.yMin * k, w.xMax * k, w.yMax * k);
        doc.dispose();
        final note = (await repo.loadNote(id))!;
        note.pdfName = 'lecture.pdf';
        note.pdfPath = old;
        note.pdfPageCount = several ? 5 : 4;
        if (several) {
          note.pdfs = NotePdfs.inOrder([NotePdf(name: 'lecture.pdf', path: old, sha256: 'a', pages: 4), NotePdf(name: 'sheet.pdf', path: other, sha256: 'b', pages: 1)]);
        }
        note.strokes[1] = [_stroke()];
        note.strokes[3] = [_stroke(), _stroke()];
        note.highlights[2] = [PdfHighlight(rect: marked, color: const Color(0x66FFFF00))];
        await repo.saveNote(note);
        await cards.addAll(id, const [Flashcard('about heaps', 'a', page: 2)]);
        await mastery.add(MasteryEntry.now(id, 1, page: 1));
        await marks.replace(id, const [PageBookmark(2, 'exam')]);
      });
      addTearDown(() => deleteTree(dir));
      PathProviderPlatform.instance = _Paths(dir.path);
      FilePickerPlatform.instance = FakeFilePicker(pick: [corrected]);

      Future<void> settle([int rounds = 40]) async {
        for (var i = 0; i < rounds; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<String> saved() async {
        await tester.pump(const Duration(seconds: 1));
        return (await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          final n = (await repo.loadNote(id))!;
          final strokes = {for (final e in n.strokes.entries) if (e.value.isNotEmpty) e.key: e.value.length};
          final lit = [for (final e in n.highlights.entries) if (e.value.isNotEmpty) e.key];
          return 'strokes $strokes, highlights $lit, bookmarks ${[for (final b in await marks.list(id)) '${b.page} ${b.label}']}, '
              'card ${(await cards.all()).single.card.page}, evidence ${(await mastery.all()).single.page}, '
              '${n.pdfs == null ? '${n.pdfName} ${n.pdfPageCount}' : '${[for (final f in n.pdfs!.files) f.name]} ${n.pdfs!.layout.join(' ')}'}';
        }))!;
      }

      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, cards: cards, masteryLog: mastery, bookmarks: marks)));
      await settle();
      final before = await saved();
      expect(before, startsWith('strokes {1: 1, 3: 2}, highlights [2], bookmarks [2 exam], card 2, evidence 1'));

      await tester.tap(find.byKey(ValueKey(several ? 'pdf-files-menu' : 'pages-menu')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(ValueKey(several ? 'replace-pdf-0' : 'replace-slides')));
      await settle(60);
      await tester.tap(find.byKey(const ValueKey('replace-go')));
      await settle(60);

      // the queue slide is gone and was written on: it stays after the heaps, marked
      final after = await saved();
      expect(
        after,
        'strokes {2: 1, 4: 2}, highlights [3], bookmarks [3 exam, 4 old slide], card 3, evidence 2, '
        '${several ? '[lecture-corrected.pdf, sheet.pdf, lecture.pdf (old slides)] 0:0 0:1 0:2 0:3 2:3 1:0' : 'lecture-corrected.pdf 5'}',
      );
      final moved = (await tester.runAsync(() async => (await repo.loadNote(id))!.highlights[3]!.single.rect))!;
      expect(moved.top, greaterThan(marked.top), reason: 'a line came above the marked word');

      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await settle();
      expect(await saved(), before);
      await tester.tap(find.byKey(const ValueKey('redo-any')));
      await settle();
      expect(await saved(), after);

      await tester.pumpWidget(const SizedBox());
      await settle(5);
      await tester.runAsync(db.close);
    });
  }
}
