import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/pdf_note.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:notes/markdown/document_images.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notes/previews/note_preview.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/native_libs.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('the first page of a note is drawn once, kept, and drawn again when the note changed', (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('previews_');
      addTearDown(() => deleteTree(dir));
      final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      final id = await repo.createNote(title: 'Pic');
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [DrawingStroke(color: Colors.black, width: 4, points: const [Offset(50, 50), Offset(400, 300)])];
      await repo.saveNote(note);

      DocumentImages.dir = dir.path;
    final previews = NotePreviews(repo, directory: () async => dir);
      final changed = DateTime.fromMillisecondsSinceEpoch(1000);
      final file = await previews.of(id, changed);
      expect(file, isNotNull);
      expect(file!.lengthSync(), greaterThan(200));
      expect(identical(await previews.of(id, changed), file) || (await previews.of(id, changed))!.path == file.path, isTrue);

      final newer = await NotePreviews(repo, directory: () async => dir).of(id, DateTime.fromMillisecondsSinceEpoch(2000));
      expect(newer!.path, isNot(file.path));
      expect(file.existsSync(), isFalse); // the picture of the earlier state went

    });
  });

  testWidgets('a preview shows the written document, the pictures, the highlights and the text boxes too', (tester) async {
    late BuildContext host;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      host = c;
      return const SizedBox();
    })));
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('previews_')))!;
    addTearDown(() => deleteTree(dir));
    final repo = (await tester.runAsync(() async => NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath))))!;
    final id = (await tester.runAsync(() => repo.createNote(title: 'Full')))!;
    final red = (await tester.runAsync(() async {
      final r = ui.PictureRecorder();
      Canvas(r).drawRect(const Rect.fromLTWH(0, 0, 20, 20), Paint()..color = const Color(0xFFFF0000));
      final img = await r.endRecording().toImage(20, 20);
      final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!;
      final f = File('${dir.path}/red.png')..writeAsBytesSync(bytes.buffer.asUint8List());
      return f;
    }))!;
    await tester.runAsync(() async {
      final note = (await repo.loadNote(id))!;
      note.documentText = '# Big heading\n\nSome **bold** words.';
      note.images[0] = [ImageItem(id: 'i1', path: red.path, position: const Offset(500, 600), size: const Size(100, 100))];
      note.highlights[0] = [PdfHighlight(rect: const Rect.fromLTWH(100, 900, 200, 40), color: const Color(0xFF00FF00))];
      note.textBoxes[0] = [
        TextBoxWidgetModel(id: 'b1', position: const Offset(100, 1000), size: const Size(300, 100), initialText: '# Boxed', style: const TextBoxStyle(background: Color(0xFF0000FF), opacity: 1, textColor: Colors.white)),
      ];
      await repo.saveNote(note);
    });
    final previews = NotePreviews(repo, directory: () async => dir, context: () => host);
    File? file;
    unawaited(previews.of(id, DateTime.fromMillisecondsSinceEpoch(1000)).then((f) => file = f));
    for (var i = 0; i < 80 && file == null; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(file, isNotNull);
    final pixels = (await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(file!.readAsBytesSync());
      final img = (await codec.getNextFrame()).image;
      final data = (await img.toByteData())!;
      Color at(double x, double y) {
        final s = NotePreviews.width / 800;
        final o = ((y * s).round() * img.width + (x * s).round()) * 4;
        return Color.fromARGB(data.getUint8(o + 3), data.getUint8(o), data.getUint8(o + 1), data.getUint8(o + 2));
      }

      // the document's heading: dark pixels in its first lines
      var dark = 0;
      for (var y = 56.0; y < 100; y += 1) {
        for (var x = 56.0; x < 300; x += 1) {
          if (at(x, y).computeLuminance() < 0.3) dark++;
        }
      }
      return (dark: dark, picture: at(550, 650), mark: at(150, 920), box: at(380, 1090));
    }))!;
    expect(pixels.dark, greaterThan(20), reason: 'the document is drawn');
    expect(pixels.picture.r, greaterThan(0.9), reason: 'the picture is drawn');
    expect(pixels.picture.g, lessThan(0.2));
    expect(pixels.mark.g, greaterThan(0.8), reason: 'the highlight is drawn');
    expect(pixels.box.b, greaterThan(0.8), reason: 'the text box has its fill');
  });

  testWidgets('the pictures of another note stay, also when its id begins like this one', (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('previews_');
      addTearDown(() => deleteTree(dir));
      final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      final id = await repo.createNote(title: 'Pic');
      final leftOver = File('${dir.path}/$id-1000.png')..writeAsBytesSync([1]); // from an earlier run of the app
      final other = File('${dir.path}/$id-more-1000.png')..writeAsBytesSync([1]);
      final file = await NotePreviews(repo, directory: () async => dir).of(id, DateTime.fromMillisecondsSinceEpoch(2000));
      expect(file, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(leftOver.existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
      expect(file!.existsSync(), isTrue);
    });
  });

  final pdfium = pdfiumLibrary();
  testWidgets('a note made from a PDF holds it, and its preview is the first page', skip: !pdfium.existsSync(), (tester) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('pdf_note_');
      addTearDown(() => deleteTree(dir));
      final doc = pw.Document();
      doc.addPage(pw.Page(build: (_) => pw.Text('First')));
      doc.addPage(pw.Page(build: (_) => pw.Text('Second')));
      final source = File('${dir.path}/Lecture 1.pdf')..writeAsBytesSync(await doc.save());
      final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      final id = await createNoteFromPdf(repo, source.path, directory: Directory('${dir.path}/copies'));
      final note = (await repo.loadNote(id))!;
      expect(note.title, 'Lecture 1');
      expect(note.pdfPageCount, 2);
      expect(note.pdfName, 'Lecture 1.pdf');
      expect(File(note.pdfPath!).existsSync(), isTrue);
      expect(note.pdfSha256, isNotNull);
      final preview = await NotePreviews(repo, directory: () async => Directory('${dir.path}/p')).of(id, DateTime.now());
      expect(preview, isNotNull);
    });
  });
}
