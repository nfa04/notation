import 'package:flutter/foundation.dart' show debugPrint;

import '../core/profile_keys.dart';
import '../core/text_source.dart';
import 'package:notation_content/models/authorship.dart' show Author;
import 'package:notation_content/data/note_data.dart';
import 'note_repository.dart';

export '../core/text_source.dart';

/// Where the text of a note is from, from what is recorded of it: its PDF, the shares it is in, the people who wrote in it, the
/// line that names a web page, and the marks of [markTextSource]. A mark is a record of origin (see [NoteAiRow.originKind]) that no
/// text refers to: it goes with the note (its file, the sync, its lock) and versions that do not know it show nothing for it.
/// A note with none of all this counts as written here, also one from before the marks were made.
class TextSources {
  final Future<Set<TextSource>> Function(String noteId) of;
  final Future<void> Function(String noteId, TextSource source) mark;

  const TextSources({required this.of, required this.mark});

  factory TextSources.over(NoteRepository notes) => TextSources(of: (id) => textSourcesOf(notes, id), mark: (id, source) => markTextSource(notes, id, source));
}

/// The keys of the marks begin with this.
const foreignMarkPrefix = 'foreign:';

/// The time every mark carries. A mark counts in the comparison of two note files (see `noteContentDigest`), so the same mark made on two
/// devices has to be the same bytes.
final _markTime = DateTime.fromMillisecondsSinceEpoch(0);

/// A line that names the page a text was saved from ("Source: <https://...>", in the language it was saved in).
final _sourceLine = RegExp(r'^[^\n<]{1,30}: <https?://[^>\s]+>', multiLine: true);

/// Records that note [noteId] has text from [source]. Never fails: what brought the text in goes on either way.
Future<void> markTextSource(NoteRepository notes, String noteId, TextSource source) async {
  try {
    final key = '$foreignMarkPrefix${source.name}';
    if (!await notes.locks.isReadable(noteId) || await notes.ai.get(noteId, NoteAiRow.originKind, key) != null) return;
    await notes.ai.put(NoteAiRow(noteId: noteId, kind: NoteAiRow.originKind, key: key, content: '{"v":1,"from":"foreign"}', createdAt: _markTime));
  } catch (e) {
    debugPrint('the source of the text of a note could not be recorded: $e');
  }
}

/// What the text of note [noteId] is from besides the person's own writing; empty when there is no such note.
Future<Set<TextSource>> textSourcesOf(NoteRepository notes, String noteId) async {
  try {
    final db = notes.database;
    final rows = await db.rawQuery('SELECT pdf_path, pdf_files, substr(document_text, 1, 600) AS start FROM notes WHERE id = ?', [noteId]);
    if (rows.isEmpty) return {};
    final note = rows.single;
    final found = <TextSource>{
      if (note['pdf_path'] != null || note['pdf_files'] != null) TextSource.imported,
      if (_sourceLine.hasMatch(note['start'] as String? ?? '')) TextSource.web,
    };
    if ((await db.query('native_share_items', columns: ['id'], where: "kind = 'note' AND id = ?", whereArgs: [noteId], limit: 1)).isNotEmpty) found.add(TextSource.shared);
    if (await _writtenByOthers(notes, noteId)) found.add(TextSource.shared);
    for (final r in await db.query('note_ai', columns: ['key', 'content'], where: 'note_id = ? AND kind = ?', whereArgs: [noteId, NoteAiRow.originKind])) {
      final key = r['key'] as String;
      if (key.startsWith(foreignMarkPrefix)) {
        found.add(TextSource.values.asNameMap()[key.substring(foreignMarkPrefix.length)] ?? TextSource.unknown);
      } else if ((r['content'] as String).contains('"from":"mcp"')) {
        found.add(TextSource.unknown);
      }
    }
    return found;
  } catch (e) {
    debugPrint('the source of the text of a note could not be looked up: $e');
    return {TextSource.unknown};
  }
}

/// Whether something on the pages of note [noteId] is by somebody else: by an id that is not this profile's, now or before, or, where
/// there is no id, by another name. A name alone never makes an id the person's own, as anybody chooses the name they go by.
Future<bool> _writtenByOthers(NoteRepository notes, String noteId) async {
  final authors = await notes.database.rawQuery(
      'SELECT author FROM text_boxes WHERE note_id = ? AND author IS NOT NULL UNION SELECT author FROM strokes WHERE note_id = ? AND author IS NOT NULL UNION SELECT author FROM images WHERE note_id = ? AND author IS NOT NULL',
      [noteId, noteId, noteId]);
  if (authors.isEmpty) return false;
  final ids = {await notes.settings.get(ProfileKeys.id), ...?(await notes.settings.get(ProfileKeys.formerIds))?.split(',')};
  final name = (await notes.settings.get(ProfileKeys.name))?.trim() ?? '';
  return authors.any((r) {
    final a = Author.parse(r['author'] as String);
    if (a == null) return false;
    final id = a.id;
    if (id != null) return !ids.contains(id);
    final theirs = a.name.trim();
    return theirs.isNotEmpty && theirs != name;
  });
}
