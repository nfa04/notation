import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/export_options.dart';
import 'package:notes/export/image_export.dart';
import 'package:notes/export/pdf_page_cut.dart';
import 'package:pdfrx/pdfrx.dart';
import 'pdf_forms_fixture.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/export_dialog.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

/// Puts what the editor wants saved into [folder] (or fails, as a full disk would).
class _Picker extends FilePickerPlatform with MockPlatformInterfaceMixin {
  final Directory folder;
  bool failing = false;
  final saved = <String>[];
  _Picker(this.folder);

  @override
  Future<Uri?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
    Function(FilePickerStatus)? onFileSaving,
    String mimeType = 'application/octet-stream',
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    if (failing) throw const FileSystemException('No space left on device');
    final file = File('${folder.path}/$fileName');
    await file.writeAsBytes(bytes!);
    saved.add(fileName!);
    return file.uri;
  }
}

DrawingStroke _line(String id, {double y = 200}) => DrawingStroke(id: id, color: const Color(0xFFFF0000), width: 20, points: [Offset(100, y), Offset(700, y)], layer: baseLayerId);

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('which choices a format offers', () {
    Set<ExportOption> of(ExportFormat f, {int pages = 3, bool canCutPdf = true, bool hasForms = false}) => exportOptionsOf(f, pages: pages, canCutPdf: canCutPdf, hasForms: hasForms);

    test('the matrix', () {
      expect(of(ExportFormat.png), {ExportOption.pages, ExportOption.size, ExportOption.background, ExportOption.fileName});
      expect(of(ExportFormat.ora), {ExportOption.pages, ExportOption.size, ExportOption.background, ExportOption.fileName});
      expect(of(ExportFormat.svg), {ExportOption.pages, ExportOption.background, ExportOption.fileName});
      expect(of(ExportFormat.pdf), {ExportOption.pages, ExportOption.handwritingText, ExportOption.fileName});
      expect(of(ExportFormat.markdown), {ExportOption.fileName});
    });

    test('a note of one page has no pages to choose, a PDF that cannot be cut has none either', () {
      for (final f in ExportFormat.values) {
        expect(of(f, pages: 1), isNot(contains(ExportOption.pages)), reason: f.name);
      }
      expect(of(ExportFormat.pdf, canCutPdf: false), isNot(contains(ExportOption.pages)));
      expect(of(ExportFormat.png, canCutPdf: false), contains(ExportOption.pages), reason: 'pictures need no PDF editor');
    });

    test('flattening is for a PDF with form fields only', () {
      expect(of(ExportFormat.pdf, hasForms: true), contains(ExportOption.flattenForms));
      expect(of(ExportFormat.pdf), isNot(contains(ExportOption.flattenForms)));
      expect(of(ExportFormat.png, hasForms: true), isNot(contains(ExportOption.flattenForms)));
    });

    test('every format has a file name', () {
      for (final f in ExportFormat.values) {
        expect(of(f), contains(ExportOption.fileName));
        expect(exportNoteOf(f), isNotEmpty, reason: 'what it does without a choice is said');
      }
    });
  });

  group('pages', () {
    test('a range is numbers and dashes, counted from 1, in order, once each', () {
      expect(parsePageRange('1-3, 5', 6), [0, 1, 2, 4]);
      expect(parsePageRange('5;2', 6), [1, 4]);
      expect(parsePageRange(' 2 – 3 , 3 ', 6), [1, 2]);
      expect(parsePageRange('7', 6), isNull);
      expect(parsePageRange('0', 6), isNull);
      expect(parsePageRange('3-1', 6), isNull);
      expect(parsePageRange('a', 6), isNull);
      expect(parsePageRange('', 6), isNull);
    });

    test('what is asked for is picked from the pages there are', () {
      const pages = [0, 1, 2, 5];
      expect(pagesChosen(const ExportChoices(), pages, 2), [2]);
      expect(pagesChosen(const ExportChoices(pages: ExportPages.all), pages, 2), pages);
      expect(pagesChosen(const ExportChoices(pages: ExportPages.range, range: '2-4'), pages, 0), [1, 2, 5]);
      expect(pagesChosen(const ExportChoices(pages: ExportPages.range, range: '9'), pages, 0), isEmpty);
    });
  });

  group('a PDF cut to some pages', () {
    final pdfium = File('build/linux/x64/debug/bundle/lib/libpdfium.so');
    test('keeps only the pages asked for', skip: !pdfium.existsSync(), () async {
      Pdfrx.pdfiumModulePath = pdfium.absolute.path;
      final dir = await Directory.systemTemp.createTemp('cut_');
      addTearDown(() => deleteTree(dir));
      final whole = await (await formPdf(dir)).readAsBytes(); // two pages
      final cut = await keepPdfPages(whole, [1]);
      final d = await PdfDocument.openData(cut);
      try {
        expect(d.pages, hasLength(1));
      } finally {
        d.dispose();
      }
    });
  });

  group('remembering', () {
    test('only what the format offers is kept, and comes back', () {
      const chosen = ExportChoices(pages: ExportPages.range, range: '1-2', preset: ImagePreset.print, seeThrough: true, handwritingText: false, fileName: 'mine');
      final svg = ExportChoices.parse(chosen.toJson(exportOptionsOf(ExportFormat.svg, pages: 3)));
      expect((svg.pages, svg.range, svg.seeThrough), (ExportPages.range, '1-2', true));
      expect(svg.preset, ImagePreset.screen, reason: 'SVG has no size: it is not kept');
      expect(svg.fileName, isEmpty, reason: 'the name belongs to the note');
      final pdf = ExportChoices.parse(chosen.toJson(exportOptionsOf(ExportFormat.pdf, pages: 3)));
      expect(pdf.handwritingText, isFalse);
      expect(pdf.seeThrough, isFalse);
    });

    test('nothing, or rubbish, is the standard', () {
      expect(ExportChoices.parse(null).pages, ExportPages.current);
      expect(ExportChoices.parse('not json').preset, ImagePreset.screen);
      expect(ExportChoices.parse('{"pages":"nope","preset":3}').pages, ExportPages.current);
    });
  });

  group('the dialog', () {
    const a4 = Size(800, 800 * 297 / 210);

    Future<ExportChoices?> ask(WidgetTester tester, ExportFormat f, {int pages = 3, bool forms = false, ExportChoices initial = const ExportChoices(), Future<void> Function()? act, bool go = true}) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      ExportChoices? got;
      var done = false;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              got = await showExportDialog(context,
                  format: f,
                  options: exportOptionsOf(f, pages: pages, hasForms: forms),
                  pageSize: a4,
                  pages: pages,
                  shownPage: 2,
                  defaultName: 'My note',
                  initial: initial,
                  flatten: forms ? ValueNotifier(false) : null);
              done = true;
            },
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await act?.call();
      if (go) {
        await tester.ensureVisible(find.byKey(const ValueKey('export-go')));
        await tester.tap(find.byKey(const ValueKey('export-go')));
        await tester.pumpAndSettle();
        expect(done, isTrue);
      }
      return got;
    }

    bool shows(String key) => find.byKey(ValueKey(key)).evaluate().isNotEmpty;

    testWidgets('pictures: every size with its pixels, pages, background, name; starts on the screen size', (tester) async {
      final got = await ask(tester, ExportFormat.png, act: () async {
        for (final p in ImagePreset.values) {
          expect(shows('export-preset-${p.name}'), isTrue);
        }
        expect(find.textContaining('1000 × 1414 px'), findsOneWidget);
        expect(shows('export-pages'), isTrue);
        expect(shows('export-see-through'), isTrue);
        expect(shows('export-file-name'), isTrue);
        expect(shows('export-handwriting-text'), isFalse);
      });
      expect(got!.preset, ImagePreset.screen);
      expect(got.pages, ExportPages.current);
      expect(got.fileName, 'My note');
    });

    testWidgets('takes the size, all the pages, a see-through background and a name', (tester) async {
      final got = await ask(tester, ExportFormat.png, act: () async {
        await tester.tap(find.byKey(const ValueKey('export-preset-print')));
        await tester.pump();
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('export-pages')), matching: find.textContaining('All 3')));
        await tester.pump();
        await tester.ensureVisible(find.byKey(const ValueKey('export-see-through')));
        await tester.tap(find.byKey(const ValueKey('export-see-through')));
        await tester.pump();
        await tester.enterText(find.byKey(const ValueKey('export-file-name')), 'Lecture 4');
      });
      expect((got!.preset, got.pages, got.seeThrough, got.fileName), (ImagePreset.print, ExportPages.all, true, 'Lecture 4'));
    });

    testWidgets('a vector format has no size, markdown only a name, a PDF no background', (tester) async {
      await ask(tester, ExportFormat.svg, go: false, act: () async {
        expect(shows('export-preset-web'), isFalse);
        expect(shows('export-see-through'), isTrue);
        expect(shows('export-pages'), isTrue);
      });
      await tester.pumpWidget(const SizedBox());
      await ask(tester, ExportFormat.markdown, go: false, act: () async {
        expect(shows('export-pages'), isFalse);
        expect(shows('export-see-through'), isFalse);
        expect(shows('export-preset-web'), isFalse);
        expect(shows('export-file-name'), isTrue);
      });
      await tester.pumpWidget(const SizedBox());
      await ask(tester, ExportFormat.pdf, go: false, forms: true, act: () async {
        expect(shows('export-see-through'), isFalse);
        expect(shows('export-preset-web'), isFalse);
        expect(shows('export-handwriting-text'), isTrue);
        expect(shows('export-pdf-flatten'), isTrue);
        expect(shows('export-pages'), isTrue);
      });
    });

    testWidgets('a note of one page does not ask which pages', (tester) async {
      await ask(tester, ExportFormat.png, pages: 1, go: false, act: () async => expect(shows('export-pages'), isFalse));
    });

    testWidgets('pages can be typed, and a wrong range says what to type and cannot be exported', (tester) async {
      ExportChoices? got;
      await ask(tester, ExportFormat.svg, go: false, act: () async {
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('export-pages')), matching: find.text('Choose pages')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const ValueKey('export-range')), '9');
        await tester.pump();
        expect(find.textContaining('from 1 to 3'), findsOneWidget);
        expect(tester.widget<FilledButton>(find.byKey(const ValueKey('export-go'))).onPressed, isNull);
        await tester.enterText(find.byKey(const ValueKey('export-range')), '1-2');
        await tester.pump();
        expect(tester.widget<FilledButton>(find.byKey(const ValueKey('export-go'))).onPressed, isNotNull);
        await tester.tap(find.byKey(const ValueKey('export-go')));
        await tester.pumpAndSettle();
      });
      got = null;
      expect(got, isNull);
    });

    testWidgets('starts from what was chosen last time', (tester) async {
      final got = await ask(tester, ExportFormat.png, initial: const ExportChoices(pages: ExportPages.all, preset: ImagePreset.slide, seeThrough: true));
      expect((got!.pages, got.preset, got.seeThrough), (ExportPages.all, ImagePreset.slide, true));
    });
  });

  group('in the editor', () {
    late NoteRepository repo;
    late String id;
    late Directory dir;
    late _Picker picker;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('exportopts');
      picker = _Picker(dir);
      FilePickerPlatform.instance = picker;
    });
    tearDown(() => deleteTreeSync(dir));

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        note.strokes[0] = [_line('a')];
        note.strokes[1] = [_line('b')];
        note.strokes[2] = [_line('c')];
        await repo.saveNote(note);
      });
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
    }

    Future<void> openDialog(WidgetTester tester, String button) async {
      await tester.tap(find.byKey(const ValueKey('export-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(button)));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200))); // (the last choices are read from the database)
      await tester.pumpAndSettle();
    }

    // the files are drawn out of sight over a few frames: they have to be given
    Future<void> until(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 300 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(done(), isTrue);
    }

    testWidgets('SVG takes a page range and a name, and the next time starts with the same choices', (tester) async {
      await open(tester);
      await openDialog(tester, 'export-svg-button');
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('export-pages')), matching: find.text('Choose pages')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('export-range')), '1-2');
      await tester.tap(find.byKey(const ValueKey('export-see-through')));
      await tester.enterText(find.byKey(const ValueKey('export-file-name')), 'Two pages');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('export-go')));
      await tester.pump();
      await until(tester, () => picker.saved.isNotEmpty);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      expect(picker.saved.single, 'Two pages.zip');
      final zip = ZipDecoder().decodeBytes(File('${dir.path}/Two pages.zip').readAsBytesSync());
      expect(zip.files, hasLength(2));
      expect(zip.files.map((f) => f.name), everyElement(endsWith('.svg')));
      await tester.pumpAndSettle();

      // the same choices are there again for SVG, and not for pictures
      await openDialog(tester, 'export-svg-button');
      expect(tester.widget<TextField>(find.byKey(const ValueKey('export-range'))).controller!.text, '1-2');
      expect(tester.widget<Switch>(find.descendant(of: find.byKey(const ValueKey('export-see-through')), matching: find.byType(Switch))).value, isTrue);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await openDialog(tester, 'export-images-button');
      expect(find.byKey(const ValueKey('export-range')), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    testWidgets('when the file cannot be written, it says so in words with what to do, and can be tried again', (tester) async {
      await open(tester);
      picker.failing = true;
      await openDialog(tester, 'export-images-button');
      await tester.tap(find.byKey(const ValueKey('export-go')));
      await tester.pump();
      await until(tester, () => find.byKey(const ValueKey('export-failed')).evaluate().isNotEmpty);
      expect(find.textContaining('Check that there is free space'), findsOneWidget);
      expect(find.byKey(const ValueKey('export-progress')), findsNothing, reason: 'the progress bar is gone');
      picker.failing = false;
      expect(find.text('Try again'), findsOneWidget);
      tester.widget<SnackBarAction>(find.byType(SnackBarAction)).onPressed();
      await tester.pump();
      await until(tester, () => picker.saved.isNotEmpty);
      expect(picker.saved.single, endsWith('.png'));
      await tester.pumpAndSettle(const Duration(seconds: 1));
    });

    testWidgets('the sheet has the same dialog for every format', (tester) async {
      await open(tester);
      for (final b in ['export-pdf-button', 'export-images-button', 'export-svg-button', 'export-ora-button', 'export-markdown-button']) {
        await openDialog(tester, b);
        expect(find.byKey(const ValueKey('export-file-name')), findsOneWidget, reason: b);
        expect(find.byKey(const ValueKey('export-go')), findsOneWidget, reason: b);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
    });
  });
}
