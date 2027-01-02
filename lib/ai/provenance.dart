import 'dart:ui' show Offset;

import '../data/learning_repository.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../editor/origin_spans.dart';
import '../export/export_scene.dart' show documentPageOf;
import 'package:notation_content/models/rich_text.dart';
import 'origin.dart';

/// What extensions and programs over MCP may look at, read only, of a note: its handwriting as read (with the person's corrections), where
/// the assistant's text came from and what was made from its places. Both doors answer through these functions, so that what may be told
/// is decided once. Nothing comes out of a locked note (as with `note.get`), and one is never named. Pages start at 1.

/// Whether note [id] may be looked at: it is there and it is not locked (one the person unlocked for themselves is locked here).
Future<bool> provenanceReadable(NoteRepository notes, String id) async => await notes.noteExists(id) && await notes.locks.lockModeOf(id) == 0;

/// The handwriting of note [noteId] as it is kept (nothing is read now), in reading order: `{page, top, left, text?, latex?, corrected?}`.
/// What the person corrected, or typed over handwriting shown as text, is marked `corrected` and stands in place of what a machine read
/// there. Ask [provenanceReadable] first.
Future<List<Map<String, Object?>>> noteReadings(NoteRepository notes, String noteId, {int? page}) async {
  final repo = notes.text;
  final blocks = await repo.inkTexts(noteId);
  final typed = await repo.typedLookTexts(noteId);
  final fixed = [for (final b in blocks) if (b.corrected) b, ...typed];
  bool overFixed(int at, double top, double left) => fixed.any((b) => b.page == at && b.bounds.inflate(1).contains(Offset(left, top)));
  final keys = {for (final b in blocks) b.key};
  final out = <({int page, double top, double left, Map<String, Object?> said})>[];
  void add(int at, double top, double left, Map<String, Object?> said) {
    if (page == null || at + 1 == page) out.add((page: at, top: top, left: left, said: {'page': at + 1, 'top': top, 'left': left, ...said}));
  }

  for (final b in blocks) {
    if (b.text.trim().isNotEmpty) add(b.page, b.bounds.top, b.bounds.left, {'text': b.text, if (b.corrected) 'corrected': true});
  }
  for (final b in typed) {
    add(b.page, b.bounds.top, b.bounds.left, {'text': b.text, 'corrected': true});
  }
  for (final f in await repo.inkFormulas(noteId)) {
    if (!overFixed(f.page, f.top, f.left)) add(f.page, f.top, f.left, {'latex': f.latex});
  }
  // (what was converted besides the blocks: a selection; a block's own conversion is told above)
  for (final r in await repo.inkReads(noteId)) {
    final at = r.place, text = r.text;
    if (at == null || text == null || text.isEmpty || keys.contains(r.key) || overFixed(at.page, at.top, at.left)) continue;
    add(at.page, at.top, at.left, {'text': text});
  }
  out.sort((a, b) => a.page != b.page ? a.page - b.page : (a.top != b.top ? a.top.compareTo(b.top) : a.left.compareTo(b.left)));
  return [for (final e in out) e.said];
}

/// The stretches of the written document and of the text boxes of note [noteId] that the assistant or a program made, as the note is
/// kept: `{in: 'document'|'textBox', page, id?, text, from?, at?, model?, sources: [{n, noteId, title, page?, recording?, ms?, handwriting?}]}`.
/// A source that may not be named (a locked note, a note somebody else shared, one that is gone) is only `{n, named: false}`. Ask
/// [provenanceReadable] first.
Future<List<Map<String, Object?>>> noteOrigins(NoteRepository notes, String noteId) async {
  final note = await notes.loadNote(noteId);
  if (note == null) return const [];
  try {
    final records = {
      for (final record in (await notes.ai.of(noteId, kind: NoteAiRow.originKind)).map(OriginRecord.fromRow).nonNulls) record.id: record,
    };
    final names = await originNames(notes);
    final own = (await notes.noteInfo(noteId))?.title ?? '';
    Map<String, Object?> source(OriginSource s) {
      final of = s.note == null ? null : (s.note!.isEmpty ? noteId : s.note!);
      final title = of == null ? null : (of == noteId ? own : names[of]);
      if (title == null) return {'n': s.n, 'named': false};
      final place = CitedPlace(of!, page: s.page, anchor: s.anchor), said = place.moment;
      return {
        'n': s.n,
        'noteId': of,
        'title': title,
        if (s.page != null) 'page': s.page! + 1,
        if (said != null) ...{'recording': said.audioId, 'ms': said.ms},
        if (place.strokeIds.isNotEmpty) 'handwriting': true,
      };
    }

    List<Map<String, Object?>> runs(String text, List<TextSpanAttribute> spans, Map<String, Object?> where) => [
          for (final run in originRuns(text, spans))
            {
              ...where,
              'text': plainCitations(text.substring(run.start, run.end)),
              'from': ?records[run.id]?.from,
              'at': ?records[run.id]?.at.toIso8601String(),
              if (records[run.id]?.model case final model? when model.isNotEmpty) 'model': model,
              'sources': [for (final s in records[run.id]?.sources ?? const <OriginSource>[]) source(s)],
            },
        ];

    final blank = note.pdfPath == null;
    final documentPage = documentPageOf(isBlank: blank, infinite: blank && note.pageFormat.isInfinite, nativePages: note.nativePages, pageCount: note.pdfPageCount ?? 0, kept: note.documentPage);
    return [
      ...runs(note.documentText, note.documentSpans, {'in': 'document', 'page': (documentPage ?? 0) + 1}),
      for (final p in note.textBoxes.keys.toList()..sort())
        for (final b in note.textBoxes[p]!) ...runs(b.text, b.attributes, {'in': 'textBox', 'page': p + 1, 'id': b.id}),
    ];
  } finally {
    for (final boxes in note.textBoxes.values) {
      for (final b in boxes) {
        b.dispose();
      }
    }
  }
}

/// What was made (an answer, a summary, a flashcard, a quiz question, ...) that rests on places of note [noteId], one entry for each place of each:
/// `{kind: 'ai'|'card'|'quiz'|'course', keptWith?, page?, handwriting?, recording?, ms?}`. What is kept with a locked note, or one in the
/// trash, is left out, and so is what is gone. It holds no words of what was made. Ask [provenanceReadable] first.
Future<List<Map<String, Object?>>> noteCitedPlaces(NoteRepository notes, String noteId) async {
  final db = notes.database;
  final open = {for (final n in await notes.listNotes()) if (!n.locked) n.id, noteId};
  Future<bool> hidden(String id) async => !open.contains(id) && (await db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [id])).isNotEmpty;
  final out = <Map<String, Object?>>[];
  for (final row in await notes.cited.citing(noteId)) {
    String? owner;
    switch (row.madeKind) {
      case 'ai':
        // (the id of such an item begins with the note it is kept with)
        final parts = row.madeId.split('/');
        if (parts.length < 3 || !open.contains(parts[0])) continue;
        final item = await notes.ai.get(parts[0], parts[1], parts.sublist(2).join('/'));
        if (item == null) continue;
        // (the record of a stretch of text counts while the text is there)
        if (item.kind == NoteAiRow.originKind &&
            (await db.rawQuery('SELECT 1 FROM notes WHERE id = ? AND instr(document_spans, ?) > 0 UNION ALL SELECT 1 FROM text_boxes WHERE note_id = ? AND instr(spans, ?) > 0 LIMIT 1', [parts[0], item.key, parts[0], item.key])).isEmpty) {
          continue;
        }
        owner = parts[0];
      case 'card':
        final card = await db.query('review_cards', columns: ['source'], where: 'id = ?', whereArgs: [row.madeId]);
        if (card.isEmpty) continue;
        final source = card.single['source'] as String;
        if (await hidden(source)) continue;
        if (open.contains(source)) owner = source;
      case 'quiz' || 'course':
        final item = await db.query('learning_items', columns: ['grp'], where: 'id = ? AND removed = 0', whereArgs: [row.madeId]);
        if (item.isEmpty) continue;
        final grp = item.single['grp'] as String;
        final of = grp.startsWith(LearningRepository.noteMadePrefix) ? grp.substring(LearningRepository.noteMadePrefix.length) : (grp.startsWith('q:') ? grp.substring(2) : '');
        if (await hidden(of)) continue;
        if (open.contains(of)) owner = of;
      default:
        continue;
    }
    final place = row.place, said = place.moment;
    out.add({
      'kind': row.madeKind,
      'keptWith': ?owner,
      if (place.page != null) 'page': place.page! + 1,
      if (place.strokeIds.isNotEmpty) 'handwriting': true,
      if (said != null) ...{'recording': said.audioId, 'ms': said.ms},
    });
  }
  return out;
}
