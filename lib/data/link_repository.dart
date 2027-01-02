import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../l10n/language.dart' show tr;
import '../markdown/note_embeds.dart';
import 'package:notation_content/models/ink_link.dart';
import 'note_text_repository.dart';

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

  static final RegExp _anyNoteLink = RegExp(r'\[([^\]]*)\]\(note:([^)\s#]+)(?:#[^)\s]*)?\)');
  static final RegExp _anyWikiLink = RegExp(r'!?\[\[(?:[^\]\n]+)\]\]');

  static Future<bool> _hasLinksTable(DatabaseExecutor db) async {
    final rows = await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'note_links'");
    return rows.isNotEmpty;
  }

  /// Removes every materialized link row originating from [noteId] inside [txn].
  static Future<void> deleteNoteLinks(DatabaseExecutor txn, String noteId) async {
    if (!await _hasLinksTable(txn)) return;
    await txn.delete('note_links', where: 'source_id = ?', whereArgs: [noteId]);
  }

  /// Rebuilds materialized `note_links` rows originating from [noteId] inside [txn]; removes them if missing, trashed, or locked.
  static Future<void> reindexNoteLinks(DatabaseExecutor txn, String noteId) async {
    if (!await _hasLinksTable(txn)) return;
    await txn.delete('note_links', where: 'source_id = ?', whereArgs: [noteId]);
    final notes = await txn.query(
      'notes',
      columns: ['document_text'],
      where: 'id = ? AND deleted_at IS NULL AND lock_mode = 0',
      whereArgs: [noteId],
    );
    if (notes.isEmpty) return;
    final doc = notes.single['document_text'] as String;
    final batch = txn.batch();
    var any = false;
    void add({String? targetId, String? targetTitle, int? page, required String kind, required String snippet}) {
      any = true;
      batch.insert('note_links', {
        'source_id': noteId,
        'target_id': targetId,
        'target_title': targetTitle,
        'page': page,
        'kind': kind,
        'snippet': snippet,
      });
    }

    for (final b in await txn.query('text_boxes', columns: ['page_index', 'text'], where: 'note_id = ?', whereArgs: [noteId], orderBy: 'page_index, seq')) {
      final text = b['text'] as String;
      if (text.isEmpty) continue;
      final page = b['page_index'] as int;
      final seenTargets = <String>{};
      for (final m in _anyNoteLink.allMatches(text)) {
        final targetId = m.group(2)!;
        if (!seenTargets.add(targetId)) continue;
        add(targetId: targetId, page: page, kind: 'md', snippet: snippetAround(text, m));
      }
    }

    if (doc.isNotEmpty) {
      final seenDocMd = <String>{};
      for (final m in _anyNoteLink.allMatches(doc)) {
        final targetId = m.group(2)!;
        if (!seenDocMd.add(targetId)) continue;
        add(targetId: targetId, page: null, kind: 'md', snippet: snippetAround(doc, m));
      }
      if (doc.contains('[[')) {
        final seenDocWiki = <String>{};
        for (final m in _anyWikiLink.allMatches(doc)) {
          final raw = m.group(0)!;
          final inside = raw.substring(raw.startsWith('!') ? 3 : 2, raw.length - 2);
          final ref = EmbedRef.parse(inside);
          if (ref == null) continue;
          final byId = ref.target.length > 5 && ref.target.substring(0, 5).toLowerCase() == 'note:';
          final targetId = byId ? ref.target.substring(5) : null;
          final targetTitle = byId ? null : ref.target.toLowerCase();
          final key = targetId != null ? 'id:$targetId' : 'title:$targetTitle';
          if (!seenDocWiki.add(key)) continue;
          add(targetId: targetId, targetTitle: targetTitle, page: null, kind: 'wiki', snippet: snippetAround(doc, m));
        }
      }
    }

    final seenInk = <String>{};
    for (final r in await txn.query('strokes', columns: ['page_index', 'ink_link'], where: 'note_id = ? AND ink_link IS NOT NULL', whereArgs: [noteId], orderBy: 'page_index, id')) {
      final link = InkLink.decode(r['ink_link'] as String?);
      if (link == null || link.kind != InkLinkKind.note || link.noteId == null || link.noteId!.isEmpty) continue;
      final page = r['page_index'] as int;
      if (!seenInk.add('${link.noteId}/$page')) continue;
      add(targetId: link.noteId, page: page, kind: 'ink', snippet: '');
    }

    if (any) await batch.commit(noResult: true);
  }

  /// One-time lazy backfill of `note_links` for existing live, unlocked notes.
  Future<void> ensureLinksPopulated() async {
    if (!await _hasLinksTable(_db)) return;
    try {
      final flag = await _db.query('settings', columns: ['value'], where: 'key = ?', whereArgs: ['links_indexed']);
      if (flag.isNotEmpty && flag.single['value'] == '1') return;
      await _db.transaction((txn) async {
        final again = await txn.query('settings', columns: ['value'], where: 'key = ?', whereArgs: ['links_indexed']);
        if (again.isNotEmpty && again.single['value'] == '1') return;
        final live = await txn.query('notes', columns: ['id'], where: 'deleted_at IS NULL AND lock_mode = 0');
        if (live.isEmpty) return;
        final existing = await txn.rawQuery('SELECT 1 FROM note_links LIMIT 1');
        if (existing.isEmpty) {
          for (final r in live) {
            await reindexNoteLinks(txn, r['id'] as String);
          }
        } else {
          for (final r in live) {
            final id = r['id'] as String;
            final has = await txn.rawQuery('SELECT 1 FROM note_links WHERE source_id = ? LIMIT 1', [id]);
            if (has.isEmpty) await reindexNoteLinks(txn, id);
          }
        }
        await txn.insert('settings', {'key': 'links_indexed', 'value': '1'}, conflictAlgorithm: ConflictAlgorithm.replace);
      });
    } on DatabaseException {
      // Partial schema without settings table.
    }
  }

  static String _escape(String s) => s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  /// The places that link to [noteId], the note most recently changed first.
  Future<List<Backlink>> linksTo(String noteId) async {
    await ensureLinksPopulated();
    final titleRows = await _db.query('notes', columns: ['title'], where: 'id = ?', whereArgs: [noteId]);
    final title = titleRows.isEmpty ? '' : (titleRows.single['title'] as String).trim();
    final whereTarget = title.isEmpty ? 'l.target_id = ?' : '(l.target_id = ? OR l.target_title = LOWER(?))';
    final rows = await _db.rawQuery('''
      SELECT l.source_id AS id, n.title AS title, l.page AS page, l.kind AS kind, l.snippet AS snippet
      FROM note_links l
      JOIN notes n ON n.id = l.source_id
      WHERE $whereTarget AND n.deleted_at IS NULL AND n.lock_mode = 0 AND l.source_id != ?
      ORDER BY n.updated_at DESC, l.page, l.rowid
    ''', [noteId, if (title.isNotEmpty) title, noteId]);
    final out = <Backlink>[];
    final seenDoc = <String>{};
    final seenInk = <String>{};
    for (final r in rows) {
      final id = r['id'] as String;
      final page = r['page'] as int?;
      final kind = r['kind'] as String;
      if (kind == 'ink') {
        if (!seenInk.add('$id/$page')) continue;
        out.add(Backlink(noteId: id, title: r['title'] as String, page: page, snippet: tr('Handwriting that links here'), linked: true));
      } else {
        if (page == null && !seenDoc.add(id)) continue;
        out.add(Backlink(noteId: id, title: r['title'] as String, page: page, snippet: r['snippet'] as String, linked: true));
      }
    }
    return out;
  }

  static final RegExp _ftsToken = RegExp(r'[\p{L}\p{N}]+', unicode: true);

  Future<List<String>?> _ftsMentionCandidates(String noteId, String name) async {
    final hasTable = (await _db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'note_fts'")).isNotEmpty;
    if (!hasTable) return null;
    final tokens = [
      for (final m in _ftsToken.allMatches(name)) '"${m.group(0)!.replaceAll('"', '""')}"*',
    ];
    if (tokens.isEmpty) return null;
    await NoteTextRepository(_db).ensureFtsPopulated();
    try {
      // Fall back to direct LIKE queries if any live, unlocked note has text_boxes
      // or document_text that are missing from note_fts (e.g. empty, partially
      // populated, or written directly without going through NoteRepository).
      final missing = await _db.rawQuery(
        '''
        SELECT
          EXISTS (
            SELECT 1 FROM text_boxes t
            JOIN notes n ON n.id = t.note_id
            WHERE n.deleted_at IS NULL AND n.lock_mode = 0 AND t.note_id != ? AND t.text != ''
              AND t.note_id NOT IN (SELECT note_id FROM note_fts WHERE place = 'textBox' AND note_id IS NOT NULL)
          ) AS missing_box,
          EXISTS (
            SELECT 1 FROM notes n
            WHERE n.deleted_at IS NULL AND n.lock_mode = 0 AND n.id != ? AND n.document_text != ''
              AND n.id NOT IN (SELECT note_id FROM note_fts WHERE place = 'document' AND note_id IS NOT NULL)
          ) AS missing_doc
        ''',
        [noteId, noteId],
      );
      final row = missing.single;
      if ((row['missing_box'] as int? ?? 0) != 0 || (row['missing_doc'] as int? ?? 0) != 0) {
        return null;
      }
      final rows = await _db.rawQuery(
        '''
        SELECT DISTINCT note_id
        FROM note_fts
        WHERE note_fts MATCH ?
          AND place IN ('textBox', 'document')
          AND note_id != ?
        ''',
        [tokens.join(' '), noteId],
      );
      return [for (final r in rows) r['note_id'] as String];
    } on DatabaseException {
      return null;
    }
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

    final candidates = await _ftsMentionCandidates(noteId, name);
    List<Map<String, Object?>> boxes;
    List<Map<String, Object?>> docs;
    if (candidates != null) {
      final filtered = [for (final id in candidates) if (!already.contains(id) && id != noteId) id];
      if (filtered.isEmpty) return const [];
      boxes = [];
      docs = [];
      for (var i = 0; i < filtered.length; i += 400) {
        final end = i + 400 < filtered.length ? i + 400 : filtered.length;
        final part = filtered.sublist(i, end);
        final marks = List.filled(part.length, '?').join(',');
        boxes.addAll(await _db.rawQuery('''
          SELECT t.note_id AS id, n.title AS title, t.page_index AS page, t.text AS text, n.updated_at AS updated_at, t.seq AS seq
          FROM text_boxes t JOIN notes n ON n.id = t.note_id
          WHERE t.note_id IN ($marks) AND t.text LIKE ? ESCAPE '\\' AND n.deleted_at IS NULL AND n.lock_mode = 0
          ORDER BY n.updated_at DESC, t.page_index, t.seq
        ''', [...part, like]));
        docs.addAll(await _db.rawQuery('''
          SELECT id, title, NULL AS page, document_text AS text, updated_at FROM notes
          WHERE id IN ($marks) AND document_text LIKE ? ESCAPE '\\' AND deleted_at IS NULL AND lock_mode = 0
          ORDER BY updated_at DESC
        ''', [...part, like]));
      }
      if (filtered.length > 400) {
        boxes.sort((a, b) {
          final byTime = (b['updated_at'] as num).compareTo(a['updated_at'] as num);
          if (byTime != 0) return byTime;
          final byPage = (a['page'] as int).compareTo(b['page'] as int);
          return byPage != 0 ? byPage : (a['seq'] as int).compareTo(b['seq'] as int);
        });
        docs.sort((a, b) => (b['updated_at'] as num).compareTo(a['updated_at'] as num));
      }
    } else {
      boxes = await _db.rawQuery('''
        SELECT t.note_id AS id, n.title AS title, t.page_index AS page, t.text AS text
        FROM text_boxes t JOIN notes n ON n.id = t.note_id
        WHERE t.text LIKE ? ESCAPE '\\' AND n.deleted_at IS NULL AND n.lock_mode = 0 AND t.note_id != ?
        ORDER BY n.updated_at DESC, t.page_index, t.seq
      ''', [like, noteId]);
      docs = await _db.rawQuery('''
        SELECT id, title, NULL AS page, document_text AS text FROM notes
        WHERE document_text LIKE ? ESCAPE '\\' AND deleted_at IS NULL AND lock_mode = 0 AND id != ?
        ORDER BY updated_at DESC
      ''', [like, noteId]);
    }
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
