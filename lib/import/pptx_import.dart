import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../data/note_repository.dart';
import '../data/pdf_note.dart';
import '../l10n/language.dart';
import 'importer.dart' show ImportReport;
import 'pptx_convert.dart';

/// Makes a PDF note of each PowerPoint file (.pptx) in [files] (a name with its bytes): every slide is a page of the PDF, with its
/// text as real text, so the slides can be written on, selected from and searched like any imported PDF. The speaker notes of the
/// slides go into the note's written document (on a page after the slides, each under the number and title of its slide).
Future<ImportReport> importPptxFiles({
  required List<({String name, Uint8List bytes})> files,
  required NoteRepository repository,
  required PptxFonts fonts,
  String? folderId,
  Directory? pdfDirectory,
  void Function(int done, int total)? onProgress,
}) async {
  final report = ImportReport();
  final temp = await Directory.systemTemp.createTemp('notation_pptx');
  try {
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      try {
        final slides = await pptxToPdf(file.bytes, fonts);
        final stem = p.basenameWithoutExtension(file.name).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        final pdf = File(p.join(temp.path, '$i', '${stem.isEmpty ? 'Slides' : stem}.pdf'));
        await pdf.parent.create(recursive: true);
        await pdf.writeAsBytes(slides.pdf);
        final id = await createNoteFromPdf(repository, pdf.path, folderId: folderId, directory: pdfDirectory);
        report.pdfs++;
        report.firstNoteId ??= id;
        if (slides.hasNotes && slides.notesPage) {
          final note = (await repository.loadNote(id))!;
          // (the last page of the PDF is the page the written document lies on)
          final at = slides.slides;
          note
            ..nativePages = {at}
            ..documentPage = at
            ..documentText = notesDocument(slides);
          await repository.saveNote(note);
        }
        _tell(report, file.name, slides);
      } catch (e) {
        report.failed.add('${file.name}: ${e is FormatException ? tr(e.message) : e}');
      }
      onProgress?.call(i + 1, files.length);
      await Future<void>.delayed(Duration.zero);
    }
  } finally {
    await temp.delete(recursive: true).catchError((Object _) => temp);
  }
  return report;
}

/// The speaker notes as the written document: a heading with the number (and title) of the slide, the notes under it.
String notesDocument(PptxPdf slides) {
  final out = <String>[];
  for (var i = 0; i < slides.notes.length; i++) {
    if (slides.notes[i].isEmpty) continue;
    final title = slides.titles[i].replaceAll(RegExp(r'[\r\n#]+'), ' ').trim();
    out.add('## ${tr('Slide {n}', {'n': i + 1})}${title.isEmpty ? '' : ': $title'}\n\n${slides.notes[i]}');
  }
  return out.join('\n\n');
}

void _tell(ImportReport report, String name, PptxPdf slides) {
  final s = slides.skipped;
  if ((s['chart'] ?? 0) > 0) report.notices.add(tr('"{name}": {n} charts or diagrams cannot be drawn; a grey box with their description stands in their place.', {'name': name, 'n': s['chart']!}));
  if ((s['picture'] ?? 0) > 0) report.notices.add(tr('"{name}": {n} pictures are in a format that cannot be drawn (not PNG or JPEG); a grey box stands in their place.', {'name': name, 'n': s['picture']!}));
  if ((s['shape'] ?? 0) > 0) report.notices.add(tr('"{name}": {n} shapes, videos or objects could not be drawn.', {'name': name, 'n': s['shape']!}));
  if ((s['slides'] ?? 0) > 0) report.notices.add(tr('"{name}": {n} slides could not be read or were too many; they are empty or missing.', {'name': name, 'n': s['slides']!}));
}
