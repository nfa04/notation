// ignore_for_file: use_build_context_synchronously
import '../ai/origin.dart';
import '../util/user_message.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive.dart' show Archive, ArchiveFile, CompressionType, ZipEncoder;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show BuildContext, SizedBox;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart' show PdfDocument;

import '../citations/citation_service.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import 'package:notation_content/data/safe_names.dart';
import '../data/tag_repository.dart';
import '../l10n/language.dart';
import '../markdown/live_markdown.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../models/canvas_view.dart' show canvasExtent;
import 'package:notation_content/models/page_format.dart';
import '../pdf/note_pdf_document.dart';
import '../pdf/open_pdf.dart';
import '../pdf/pdf_forms.dart';
import '../pdf/pdf_page_loader.dart';
import '../widgets/document_sheet.dart';
import '../editor/text_chain.dart' show boxesForExport;
import '../style/stylus_settings.dart';
import 'export_scene.dart';
import 'image_export.dart';
import '../editor/board_controller.dart';
import 'note_markdown.dart';
import 'note_pdf_export.dart';
import 'note_pictures.dart';
import 'widget_pictures.dart';

/// Something that kept a note from being exported, in words for a person.
class ExportException implements Exception {
  final String message;
  ExportException(this.message);
  @override
  String toString() => message;
}

/// A PDF made of a note, and how many blocks of handwriting could not be read in time (they are not text in the file).
class PdfExported {
  final Uint8List bytes;
  final int unread;
  const PdfExported(this.bytes, this.unread);
}

/// What a bulk export came to.
class BulkExportResult {
  /// The files written.
  final List<String> written;

  /// Notes left out because they are locked, and those that failed (title and why).
  final int skippedLocked;
  final List<String> failed;
  final bool cancelled;

  /// The titles of the locked notes that were left out.
  final List<String> lockedTitles;
  const BulkExportResult({required this.written, required this.skippedLocked, required this.failed, required this.cancelled, this.lockedTitles = const []});

  /// What to tell the person.
  String get message {
    final parts = <String>[
      trCount(written.length, 'Exported 1 note', 'Exported {n} notes'),
      if (skippedLocked > 0) trCount(skippedLocked, '1 locked note was skipped', '{n} locked notes were skipped'),
      if (failed.isNotEmpty) trCount(failed.length, '1 note could not be exported', '{n} notes could not be exported'),
      if (cancelled) tr('Cancelled'),
    ];
    return parts.join('. ');
  }
}

/// The pages of an export as one file: the one picture, or a ZIP of them. [wholeNote] is whether the one page is all there is.
({Uint8List bytes, String fileName, String extension}) packPages(String title, List<int> pages, List<Uint8List> made, String extension, {required bool wholeNote, bool store = true}) {
  final name = fileNameOf(title);
  if (made.length == 1) return (bytes: made.first, fileName: pages.first == 0 && wholeNote ? '$name.$extension' : '$name - ${pages.first + 1}.$extension', extension: extension);
  final digits = '${pages.last + 1}'.length;
  final archive = Archive();
  for (var k = 0; k < made.length; k++) {
    final f = ArchiveFile.bytes('$name-${'${pages[k] + 1}'.padLeft(digits, '0')}.$extension', made[k]);
    if (store) f.compression = CompressionType.none; // (a PNG is compressed already)
    archive.add(f);
  }
  return (bytes: Uint8List.fromList(ZipEncoder().encodeBytes(archive)), fileName: '$name.zip', extension: 'zip');
}

/// Exports notes (a PDF, pictures, SVG, OpenRaster, Markdown) from what is stored, with no editor: a closed note, a lot of notes at
/// once, an automation, an agent. The editor makes its own [ExportScene] from what it holds in memory and uses the same drawing code.
/// What needs the app on screen (text and formulas are drawn out of sight) is drawn at the place [host] gives; without one a PDF has
/// formulas as they are written and a picture of text fails with a message.
class NoteExportService {
  final NoteRepository repository;

  /// Numbers and lists the citations of a note in its style; null: citations are off.
  final CitationService? citations;
  final StylusSettings? stylus;

  /// Reads the handwriting of a block of strokes, and whether it can be now (the model is there and the person allows it).
  final Future<String> Function(List<DrawingStroke> strokes)? readInk;
  final bool Function()? inkReady;

  /// A place in the widget tree to draw things out of sight; null (or giving null): the app is not on screen.
  BuildContext? Function()? host;

  final Future<Directory> Function() _support;

  NoteExportService(
    this.repository, {
    this.citations,
    this.stylus,
    this.readInk,
    this.inkReady,
    this.host,
    Future<Directory> Function()? supportDirectory,
  }) : _support = supportDirectory ?? getApplicationSupportDirectory;

  static const _noHost = 'The app has to be on screen to draw the text of this note';

  /// The note [noteId] as the exports read it, or an [ExportException] when it is gone or locked. Give [note] to export it as it is
  /// (an editor's note, saved first); [dispose] it when done.
  Future<ExportScene> scene(String noteId, {NoteData? note}) async {
    if (await repository.locks.lockModeOf(noteId) != 0) throw ExportException(tr('This note is locked'));
    final own = note == null;
    final data = note ?? await repository.loadNote(noteId);
    if (data == null) throw ExportException(tr('The note does not exist'));

    // the PDFs: as the editor opens them, and a note whose PDF is missing or damaged is a notebook
    var pdfPath = data.pdfPath;
    var table = data.pdfs;
    NotePdfDocument? doc;
    final opened = <PdfDocument>[];
    if (pdfPath != null && table != null) {
      try {
        for (final file in table.files) {
          if (!await File(file.path).exists()) throw StateError('missing ${file.name}');
          final d = await openPdfFile(file.path);
          opened.add(d);
          if (d.pages.length != file.pages) throw StateError('${file.name}: ${d.pages.length} pages, not ${file.pages}');
        }
        doc = NotePdfDocument.table(opened, table.layout);
      } catch (e) {
        for (final d in opened) {
          d.dispose();
        }
        opened.clear();
        table = null;
        pdfPath = null;
      }
    } else if (pdfPath != null) {
      try {
        if (!await File(pdfPath).exists()) throw StateError('missing');
        final d = await openPdfFile(pdfPath);
        opened.add(d);
        doc = NotePdfDocument.single(d);
      } catch (e) {
        pdfPath = null;
      }
    }

    final blank = pdfPath == null;
    final infinite = data.pageFormat.isInfinite && blank;
    final paperWidth = infinite ? canvasExtent : (pdfPath != null ? basePageWidth : data.pageFormat.widthUnits(landscape: data.landscape));
    final baseHeight = infinite ? canvasExtent : paperWidth * data.pageFormat.aspect(landscape: data.landscape);
    final pageHeights = <int, double>{};
    if (doc != null) {
      for (var i = 0; i < doc.pages.length; i++) {
        final page = doc.pages[i];
        if (page.width > 0 && page.height > 0) pageHeights[i] = basePageWidth * page.height / page.width;
      }
    }
    final document = LiveMarkdownController()
      ..text = data.documentText
      ..attributes.addAll(data.documentSpans);

    // how long the written document is, as it is laid out (needs the app on screen; else it is one page)
    var documentHeight = 0.0;
    final context = host?.call();
    // (a note from a PDF has one on the pages added after the PDF)
    final hasDocumentPage = documentPageOf(isBlank: blank, infinite: infinite, nativePages: data.nativePages, pageCount: doc?.pages.length ?? 0, kept: data.documentPage) != null;
    if (hasDocumentPage && data.documentText.trim().isNotEmpty && context != null) {
      final shot = await pictureWidgets(context, [SizedBox(width: paperWidth - data.marginLeft - data.marginRight, child: LiveMarkdownView(controller: document, fontSize: DocumentSheet.fontSize))], pixelRatio: 0.1);
      documentHeight = shot.firstOrNull?.size.height ?? 0;
      for (final s in shot) {
        s?.dispose();
      }
    }

    // the style the note is cited in
    final cite = citations;
    final style = cite == null ? null : (cite.ownStyleOfNote(noteId) ?? await cite.styleOfNote(noteId));
    var closed = false;
    final cards = data.pageFormat.isBoard && infinite ? BoardController(repository) : null;
    final shownPdfPath = pdfPath;
    late final ExportScene made;
    made = ExportScene(
      noteId: noteId,
      title: data.title,
      isBlank: blank,
      infinite: infinite,
      background: data.background,
      layers: data.layers,
      paperWidth: paperWidth,
      basePageHeight: baseHeight,
      marginLeft: data.marginLeft,
      marginRight: data.marginRight,
      marginTop: data.marginTop,
      marginBottom: data.marginBottom,
      document: document,
      nativePages: data.nativePages,
      keptDocumentPage: data.documentPage,
      strokes: data.strokes,
      inkLooks: data.inkLooks,
      textBoxes: boxesForExport(data.textBoxes, context: context),
      highlights: data.highlights,
      images: data.images,
      totalPages: doc?.pages.length ?? 0,
      pdf: doc,
      pdfTable: table,
      pdfPath: shownPdfPath,
      pdfName: shownPdfPath == null ? null : data.pdfName,
      forms: PdfFormSource.forNote(table: table, path: shownPdfPath),
      formValues: data.formValues,
      sensitivity: stylus?.effectiveSensitivity ?? 0.6,
      pageHeight: (i) {
        if (made.isDocumentPage(i)) return math.max(baseHeight, documentHeight + data.marginTop + data.marginBottom);
        return pageHeights[i] ?? baseHeight;
      },
      shownHeightOf: (_) => null,
      inGutterOf: (_) => false,
      originNotes: () => originFootnotes(repository, noteId),
      citationsOf: (text) {
        if (cite == null) return null;
        final whole = made.citationText;
        return cite.documentFor(whole.contains(text) ? whole : text, style: style);
      },
      pagePng: (index) async {
        final page = doc!.pages[index];
        final dpi = await pdfRenderDpi(repository).catchError((Object _) => 200);
        final picture = await loadPdfPicture(page, math.min(maxPagePixelWidth, (page.width * dpi / 72).round()));
        try {
          return await picture.png();
        } finally {
          picture.release();
        }
      },
      host: () => closed ? null : host?.call(),
      noHostMessage: tr(_noHost),
      cards: cards,
      onDispose: () {
        closed = true;
        cards?.dispose();
        doc?.dispose();
        for (final d in opened) {
          d.dispose();
        }
        document.dispose();
        if (own) {
          for (final boxes in data.textBoxes.values) {
            for (final b in boxes) {
              b.dispose();
            }
          }
        }
      },
    );
    return made;
  }

  /// The handwriting reader for the text under the ink of a PDF, null when it is off or not there.
  Future<String> Function(List<DrawingStroke>)? get _reader => (inkReady?.call() ?? false) ? readInk : null;

  /// The note as a PDF: the text under the handwriting is what was read for the search, and what is read now (for at most a minute).
  /// [prepared] is called once the pages are laid out. Readings made now are kept for the next time.
  Future<PdfExported> exportPdf(String noteId, {NoteData? note, bool readHandwriting = true, void Function()? prepared}) async {
    final scene = await this.scene(noteId, note: note);
    try {
      final ink = await newInkText(repository, noteId, read: readHandwriting ? _reader : null);
      final bytes = await renderNotePdf(scene, PdfExportRun(ink, prepared: prepared));
      await keepExportReadings(repository, noteId, ink);
      return PdfExported(bytes, ink?.unread ?? 0);
    } finally {
      scene.dispose();
    }
  }

  /// A PNG of each of [pages] (null: all) in the size of [preset].
  Future<List<Uint8List>> exportImages(String noteId, {ImagePreset preset = ImagePreset.screen, List<int>? pages, bool seeThrough = false}) async {
    final scene = await this.scene(noteId);
    try {
      return [for (final page in pages ?? scene.picturePages) await picturePage(scene, page, preset, seeThrough: seeThrough)];
    } finally {
      scene.dispose();
    }
  }

  /// The text of an SVG file for each of [pages] (null: all).
  Future<List<String>> exportSvg(String noteId, {List<int>? pages, bool seeThrough = false}) async {
    final scene = await this.scene(noteId);
    try {
      return [for (final page in pages ?? scene.picturePages) await svgPage(scene, page, seeThrough: seeThrough)];
    } finally {
      scene.dispose();
    }
  }

  /// An OpenRaster file for each of [pages] (null: all).
  Future<List<Uint8List>> exportOra(String noteId, {ImagePreset preset = ImagePreset.web, List<int>? pages, bool seeThrough = false}) async {
    final scene = await this.scene(noteId);
    try {
      return [for (final page in pages ?? scene.picturePages) await oraPage(scene, page, preset, seeThrough: seeThrough)];
    } finally {
      scene.dispose();
    }
  }

  /// The whole note as Markdown: the file's bytes and its extension (a ZIP when it has pictures), and how many blocks of handwriting
  /// are in it as the app read them. [document] is the written document if it is not the one that was saved; [name] is what the file is
  /// called inside a ZIP; [allowLocked] is for an editor that has the note open (it was unlocked to be opened).
  Future<({Uint8List bytes, String extension, int handwriting})> exportMarkdown(String noteId, {String? document, String? name, bool allowLocked = false}) async {
    final (title, made) = await markdownOf(noteId, document: document, allowLocked: allowLocked);
    final packed = made.pack(name ?? fileNameOf(title, 'Document'));
    return (bytes: packed.bytes, extension: packed.extension, handwriting: made.handwriting);
  }

  /// The Markdown of the note before it is packed (its text and the pictures it points at as `images/...`), with the note's title.
  Future<(String, NoteMarkdown)> markdownOf(
    String noteId, {
    String? document,
    bool allowLocked = false,
    String Function(String noteId, String? fragment, String label)? linkOf,
  }) async {
    if (!allowLocked && await repository.locks.lockModeOf(noteId) != 0) throw ExportException(tr('This note is locked'));
    final note = await repository.loadNote(noteId);
    if (note == null) throw ExportException(tr('The note does not exist'));
    try {
      final text = repository.text;
      final hasNoteLink = note.documentText.contains('](note:') ||
          note.textBoxes.values.any((l) => l.any((b) => b.text.contains('](note:')));
      final titles = linkOf == null && hasNoteLink
          ? {for (final n in await repository.listNotes()) n.id: n.title}
          : const <String, String>{};
      String rewriteLink(String id, String? fragment, String label) {
        final known = titles[id];
        final display = known != null && known.trim().isNotEmpty ? known : label;
        final clean = display.replaceAll(RegExp(r'[\[\]\n]'), ' ').trim();
        return clean.isEmpty ? '(deleted note)' : '[[$clean]]';
      }

      final made = await noteToMarkdown(
        note,
        handwriting: [...await text.inkTexts(noteId), ...await text.typedLookTexts(noteId)],
        formulas: await text.inkFormulas(noteId),
        footnotes: await originFootnotes(repository, noteId),
        readPicture: (path) async {
          try {
            return await File(path).readAsBytes();
          } catch (_) {
            return null;
          }
        },
        readDocumentImage: (target) async {
          try {
            if (!target.startsWith('image:')) return null;
            final name = target.substring(6);
            if (name.isEmpty || name.contains('/') || name.contains(r'\') || name.contains('\x00') || name == '.' || name == '..') {
              return null;
            }
            final dir = p.join((await _support()).path, 'images');
            final path = p.normalize(p.join(dir, name));
            if (!isInside(dir, path)) return null;
            final file = File(path);
            if (!await file.exists()) return null;
            return await file.readAsBytes();
          } catch (_) {
            return null;
          }
        },
        linkOf: linkOf ?? rewriteLink,
        tags: await TagRepository(repository.database).tagsOf(noteId),
        properties: await repository.properties.forNote(noteId),
        document: document,
        cardTitles: await cardTitlesOf(note, repository),
      );
      return (note.title, made);
    } finally {
      for (final boxes in note.textBoxes.values) {
        for (final b in boxes) {
          b.dispose();
        }
      }
    }
  }

  // ---- into files -------------------------------------------------------------------------------------------------------------

  Future<void> _writeAtomic(String path, Uint8List bytes) async {
    final part = File('$path.part');
    await part.parent.create(recursive: true);
    try {
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(path);
    } catch (_) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// Writes the note as a PDF to [path]; null if it worked, else why not.
  Future<String?> writePdf(String noteId, String path, {void Function()? prepared}) async {
    try {
      await _writeAtomic(path, (await exportPdf(noteId, prepared: prepared)).bytes);
      return null;
    } catch (e) {
      return userMessage(e);
    }
  }

  /// Writes a PNG of each page into [dir], named after the note (and the page when there are several); says what it did.
  Future<String> writeImagesInto(String noteId, String dir, ImagePreset preset) async {
    try {
      final title = (await repository.noteInfo(noteId))?.title ?? '';
      final scene = await this.scene(noteId);
      try {
        final pages = scene.picturePages;
        final name = fileNameOf(title);
        final digits = '${pages.last + 1}'.length;
        for (final page in pages) {
          final bytes = await picturePage(scene, page, preset, seeThrough: false);
          await _writeAtomic(p.join(dir, pages.length == 1 ? '$name.png' : '$name-${'${page + 1}'.padLeft(digits, '0')}.png'), bytes);
        }
        return trCount(pages.length, 'Saved 1 picture in {dir}', 'Saved {n} pictures in {dir}').replaceAll('{dir}', dir);
      } finally {
        scene.dispose();
      }
    } catch (e) {
      return tr('Could not save the pictures: {error}', {'error': userMessage(e)});
    }
  }

  /// Writes the note as Markdown at [path]; null if it worked, else why not.
  Future<String?> writeMarkdown(String noteId, String path) async {
    try {
      await _writeAtomic(path, (await exportMarkdown(noteId)).bytes);
      return null;
    } catch (e) {
      return userMessage(e);
    }
  }

  /// A file name in [dir] that is free: [name] with [extension], or numbered when one is there already.
  static String freeName(Directory dir, String name, String extension, Set<String> taken) {
    var candidate = '$name.$extension';
    for (var n = 2; taken.contains(candidate) || File(p.join(dir.path, candidate)).existsSync(); n++) {
      candidate = '$name ($n).$extension';
    }
    taken.add(candidate);
    return candidate;
  }

  /// Exports [noteIds] one file each into [dir] (`pdf` or `markdown`). Locked notes are skipped and counted. [progress] is told how many
  /// are done; [cancelled] is asked before each note.
  Future<BulkExportResult> exportMany(List<String> noteIds, String format, Directory dir, {void Function(int done, int total)? progress, bool Function()? cancelled}) async {
    assert(format == 'pdf' || format == 'markdown');
    await dir.create(recursive: true);
    final written = <String>[], failed = <String>[];
    final taken = <String>{};
    var locked = 0, done = 0, stopped = false;
    progress?.call(0, noteIds.length);
    for (final id in noteIds) {
      if (cancelled?.call() ?? false) {
        stopped = true;
        break;
      }
      final info = await repository.noteInfo(id);
      try {
        if (info == null) throw ExportException(tr('The note does not exist'));
        if (await repository.locks.lockModeOf(id) != 0) {
          locked++;
        } else if (format == 'pdf') {
          final out = await exportPdf(id);
          final path = p.join(dir.path, freeName(dir, fileNameOf(info.title), 'pdf', taken));
          await _writeAtomic(path, out.bytes);
          written.add(path);
        } else {
          final out = await exportMarkdown(id);
          final path = p.join(dir.path, freeName(dir, fileNameOf(info.title), out.extension, taken));
          await _writeAtomic(path, out.bytes);
          written.add(path);
        }
      } catch (e) {
        debugPrint('[export] note $id could not be exported: $e');
        failed.add('${info?.title ?? id}: ${userMessage(e)}');
      }
      done++;
      progress?.call(done, noteIds.length);
    }
    return BulkExportResult(written: written, skippedLocked: locked, failed: failed, cancelled: stopped);
  }
}
