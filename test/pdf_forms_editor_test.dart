import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/models/editor_handles.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:pdf_overlay/pdf_overlay.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'pdf_forms_fixture.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  // needs PDFium, which only a built app bundles (see pdf_page_loader_test.dart)
  final pdfium = File('build/linux/x64/debug/bundle/lib/libpdfium.so');
  final skip = !pdfium.existsSync();

  late NoteRepository repo;
  late String id;
  late Directory dir;

  Future<void> create(WidgetTester tester, {Future<void> Function(NoteRepository repo, String id)? also}) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('fm_');
      final file = await formPdf(dir);
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.pdfName = 'f.pdf';
      note.pdfPath = file.path;
      note.pdfPageCount = 2;
      await repo.saveNote(note);
      await also?.call(repo, id);
    });
    addTearDown(() => deleteTree(dir));
  }

  Future<void> open(WidgetTester tester, {String first = 'name'}) async {
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: UniqueKey(), noteId: id, repository: repo)));
    // waits until the page is drawn and its fields are read
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byKey(ValueKey('form-$first-0')).evaluate().isNotEmpty) return;
    }
    fail('the fields were not shown');
  }

  Future<void> saved(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<Map<String, List<String>>> stored(WidgetTester tester) async => (await tester.runAsync(() async => (await repo.loadNote(id))!.formValues))!;

  Future<void> fill(WidgetTester tester) async {
    // a text field is written in where it is
    await tester.tap(find.byKey(const ValueKey('form-name-0')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('form-edit-name')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('form-edit-name')), 'Ada Lovelace');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 100));
    // a checkbox is switched
    await tester.tap(find.byKey(const ValueKey('form-agree-0')));
    await tester.pump(const Duration(milliseconds: 100));
    // a choice opens a menu
    await tester.tap(find.byKey(const ValueKey('form-country-0')));
    await tester.pumpAndSettle();
    expect(find.text('Italy'), findsOneWidget);
    await tester.tap(find.text('Germany'));
    await tester.pumpAndSettle();
  }

  testWidgets('fields are filled in on the page and the values are saved with the note, and shown again when it is reopened', skip: skip, (tester) async {
    await create(tester);
    await open(tester);
    await fill(tester);
    expect(find.text('Ada Lovelace'), findsOneWidget);
    expect(find.text('Germany'), findsOneWidget);
    await saved(tester);
    expect(await stored(tester), {
      'name': ['Ada Lovelace'],
      'agree': ['Yes'],
      'country': ['Germany'],
    });

    // reopened (a new editor, the values read from the store)
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));
    await open(tester);
    expect(find.text('Ada Lovelace'), findsOneWidget);
    expect(find.text('Germany'), findsOneWidget);
    // (a field written back to what the PDF had is no change any more)
    await tester.tap(find.byKey(const ValueKey('form-agree-0')));
    await tester.pump(const Duration(milliseconds: 100));
    await saved(tester);
    expect((await stored(tester)).containsKey('agree'), isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('exported, the fields stay fillable with the values in them; flattened, there are none and the text is in the page', skip: skip, timeout: const Timeout(Duration(minutes: 3)), (tester) async {
    await create(tester, also: (repo, id) async {
      final note = (await repo.loadNote(id))!;
      note.formValues = {
        'name': ['Ada Lovelace'],
        'agree': ['Yes'],
        'country': ['Germany'],
        'city': ['Zürich'],
      };
      await repo.saveNote(note);
    });
    await open(tester);
    final fillable = '${dir.path}/fillable.pdf';
    await exportTo(tester, fillable);
    final bytes = await tester.runAsync(() => File(fillable).readAsBytes());
    final back = readFormFields(bytes!);
    expect(back.map((f) => f.name), ['name', 'agree', 'country', 'city']);
    expect(back.map((f) => f.value), [
      ['Ada Lovelace'],
      ['Yes'],
      ['Germany'],
      ['Zürich'],
    ]);

    // the menu beside the export button flattens the form
    await tester.tap(find.byKey(const ValueKey('export-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('export-pdf-button')));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300))); // (the last choices are read from the database)
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('export-pdf-flatten')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    final flat = '${dir.path}/flat.pdf';
    await exportTo(tester, flat);
    final flatBytes = (await tester.runAsync(() => File(flat).readAsBytes()))!;
    expect(readFormFields(flatBytes), isEmpty);
    final text = await tester.runAsync(() async {
      final d = await PdfDocument.openData(flatBytes);
      try {
        return [for (final p in d.pages) (await p.loadText())!.fullText];
      } finally {
        d.dispose();
      }
    });
    expect(text![0], contains('Ada Lovelace'));
    expect(text[0], contains('Germany'));
    expect(text[1], contains('Zürich'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('a note made of several PDFs has what was filled into every file written into its pages', skip: skip, timeout: const Timeout(Duration(minutes: 3)), (tester) async {
    await create(tester, also: (repo, id) async {
      final b = await formPdf(dir, fileName: 'b.pdf');
      NotePdf entry(String name, String path) => NotePdf(name: name, path: path, sha256: sha256.convert(File(path).readAsBytesSync()).toString(), pages: 2);
      final a = entry('f.pdf', '${dir.path}/f.pdf');
      final note = (await repo.loadNote(id))!;
      note.pdfSha256 = a.sha256;
      note.pdfPageCount = 3;
      note.pdfs = NotePdfs([a, entry('b.pdf', b.path)], const [PdfPageRef(1, 0), PdfPageRef(0, 0), PdfPageRef(1, 1)]);
      // (the same field names in both files: the second file's are 1:name and 1:city)
      note.formValues = {
        'name': ['from the first'],
        '1:name': ['from the second'],
        '1:city': ['Bern'],
      };
      await repo.saveNote(note);
    });
    await open(tester, first: '1:name');
    final out = '${dir.path}/table.pdf';
    await exportTo(tester, out);
    final bytes = (await tester.runAsync(() => File(out).readAsBytes()))!;
    final text = await tester.runAsync(() async {
      final d = await PdfDocument.openData(bytes);
      try {
        return [for (final p in d.pages) (await p.loadText())!.fullText];
      } finally {
        d.dispose();
      }
    });
    expect(text, hasLength(3));
    expect(text![0], contains('from the second'), reason: 'the first page is the second file\'s first page');
    expect(text[1], contains('from the first'));
    expect(text[2], contains('Bern'));
    expect(readFormFields(bytes), isEmpty, reason: 'the form is part of the pages');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));
  });
}

/// Exports the open note to [out].
Future<void> exportTo(WidgetTester tester, String out) async {
  final handle = tester.state(find.byType(FixedPageNoteEditor)) as NoteEditorHandle;
  String? problem = 'pending';
  var done = false;
  handle.exportPdfTo(out).then((r) {
    problem = r;
    done = true;
  });
  for (var i = 0; i < 150 && !done; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(problem, isNull);
}
