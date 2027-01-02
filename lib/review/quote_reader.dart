/// Reads the quotes of notes: their marks, the words of the PDF under them, and the page each is printed on.
///
/// What was read of a file is kept in memory by the file's own hash and the page of the file, so it cannot be stale: pages that move
/// keep their file and page, and a replaced PDF has another hash. A locked note is not read unless the editor, which has it open,
/// hands in what is on it.
library;

import 'dart:ui' show ImageByteFormat, Rect;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:notation_content/data/note_data.dart';
import 'package:pdfrx/pdfrx.dart';

import '../ai/flashcards.dart';
import '../core/page_moves.dart';
import '../data/note_repository.dart';
import '../data/page_move_repository.dart';
import '../l10n/language.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/page_format.dart';
import '../models/pdf_models.dart';
import '../models/stroke_cut.dart';
import '../pdf/open_pdf.dart';
import '../pdf/pdf_labels.dart';
import '../pdf/pdf_page_loader.dart';
import '../scan/ocr_service.dart';
import 'quote_store.dart';
import 'quotes.dart';

/// The words of some pages of a PDF file (zero-based), for those that can be read.
typedef QuotePages = Future<Map<int, PdfPageWords>> Function(String path, Set<int> pages);

/// The text of a marked part of a page of a PDF read from its picture (a scan); null when there is no reader or it cannot.
typedef ScanReader = Future<String?> Function(String path, int page, Rect area, double pageUnits);

Future<Map<int, PdfPageWords>> readPdfQuoteWords(String path, Set<int> pages) async {
  try {
    final doc = await openPdfFile(path);
    try {
      return {for (final i in pages) if (i >= 0 && i < doc.pages.length) i: await loadPdfWords(await doc.pages[i].ensureLoaded())};
    } finally {
      await doc.dispose();
    }
  } catch (e) {
    debugPrint('reading the words of a PDF for quotes failed: $e');
    return const {};
  }
}

/// What the card maker starts with for a card about [q]: the quote as the answer, for the person to write the question.
Flashcard quoteCardDraft(Quote q, String source) => Flashcard('', '\u201C${q.text}\u201D\n\n$source, ${tr('p. {page}', {'page': q.pageLabel})}', page: q.page);

/// The card as [written] in the card maker, citing the page of [q] (so that it counts for that place).
Flashcard quoteCard(Flashcard written, Quote q) => Flashcard(written.front, written.back, page: q.page, kind: written.kind, media: written.media);

/// The page of [note] that the place [anchor] of a quote's link is on now: where its mark is, else (the mark was taken away) where
/// the page it was on went by the note's [moves]; null: that page is gone.
int? pageOfAnchor(String anchor, NoteData note, PageMoves moves) {
  final place = parseQuoteAnchor(anchor);
  if (place == null) return null;
  for (final e in note.highlights.entries) {
    if (e.value.any((h) => h.id == place.mark)) return e.key;
  }
  for (final e in note.strokes.entries) {
    if (e.value.any((s) => s.id == place.mark)) return e.key;
  }
  return moves.current(place.page, place.since);
}

/// The brush the marker is (see brushes).
const _markerBrush = 'marker';

/// The marks of [note]: its highlights, and the lines of the highlighter and the marker that are flat enough to lie over a line of text
/// (whether they lie on words is seen when the words are read).
List<QuoteMark> marksOf(NoteData note) {
  final comments = {for (final boxes in note.textBoxes.values) for (final b in boxes) b.id: b.text.replaceFirst(RegExp(r'^Comment:\s*'), '').trim()};
  return [
    for (final e in note.highlights.entries)
      for (final h in e.value) QuoteMark(id: h.id, page: e.key, rect: h.rect, color: h.color.toARGB32(), comment: comments[h.commentBox] ?? ''),
    for (final e in note.strokes.entries)
      for (final s in e.value)
        if (_band(s) case final band?) QuoteMark(id: s.id, page: e.key, rect: band, color: s.color.toARGB32()),
  ];
}

Rect? _band(DrawingStroke s) {
  if (s.points.length < 2 || !(s.isHighlighterLine || s.brush == _markerBrush)) return null;
  var r = Rect.fromPoints(s.points.first, s.points.first);
  for (final p in s.points) {
    r = r.expandToInclude(Rect.fromPoints(p, p));
  }
  // (a line over text is long and flat: a circle or a tick is not a mark of words)
  if (r.width < 12 || r.height > 14 && r.height > r.width / 6) return null;
  return r.inflate(s.width / 2);
}

class QuoteReader {
  final NoteRepository repository;
  final QuotePages pages;
  final Future<List<String>?> Function(String path) labels;
  final ScanReader? scan;
  final QuoteStore store;

  QuoteReader(this.repository, {this.pages = readPdfQuoteWords, this.labels = readPageLabels, this.scan}) : store = QuoteStore(repository.settings);

  final _words = <String, Map<int, PdfPageWords?>>{};
  final _labels = <String, List<String>?>{};
  final _scans = <String, String>{};

  /// The quotes of the notes [noteIds], in their order. [open] is what is on the note being edited, which may be newer than what is
  /// kept (and is the only way a locked note is read).
  Future<List<Quote>> of(Iterable<String> noteIds, {NoteData? open}) async => [for (final id in noteIds) ...await _ofNote(id, open: open?.id == id ? open : null)];

  Future<List<Quote>> _ofNote(String id, {NoteData? open}) async {
    var note = open;
    if (note == null) {
      final live = await repository.database.query('notes', columns: ['id'], where: 'id = ? AND lock_mode = 0 AND deleted_at IS NULL', whereArgs: [id]);
      if (live.isEmpty) return const [];
      note = await repository.loadNote(id);
    }
    if (note == null || note.pdfPath == null) return const [];
    final marks = marksOf(note);
    if (marks.isEmpty) return const [];

    // which page of which file each page of the note is
    final table = note.pdfs;
    ({String path, String key, String name, int page})? fileOf(int page) {
      if (note!.nativePages.contains(page)) return null;
      if (table == null) return (path: note.pdfPath!, key: note.pdfSha256 ?? id, name: note.pdfName ?? '', page: page);
      if (page >= table.layout.length || table.layout[page].isBlank) return null;
      final ref = table.layout[page], f = table.files[ref.file];
      return (path: f.path, key: f.sha256, name: f.name, page: ref.page);
    }

    // the words of the marked pages and the ones after them, in page units, under the note's page numbers
    final wanted = <int>{for (final m in marks) ...[m.page, m.page + 1]};
    final words = <int, PdfPageWords>{};
    final byFile = <String, Map<int, int>>{}; // path -> page of the file -> page of the note
    for (final page in wanted) {
      if (fileOf(page) case final f?) (byFile[f.path] ??= {})[f.page] = page;
    }
    for (final entry in byFile.entries) {
      final key = fileOf(entry.value.values.first)!.key;
      final kept = _words[key] ??= {};
      final missing = {for (final p in entry.value.keys) if (!kept.containsKey(p)) p};
      if (missing.isNotEmpty) {
        final read = await pages(entry.key, missing);
        for (final p in missing) {
          kept[p] = read[p];
        }
      }
      for (final e in entry.value.entries) {
        if (kept[e.key] case final w?) words[e.value] = _inPageUnits(w);
      }
      if (!_labels.containsKey(key)) _labels[key] = await labels(entry.key);
    }

    final since = await PageMoveStore.stampIn(repository.database, id, DateTime.now().millisecondsSinceEpoch);
    final out = <Quote>[];
    for (final passage in passagesOf([for (final m in marks) if (fileOf(m.page) != null) m], words)) {
      final first = passage.marks.first;
      final file = fileOf(first.page)!;
      final r = first.rect;
      final ids = [for (final m in passage.marks) m.id];
      // (what a scan was read as is of this file only)
      final scanned = '${file.key}:${first.id}';
      var text = passage.text;
      if (text.isEmpty) {
        // (a pen line over no words of a page that has words is drawing, not a quote)
        if ((words[first.page]?.lines.isNotEmpty ?? false) && !(note.highlights[first.page]?.any((h) => h.rect == first.rect) ?? false)) continue;
        text = await store.typedText(id, ids) ?? _scans[scanned] ?? '';
        if (text.isEmpty && scan != null) {
          var area = r;
          for (final m in passage.marks) {
            area = area.expandToInclude(m.rect);
          }
          text = joinLines([await scan!(file.path, file.page, area, basePageWidth) ?? '']);
          if (text.isNotEmpty) _scans[scanned] = text;
        }
      }
      out.add(Quote(
          noteId: id, noteTitle: note.title, marks: passage.marks, text: text, pageLabel: printedPage(_labels[file.key], file.page), anchor: first.id, fileKey: file.key, fileName: file.name, since: since, onlyFile: table == null));
    }
    return out;
  }

  static PdfPageWords _inPageUnits(PdfPageWords page) {
    final k = page.pageWidth > 0 ? basePageWidth / page.pageWidth : 1.0;
    return PdfPageWords(
      pageWidth: basePageWidth,
      pageHeight: page.pageHeight * k,
      lines: [
        for (final l in page.lines)
          PdfTextLine(
            xMin: l.xMin * k,
            yMin: l.yMin * k,
            xMax: l.xMax * k,
            yMax: l.yMax * k,
            text: l.text,
            words: [for (final w in l.words) PdfTextWord(xMin: w.xMin * k, yMin: w.yMin * k, xMax: w.xMax * k, yMax: w.yMax * k, text: w.text, startIndex: w.startIndex, endIndex: w.endIndex)],
          ),
      ],
    );
  }
}

/// Reads a marked part of a scanned page with the text reader [ocr]; null when it is not installed or cannot.
ScanReader scanWith(OcrService ocr) => (path, page, area, pageUnits) async {
      if (!ocr.installed) return null;
      try {
        final doc = await openPdfFile(path);
        try {
          if (page >= doc.pages.length) return null;
          // (about 2000 pixels across a page: what the reader reads print well at)
          const across = 2000;
          final k = across / pageUnits;
          final image = await renderPageRegion(await doc.pages[page].ensureLoaded(), across, Rect.fromLTRB(area.left * k, area.top * k, area.right * k, area.bottom * k).inflate(6));
          try {
            final png = await image.toByteData(format: ImageByteFormat.png);
            return png == null ? null : (await ocr.recognize(png.buffer.asUint8List())).text;
          } finally {
            image.dispose();
          }
        } finally {
          await doc.dispose();
        }
      } catch (e) {
        debugPrint('reading a marked part of a scan failed: $e');
        return null;
      }
    };
