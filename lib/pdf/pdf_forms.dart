import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:pdf_overlay/pdf_overlay.dart';

import 'package:notation_content/data/note_pdfs.dart';
import 'package:notation_content/util/apart.dart';

/// The key a field's value is kept under in a note: its full name in the first file, the file's place in the note's table and the name
/// in any other. The name of a field is only its own in its file (two files of a note may both have a field "name"). The file's place
/// and not its checksum: editing a PDF's text makes a new file, and the values filled in stay with the fields.
String formKey(int file, String fieldName) => file == 0 ? fieldName : '$file:$fieldName';

/// The fields of the PDF at [path] (empty for a file without a form, one that cannot be read, or on the web, where files are not read
/// this way).
Future<List<PdfFormField>> readPdfForms(String path) async {
  if (kIsWeb) return const [];
  try {
    return await runApart(() => _readForms(path));
  } catch (e) {
    debugPrint('the form of the PDF could not be read: $e');
    return const [];
  }
}

List<PdfFormField> _readForms(String path) {
  try {
    return readFormFields(Uint8List.fromList(File(path).readAsBytesSync()));
  } on UnsupportedPdfException {
    return const [];
  }
}

/// A field with the places it has on one page of the note.
class PageField {
  /// The key its value is kept under in the note.
  final String key;
  final PdfFormField field;

  /// Where it is on this page, in PDF points from the top left (a field in two places has two).
  final List<({Rect rect, String? onValue})> places;

  const PageField(this.key, this.field, this.places);

  /// What the file has for it, in the form values of a note are kept in: a checkbox or radio group that has none is `Off`.
  List<String> get fileValue => switch (field.kind) {
        PdfFormKind.checkbox || PdfFormKind.radio => [field.value.isEmpty ? 'Off' : field.value.first],
        _ => field.value,
      };
}

/// The fields on one page of the note, read apart from its picture and words (see PageJobKind.forms).
class PdfPageForms {
  final double pageWidth;
  final double pageHeight;
  final List<PageField> fields;

  const PdfPageForms({required this.pageWidth, required this.pageHeight, required this.fields});

  static const none = PdfPageForms(pageWidth: 1, pageHeight: 1, fields: []);

  bool get isEmpty => fields.isEmpty;
}

/// Where the form fields of a note's PDFs come from: reads each file's form once and tells which fields are on which page of the note.
class PdfFormSource {
  /// The paths of the files of the note, in the order of its table (a note with one PDF has one).
  final List<String> files;

  /// The table of a note with several PDFs; null: one file, its pages as they are.
  final List<PdfPageRef>? layout;

  PdfFormSource({required this.files, this.layout});

  final Map<int, Future<List<PdfFormField>>> _read = {};

  /// The source of a note's files: the [table] of a note with several PDFs, else the one file at [path]; none for a note without a PDF.
  factory PdfFormSource.forNote({NotePdfs? table, String? path}) {
    if (table != null) return PdfFormSource(files: [for (final f in table.files) f.path], layout: table.layout);
    if (path != null) return PdfFormSource(files: [path]);
    return empty;
  }

  /// A source with no form to read (a note without a PDF, or on the web).
  static final PdfFormSource empty = PdfFormSource(files: const []);

  Future<List<PdfFormField>> _fieldsOf(int file) => _read.putIfAbsent(file, () => file >= 0 && file < files.length ? readPdfForms(files[file]) : Future.value(const []));

  /// The fields on page [index] of the note, whose picture is [width] by [height] points.
  Future<PdfPageForms> page(int index, double width, double height) async {
    int file;
    int filePage;
    final table = layout;
    if (table == null) {
      file = 0;
      filePage = index;
    } else {
      if (index < 0 || index >= table.length || table[index].isBlank) return PdfPageForms.none;
      file = table[index].file;
      filePage = table[index].page;
    }
    final out = <PageField>[];
    for (final f in await _fieldsOf(file)) {
      final places = <({Rect rect, String? onValue})>[
        for (final w in f.widgets)
          if (w.page == filePage) (rect: Rect.fromLTRB(w.rect[0], w.rect[1], w.rect[2], w.rect[3]), onValue: w.onValue),
      ];
      if (places.isEmpty) continue;
      out.add(PageField(formKey(file, f.name), f, places));
    }
    return PdfPageForms(pageWidth: width, pageHeight: height, fields: out);
  }

  /// Every field of the note's files with the key its value is kept under, and the file it is in (what an export needs).
  Future<List<({String key, int file, PdfFormField field})>> all() async {
    final out = <({String key, int file, PdfFormField field})>[];
    for (var i = 0; i < files.length; i++) {
      for (final f in await _fieldsOf(i)) {
        out.add((key: formKey(i, f.name), file: i, field: f));
      }
    }
    return out;
  }

  /// Reads the files again (a file was changed).
  void forget() => _read.clear();
}

/// The text a value of a field of [kind] shows in a box, from the values a note has (else the file's).
String shownText(List<String> value, PdfFormField field) {
  if (value.isEmpty) return '';
  if (field.kind != PdfFormKind.choice) return value.first;
  String label(String v) => field.options.where((o) => o.value == v).map((o) => o.label).firstOrNull ?? v;
  return value.map(label).join(', ');
}
