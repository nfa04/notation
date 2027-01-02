import '../data/note_repository.dart';
import '../core/data_plot_blocks.dart';
import '../l10n/language.dart';
import '../markdown/markdown_parser.dart' show withoutParagraphFormats;
import '../outline/outline.dart' show headingsOf;
import 'package:notation_content/search/search_query.dart';
import 'citations.dart' show handwritingMark;
import 'document_index.dart';
import 'note_knowledge.dart' show spokenChunks;

/// What is on one page of a note, by where it is written.
class PageText {
  String pdf = '';
  String document = '';
  final List<String> boxes = [];

  /// The lines read from the handwriting (and the formulas in it, in dollar signs), in the order they are on the page.
  final List<String> ink = [];
}

/// The text of a note cut into the passages the assistant and the search by meaning look in: the title (with the name of the PDF), then
/// each page with its PDF text, the written document, its text boxes together and its handwriting together. A line of handwriting or a
/// short text box alone says too little to be found, or to answer with.
///
/// This is not `chunksOfNote`: what is made from a note (summaries, facts) knows by the hash of that one whether the note has changed, so
/// that one stays as it is.
List<DocChunk> passagesOfPages(String title, Map<int, PageText> pages, {String pdfName = ''}) {
  final file = pdfName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '').replaceAll(RegExp(r'[_\-]+'), ' ').trim();
  final named = [title.trim(), if (file.isNotEmpty && file.toLowerCase() != title.trim().toLowerCase()) file].where((t) => t.isNotEmpty).join('\n');
  final out = <DocChunk>[if (named.isNotEmpty) DocChunk(tr('Title'), null, named)];
  for (final page in pages.keys.toList()..sort()) {
    final p = pages[page]!;
    final label = tr('Page {n}', {'n': page + 1});
    out
      ..addAll(chunkText(label, page, p.pdf))
      ..addAll(chunkText(label, page, withoutParagraphFormats(withoutDataPlots(p.document))))
      ..addAll(chunkText(label, page, [for (final b in p.boxes) if (b.trim().isNotEmpty) b.trim()].join('\n\n')))
      ..addAll(_lines(label, page, [for (final l in p.ink) if (l.trim().isNotEmpty) '$handwritingMark${l.trim()}']));
  }
  return out;
}

/// [lines] together, cut between two of them where it gets too long. Shorter than typed passages: the more misread words there are in one,
/// the less the sentence model makes of it (320 found more than 200, 450 or 700, see tool/retrieval_bench).
List<DocChunk> _lines(String label, int page, List<String> lines, {int maxLength = 320}) {
  final out = <DocChunk>[];
  final current = <String>[];
  var length = 0;
  void flush() {
    if (current.isNotEmpty) out.add(DocChunk(label, page, current.join('\n')));
    current.clear();
    length = 0;
  }

  for (final line in lines) {
    if (length > 0 && length + line.length + 1 > maxLength) flush();
    if (line.length > maxLength) {
      out.addAll(chunkText(label, page, line, maxLength: maxLength));
      continue;
    }
    current.add(line);
    length += line.length + 1;
  }
  flush();
  return out;
}

/// The handwriting of note [id] as far as it was read, the formulas among it, in the order it is on the pages; nothing of a locked note.
Future<Map<int, List<String>>> inkLinesOf(NoteRepository notes, String id) async {
  final pieces = <({int page, double top, double left, String text})>[
    for (final t in [...await notes.text.inkTexts(id), ...await notes.text.typedLookTexts(id)])
      if (t.text.trim().isNotEmpty) (page: t.page, top: t.bounds.top, left: t.bounds.left, text: t.text.trim()),
    for (final f in await notes.text.inkFormulas(id)) (page: f.page, top: f.top, left: f.left, text: '\$${f.latex.trim()}\$'),
  ]..sort((a, b) => a.page != b.page ? a.page.compareTo(b.page) : (a.top != b.top ? a.top.compareTo(b.top) : a.left.compareTo(b.left)));
  final out = <int, List<String>>{};
  for (final p in pieces) {
    (out[p.page] ??= []).add(p.text);
  }
  return out;
}

/// The passages of note [id] (see [passagesOfPages]) and of what was said in its recordings; none of a locked note. For a caller that
/// looks at many notes: [sources] is what is known of its text already, [documentPage] where its written document is, and [formulas] and
/// [spoken] say whether there is any handwriting to put in order with formulas, and any recording.
Future<List<DocChunk>> passagesForSearch(NoteRepository notes, String id, {List<SearchSource>? sources, int? documentPage, bool formulas = true, bool spoken = true}) async {
  if (await notes.locks.lockModeOf(id) != 0) return const [];
  final at = documentPage ?? (sources == null ? (await notes.text.documentPages(id: id))[id] : null) ?? 0;
  final pages = <int, PageText>{};
  PageText page(int i) => pages[i] ??= PageText();
  var title = '', pdfName = '';
  for (final s in sources ?? await notes.text.searchSources(noteId: id)) {
    switch (s.place) {
      case SearchPlace.title:
        title = s.text;
      case SearchPlace.pdfName:
        pdfName = s.text;
      case SearchPlace.document:
        page(at).document = s.text;
      case SearchPlace.textBox:
        page(s.page).boxes.add(s.text);
      case SearchPlace.pdfText:
        page(s.page).pdf = s.text;
      case SearchPlace.handwriting:
        if (!formulas) page(s.page).ink.add(s.text);
      default:
        break;
    }
  }
  if (formulas) {
    for (final e in (await inkLinesOf(notes, id)).entries) {
      page(e.key).ink.addAll(e.value);
    }
  }
  return [...passagesOfPages(title, pages, pdfName: pdfName), if (spoken) ...await spokenChunks(notes, id)];
}

/// What the sentence model reads for each of the passages of a note: the passage with the title of the note and the heading it is under,
/// which it often does not say itself. The passages are all of those of the note, in their order; the title is the one that is on no page.
List<String> textsToEmbed(List<({int? page, bool said, String text})> passages) {
  var title = '';
  String? heading, first;
  int? page;
  final out = <String>[];
  for (final p in passages) {
    if (p.page == null && !p.said) {
      title = p.text.split('\n').first.trim();
      out.add(p.text);
      continue;
    }
    var under = '';
    if (!p.said) {
      if (p.page != page) {
        page = p.page;
        heading = null;
        // (a page of handwriting or a slide has its title in its first line)
        final line = p.text.split('\n').first.replaceFirst(handwritingMark, '').trim();
        first = line.length <= 80 && line.length < p.text.trim().length ? line : null;
      } else if (!p.text.startsWith('#')) {
        under = heading ?? first ?? '';
      }
      final own = p.text.contains('#') ? headingsOf(p.text, 0) : const [];
      if (own.isNotEmpty) heading = own.last.title;
    }
    final context = [title, under].where((t) => t.isNotEmpty).join(' > ');
    out.add(context.isEmpty ? p.text : '$context\n${p.text.replaceAll(handwritingMark, '')}');
  }
  return out;
}

/// [text] as the kept vectors are looked up by: a line break elsewhere is no other text.
String vectorKey(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();
