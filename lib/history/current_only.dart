/// What of the things made from a note is still about the note as it is: a copy that is given away without its history takes only
/// this, as the rest says what was erased.
library;

import '../ai/note_knowledge.dart';
import '../automations/note_sorter.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import '../data/note_repository.dart';
import '../ink/ink_clusters.dart';

/// What the AI made of the note as it is now, and what the person wrote or kept of it.
Future<List<NoteAiRow>> currentAi(NoteRepository notes, String noteId) async {
  final hash = NoteSorter.hashOf((await chunksOfNote(notes, noteId)).map((c) => c.text).join('\n'));
  return [for (final row in await notes.ai.of(noteId)) if (row.userMade || row.sourceHash == 0 || row.sourceHash == hash) row];
}

/// The readings of the handwriting that is still there.
Future<InkReadingParts> currentInk(NoteRepository notes, NoteData note) async {
  final blocks = {for (final page in note.strokes.entries) for (final c in clusterStrokes(page.key, page.value)) c.key};
  final strokes = {for (final page in note.strokes.values) for (final s in page) s.id};
  return InkReadingParts(
    texts: [for (final t in await notes.text.inkTexts(note.id)) if (blocks.contains(t.key)) t],
    reads: [for (final r in await notes.text.inkReads(note.id)) if (r.ids.isEmpty ? blocks.contains(r.key) : r.ids.split(',').every(strokes.contains)) r],
  );
}
