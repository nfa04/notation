import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../l10n/language.dart' show tr;
import '../markdown/note_embeds.dart';
import '../models/ink_link.dart';

/// Where another note refers to a note.
class Backlink {
  final String noteId;
  final String title;

  /// The page (zero-based) with the reference; null when it is in the written document, which is not on a page.
  final int? page;

  /// A few words around the reference.
  final String snippet;

  /// The reference is a link; false: the title of the note is only written there, without a link ("unlinked mention").
  final bool linked;

  const Backlink({required this.noteId, required this.title, required this.page, required this.snippet, required this.linked});
}

/// A link to a note as the editor writes it (see `noteLink`): `[label](note:id)`, or to a place in it, `[label](note:id#^block)`.
RegExp noteLinkPattern(String id) => RegExp(r'\[([^\]]*)\]\(note:' + RegExp.escape(id) + r'(?:#[^)\s]*)?\)');

/// `[[Title]]`, `[[Title#Heading]]`, `[[Title#^id]]` and the embeds `![[...]]` of the note [id] with the title [title] (or `note:<id>`).
RegExp wikiLinkPattern(String id, String title) {
  final names = [RegExp.escape('note:$id'), if (title.trim().isNotEmpty) RegExp.escape(title.trim())].join('|');
  return RegExp(r'!?\[\[\s*(?:' + names + r')\s*(?:[#|][^\]\n]*)?\]\]', caseSensitive: false);
}

/// The ids of the notes [text] links to.
Set<String> linkedNoteIds(String text) => {for (final m in RegExp(r'\]\(note:([^)\s#]+)(?:#[^)\s]*)?\)').allMatches(text)) m.group(1)!};

/// A few words around the first place in [text] that [match] finds, with links shown as their label.
String snippetAround(String text, Match match, {int radius = 48}) {
  final plain = text.replaceAllMapped(RegExp(r'\[([^\]]*)\]\(note:[^)\s]+\)'), (m) => m.group(1)!);
  // the match moved because links before it got shorter: find it again by its label or text
  final needle = match.groupCount >= 1 && match.group(1) != null ? match.group(1)! : match.group(0)!;
  var at = plain.indexOf(needle);
  if (at < 0) at = 0;
  final start = (at - radius).clamp(0, plain.length), end = (at + needle.length + radius).clamp(0, plain.length);
  final cut = plain.substring(start, end).replaceAll(RegExp(r'\s+'), ' ').trim();
  return '${start > 0 ? '… ' : ''}$cut${end < plain.length ? ' …' : ''}';
}

/// Finds which notes refer to a note: the links written into their text boxes and written documents (the `@` mentions), and
/// the notes that only say its title. Notes in the trash and locked notes are left out (their text is not read).
class LinkRepository {
  final Database _db;

  LinkRepository(this._db);

  static String _escape(String s) => s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  /// The places that link to [noteId], the note most recently changed first.
  Future<List<Backlink>> linksTo(String noteId) async {
    final pattern = noteLinkPattern(noteId);
    final like = '%](note:${_escape(noteId)})%', likeAt = '%](note:${_escape(noteId)}#%';
    final titleRows = await _db.query('notes', columns: ['title'], where: 'id = ?', whereArgs: [noteId]);
    final title = titleRows.isEmpty ? '' : titleRows.single['title'] as String;
    final wiki = wikiLinkPattern(noteId, title);
    final out = <Backlink>[];
    final boxes = await _db.rawQuery('''
      SELECT t.note_id AS id, n.title AS title, t.page_index AS page, t.text AS text
      FROM text_boxes t JOIN notes n ON n.id = t.note_id
      WHERE (t.text LIKE ? ESCAPE '\\' OR t.text LIKE ? ESCAPE '\\') AND n.deleted_at IS NULL AND n.lock_mode = 0 AND t.note_id != ?
      ORDER BY n.updated_at DESC, t.page_index, t.seq
    ''', [like, likeAt, noteId]);
    for (final r in boxes) {
      final m = pattern.firstMatch(r['text'] as String);
      if (m == null) continue;
      out.add(Backlink(noteId: r['id'] as String, title: r['title'] as String, page: r['page'] as int, snippet: snippetAround(r['text'] as String, m), linked: true));
    }
    final docs = await _db.rawQuery('''
      SELECT id, title, document_text AS text FROM notes
      WHERE (document_text LIKE ? ESCAPE '\\' OR document_text LIKE ? ESCAPE '\\' OR (document_text LIKE '%[[%' AND (document_text LIKE ? ESCAPE '\\' OR document_text LIKE ? ESCAPE '\\')))
        AND deleted_at IS NULL AND lock_mode = 0 AND id != ?
      ORDER BY updated_at DESC
    ''', [like, likeAt, '%[[note:${_escape(noteId)}%', '%[[%${_escape(title.trim())}%', noteId]);
    for (final r in docs) {
      // (an embed `![[Note]]` or a link `[[Note#^id]]` of the written document is a link too)
      final m = pattern.firstMatch(r['text'] as String) ?? wiki.firstMatch(r['text'] as String);
      if (m == null) continue;
      out.add(Backlink(noteId: r['id'] as String, title: r['title'] as String, page: null, snippet: snippetAround(r['text'] as String, m), linked: true));
    }
    // handwriting that was made a link to the note (see `ink_link.dart`): one place for each page
    final inkRows = await _db.rawQuery('''
      SELECT s.note_id AS id, n.title AS title, s.page_index AS page, s.ink_link AS link
      FROM strokes s JOIN notes n ON n.id = s.note_id
      WHERE s.ink_link LIKE ? ESCAPE '\\' AND n.deleted_at IS NULL AND n.lock_mode = 0 AND s.note_id != ?
      ORDER BY n.updated_at DESC, s.page_index, s.id
    ''', ['%"n":"${_escape(noteId)}"%', noteId]);
    final seen = <String>{};
    for (final r in inkRows) {
      final link = InkLink.decode(r['link'] as String?);
      if (link == null || link.kind != InkLinkKind.note || link.noteId != noteId || !seen.add('${r['id']}/${r['page']}')) continue;
      out.add(Backlink(noteId: r['id'] as String, title: r['title'] as String, page: r['page'] as int, snippet: tr('Handwriting that links here'), linked: true));
    }
    return out;
  }

  /// Places that write the title of [noteId] without linking to it. Titles that are too short or are the default are not looked for.
  Future<List<Backlink>> mentionsOf(String noteId, String title) async {
    final name = title.trim();
    if (name.length < 4 || name == 'Untitled Note') return const [];
    final pattern = RegExp(RegExp.escape(name), caseSensitive: false);
    final like = '%${_escape(name)}%';
    final already = {for (final b in await linksTo(noteId)) b.noteId};
    final out = <Backlink>[];
    bool plainMention(String text) => pattern.allMatches(text).any((m) {
          // inside a link of any note it is only the label
          final before = text.lastIndexOf('[', m.start), close = text.lastIndexOf(']', m.start);
          return before <= close;
        });
    final boxes = await _db.rawQuery('''
      SELECT t.note_id AS id, n.title AS title, t.page_index AS page, t.text AS text
      FROM text_boxes t JOIN notes n ON n.id = t.note_id
      WHERE t.text LIKE ? ESCAPE '\\' AND n.deleted_at IS NULL AND n.lock_mode = 0 AND t.note_id != ?
      ORDER BY n.updated_at DESC, t.page_index, t.seq
    ''', [like, noteId]);
    final docs = await _db.rawQuery('''
      SELECT id, title, NULL AS page, document_text AS text FROM notes
      WHERE document_text LIKE ? ESCAPE '\\' AND deleted_at IS NULL AND lock_mode = 0 AND id != ?
      ORDER BY updated_at DESC
    ''', [like, noteId]);
    final seen = <String>{};
    for (final r in [...boxes, ...docs]) {
      final id = r['id'] as String, text = r['text'] as String;
      if (already.contains(id) || !plainMention(text) || !seen.add('$id/${r['page']}')) continue;
      final m = pattern.firstMatch(text)!;
      out.add(Backlink(noteId: id, title: r['title'] as String, page: r['page'] as int?, snippet: snippetAround(text, m), linked: false));
    }
    return out;
  }

  /// The note an embed or a `[[link]]` points at: [target] is its title (without case; the one changed last when several have it) or
  /// `note:<id>`. Null when there is none, it is in the trash or it is locked (its text is not read).
  Future<EmbedNote?> embedTarget(String target) async {
    final wanted = target.trim();
    if (wanted.isEmpty) return null;
    final byId = wanted.startsWith('note:');
    final rows = await _db.rawQuery(
      'SELECT id, title, document_text, updated_at FROM notes WHERE ${byId ? 'id = ?' : 'LOWER(title) = LOWER(?)'} AND deleted_at IS NULL AND lock_mode = 0 ORDER BY updated_at DESC LIMIT 1',
      [byId ? wanted.substring(5) : wanted],
    );
    if (rows.isEmpty) return null;
    final r = rows.single;
    return EmbedNote(id: r['id'] as String, title: r['title'] as String, text: r['document_text'] as String, updatedAt: DateTime.fromMillisecondsSinceEpoch((r['updated_at'] as num).toInt()));
  }
}
