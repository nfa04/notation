import 'dart:convert';
import 'dart:typed_data';

import '../core/content_text.dart';

import '../data/file_digest.dart';
import '../data/note_data.dart';
import '../data/note_pdfs.dart';
import '../pdf/page_arrangement.dart';
import 'session_hub.dart';
import 'session_types.dart';

/// The PDF of a note, as it goes to someone who joins.
class SharedPdf {
  final String name;
  final String sha256;

  /// How many pages this file has.
  final int pages;
  final Uint8List bytes;

  /// A note with several PDFs: this is the first file, [more] the others (in order), and [layout] says which page of which file each page of the note
  /// is. Null for a note with one PDF.
  final List<SharedPdf> more;
  final List<PdfPageRef>? layout;

  const SharedPdf(this.name, this.sha256, this.pages, this.bytes, {this.more = const [], this.layout});

  bool get isTable => layout != null;

  /// How many pages the note has: those of the PDF, or the pages of the table.
  int get notePages => layout?.length ?? pages;

  /// The files as a table with [paths] (one for each, in order) as where they are kept.
  NotePdfs? table(List<String> paths) {
    final layout = this.layout;
    if (layout == null || paths.length != 1 + more.length) return null;
    final all = [this, ...more];
    return NotePdfs([for (var i = 0; i < all.length; i++) NotePdf(name: all[i].name, path: paths[i], sha256: all[i].sha256, pages: all[i].pages)], layout);
  }
}

/// What a peer says the pages of a note with several PDFs are now, without the files: for a note that has the same files (the same number, with the
/// same number of pages each).
class PdfLayoutChange {
  final List<PdfPageRef> layout;
  final List<int> pages;
  const PdfLayoutChange(this.layout, this.pages);

  Map<String, Object?> toJson() => {'l': [for (final r in layout) [r.file, r.page]], 'n': pages};

  /// The change [json] says, or null when it is not one (it comes from somebody else: the pages must be in their files, none twice).
  static PdfLayoutChange? fromJson(Object? json) {
    if (json is! Map) return null;
    final table = NotePdfs.fromJson({
      'files': [
        if (json['n'] is List)
          for (final n in json['n'] as List) {'name': '', 'path': '', 'sha256': '', 'pages': n},
      ],
      'layout': json['l'],
    });
    if (table == null) return null;
    return PdfLayoutChange(table.layout, [for (final f in table.files) f.pages]);
  }

  /// Whether it fits the files of [table].
  bool fits(NotePdfs table) {
    if (table.files.length != pages.length) return false;
    for (var i = 0; i < pages.length; i++) {
      if (table.files[i].pages != pages[i]) return false;
    }
    return true;
  }
}

/// The PDF of a note as it goes between the devices of a session: put in the welcome, replaced, rearranged (pages), or given another order
/// (several files). Everything that comes from somebody else is checked before it is taken (and passed on).
class PdfTransfer {
  static const int maxTotalPdfBytes = 48 * 1024 * 1024;
  static const int maxMorePdfs = NotePdfs.maxFiles - 1;
  static const int maxLayoutPages = NotePdfs.maxLayoutPages;

  final SessionHub hub;
  PdfTransfer(this.hub);

  /// On the host: gives the PDF of the note to somebody who joins.
  Future<SharedPdf?> Function()? provider;

  /// Called while no screen shows the note, when somebody arranged the pages of its PDF: the file of [note] is to get them.
  Future<void> Function(NoteData note, PageArrangement arrangement)? onHeadlessPages;

  /// Called while no screen shows the note, when somebody put another PDF in its place: [note] is to get it.
  Future<void> Function(NoteData note, SharedPdf pdf)? onHeadlessPdf;

  /// Called while no screen shows the note, when somebody gave its PDFs another order of pages.
  Future<void> Function(NoteData note, PdfLayoutChange change)? onHeadlessLayout;

  /// Called while no screen shows the note, when somebody moved the pages of a notebook: the note [noteId] is to keep where they went.
  Future<void> Function(NoteData note, String id, Object? move)? onHeadlessRenumber;

  /// Tells the others that pages of a notebook went elsewhere here ([move]: by how they are numbered; what is on them goes to them with
  /// the other changes). It is for what each of them keeps by page number, beside the note. An older version passes it by.
  void announceRenumber(String id, Map<String, Object?> move) => _announce({'t': 'renumber', 'id': id, 'a': move});

  /// Takes a change of page numbers somebody else made. False when it is not one, and so not to be passed on.
  Future<bool> takeRenumber(Object? id, Object? move) async {
    if (id is! String || id.isEmpty || id.length > 100 || move is! Map) return false;
    final binding = hub.holder.binding;
    final note = hub.holder.headless;
    try {
      if (binding != null) {
        await binding.onRenumber?.call(id, move);
      } else if (note != null) {
        await onHeadlessRenumber?.call(note, id, move);
      }
    } catch (e) {
      contentLog('[live] the numbers of the pages could not be taken: $e'); // (the others still get them)
    }
    return true;
  }

  /// Tells the others that the pages of the PDF were arranged here (see [PageArrangement]); the same is done to their copy of the file.
  void announcePages(PageArrangement arrangement) => _announce({'t': 'pages', 'a': arrangement.toJson()});

  /// Tells the others that the PDF is this one now (a change of its pages was taken back, which cannot be told as an arrangement:
  /// a page that was deleted is not in their file any more).
  void announcePdf(SharedPdf pdf) => _announce({'t': 'pdf', 'f': json(pdf)});

  /// Tells the others that the pages of the note's several PDFs are in another order (the files are the same: see [PdfLayoutChange]).
  void announceLayout(PdfLayoutChange change) => _announce({'t': 'layout', 'c': change.toJson()});

  void _announce(Map<String, Object?> message) {
    if (hub.state != SessionState.live) return;
    hub.tell(message);
  }

  static Map<String, Object?> json(SharedPdf pdf) => {
        'name': pdf.name,
        'sha': pdf.sha256,
        'pages': pdf.pages,
        'bytes': base64Encode(pdf.bytes),
        if (pdf.layout != null) ...{
          'more': [for (final m in pdf.more) json(m)],
          'layout': [for (final r in pdf.layout!) [r.file, r.page]],
        },
      };

  /// The PDF [p] holds, or null when it is not one (it comes from somebody else: nothing in it can be taken for granted).
  static SharedPdf? from(Object? p, {int maxTotalBytes = maxTotalPdfBytes}) {
    if (p is! Map || maxTotalBytes < 0) return null;
    final layout = p['layout'];
    final more = p['more'];
    if (layout != null) {
      if (layout is! List || layout.length > maxLayoutPages) return null;
      if (more is! List || more.length > maxMorePdfs) return null;
    }
    var remaining = maxTotalBytes;
    final one = _filePdfFrom(p, remaining);
    if (one == null) return null;
    remaining -= one.bytes.length;
    if (layout == null) return one;
    final others = <SharedPdf>[];
    for (final m in more as List) {
      final other = _filePdfFrom(m, remaining);
      if (other == null) return null;
      remaining -= other.bytes.length;
      others.add(other);
    }
    final all = [one, ...others];
    // (the pages must be in their files, none twice)
    final table = NotePdfs.fromJson({
      'files': [for (final f in all) {'name': f.name, 'path': '', 'sha256': '', 'pages': f.pages}],
      'layout': layout,
    });
    if (table == null) return null;
    return SharedPdf(one.name, one.sha256, one.pages, one.bytes, more: others, layout: table.layout);
  }

  static SharedPdf? _filePdfFrom(Object? p, int maxBytes) {
    if (p is! Map || maxBytes < 0) return null;
    final name = p['name'], bytes = p['bytes'], sha = p['sha'], pages = p['pages'];
    if (name is! String || bytes is! String) return null;
    if (pages != null && (pages is! num || !pages.isFinite || pages < 0)) return null;
    final maxBase64Len = ((maxBytes + 2) ~/ 3) * 4;
    if (bytes.length > maxBase64Len) return null;
    try {
      final decoded = base64Decode(bytes);
      if (decoded.length > maxBytes) return null;
      return SharedPdf(name, sha is String ? sha : '', pages is num ? pages.toInt() : 0, decoded);
    } on FormatException {
      return null;
    }
  }

  static bool _looksLikePdf(Uint8List b) => b.length > 8 && b[0] == 0x25 && b[1] == 0x50 && b[2] == 0x44 && b[3] == 0x46; // "%PDF"

  /// Puts the PDF in [json] in the place of this one. False when it is none, and so not to be passed on.
  Future<bool> takePdf(Object? json) async {
    final sent = from(json);
    if (sent == null || !_looksLikePdf(sent.bytes) || sent.more.any((m) => !_looksLikePdf(m.bytes))) return false;
    // (the hash is worked out here: a note file is checked against it when it is read again)
    final pdf = SharedPdf(sent.name, await sha256Of(sent.bytes), sent.pages, sent.bytes,
        more: [for (final m in sent.more) SharedPdf(m.name, await sha256Of(m.bytes), m.pages, m.bytes)], layout: sent.layout);
    final binding = hub.holder.binding;
    final note = hub.holder.headless;
    try {
      if (binding != null) {
        await binding.onPdf?.call(pdf);
      } else if (note != null) {
        await onHeadlessPdf?.call(note, pdf);
      }
    } catch (e) {
      contentLog('[live] the PDF could not be taken: $e'); // (the others still get it)
    }
    return true;
  }

  /// Gives the note the order of pages somebody else gave its PDFs. False when it is not one, and so not to be passed on.
  Future<bool> takeLayout(Object? json) async {
    final change = PdfLayoutChange.fromJson(json);
    if (change == null) return false;
    final binding = hub.holder.binding;
    final note = hub.holder.headless;
    try {
      if (binding != null) {
        await binding.onLayout?.call(change);
      } else if (note != null) {
        await onHeadlessLayout?.call(note, change);
      }
    } catch (e) {
      contentLog('[live] the order of the pages could not be taken: $e'); // (the others still get it)
    }
    return true;
  }

  /// Does what somebody else did to the pages of the PDF to this one. False when it is not an arrangement, and so not to be passed on.
  Future<bool> takePages(Object? json) async {
    final arrangement = PageArrangement.fromJson(json);
    if (arrangement == null) return false;
    final binding = hub.holder.binding;
    final note = hub.holder.headless;
    try {
      if (binding != null) {
        await binding.onPages?.call(arrangement);
      } else if (note != null) {
        await onHeadlessPages?.call(note, arrangement);
      }
    } catch (e) {
      contentLog('[live] the pages could not be arranged: $e'); // (the others still get them)
    }
    return true;
  }
}
