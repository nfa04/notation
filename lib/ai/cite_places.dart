import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../models/free_transform.dart' show boundsOfPoints;
import 'package:notation_content/search/search_query.dart' show InkText;
import 'citations.dart';
import 'document_index.dart' show searchTerms;

/// Where in the notes something that was made rests, for the table `cited_places`: of an answer the passages it cites ([sources]; a
/// source with no note of its own is [noteId]), of any other made text the handwriting of [noteId] it takes its words from. Handwriting is
/// named by its strokes; anything else by its page, or by the note alone. Nothing for a locked note.
Future<List<CitedPlace>> citedPlacesOf(NoteRepository repository, String noteId, String text, {Iterable<CitedSource> sources = const []}) async {
  final rows = <String, List<InkText>>{};
  Future<List<InkText>> inkOf(String note) async => rows[note] ??= await repository.text.inkTexts(note);
  final open = {for (final n in await repository.listNotes()) if (!n.locked) n.id};

  /// The strokes of the block [row] of [note]: those it was corrected with, else those that lie in it.
  Future<String> strokesOf(String note, InkText row) async {
    if (row.ids.isNotEmpty) return row.ids;
    final area = row.bounds.inflate(2);
    final strokes = (await repository.loadNote(note))?.strokes[row.page] ?? const [];
    return ([for (final s in strokes) if (s.points.isNotEmpty && area.contains(boundsOfPoints(s.points).center)) s.id]..sort()).join(',');
  }

  final out = <CitedPlace>{};
  for (final s in sources) {
    final note = s.mark.noteId.isEmpty ? noteId : s.mark.noteId;
    if (!open.contains(note)) continue;
    // (something that was said: the moment of the recording is the place)
    if (s.mark.at case final at?) {
      out.add(CitedPlace(note, anchor: CitedPlace.momentAnchor(s.mark.audioId, at)));
      continue;
    }
    final row = s.handwriting ? citedInk(await inkOf(note), s.mark.page, s.quote) : null;
    out.add(CitedPlace(note, page: row?.page ?? s.mark.page, anchor: row == null ? '' : await strokesOf(note, row)));
  }
  if (sources.isEmpty && open.contains(noteId)) {
    final said = searchTerms(text).toSet();
    for (final row in await inkOf(noteId)) {
      final terms = searchTerms(row.text).toSet();
      final shared = terms.where(said.contains).length;
      if (shared >= 2 && shared * 2 >= terms.length) out.add(CitedPlace(noteId, page: row.page, anchor: await strokesOf(noteId, row)));
    }
    if (out.isEmpty) out.add(CitedPlace(noteId));
  }
  return out.toList();
}
