import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:notation_content/data/note_pdfs.dart';
import 'dart:typed_data';
import 'dart:ui';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/data_plot_blocks.dart';
import 'package:notation_content/search/search_query.dart';
import 'document_page.dart';
import 'package:notation_content/data/ink_read.dart';
import 'package:notation_content/data/note_data.dart' show InkLook, inkLooksFromJson;
import 'package:notation_content/data/point_codec.dart';
import 'repo_changes.dart';
import '../util/whole_number.dart';
import 'repo_write.dart';

export 'package:notation_content/data/ink_read.dart';

/// A reading of handwriting the person corrected, for training (see [NoteTextRepository.inkTrainingPairs]).
typedef InkTrainingPair = ({String key, String noteId, List<String> strokeIds, String text});

/// Notes in the full-text index, of all that belong in it.
typedef IndexingProgress = ({int done, int all});

class _Fill {
  bool done = false;
  IndexingProgress? at;
  Future<void>? running;

  /// Completes when the run knows what is left.
  Completer<void>? started;
  // ignore: close_sinks (it is kept as long as the database is)
  final changes = StreamController<void>.broadcast();
}

/// The words of notes as the search and the AI read them: titles, documents, text boxes, the text of PDF pages and of handwriting.
/// Locked notes are never in it.
class NoteTextRepository {
  final Database _db;

  NoteTextRepository(this._db);

  /// Counts up when text that was read out of PDFs or handwriting is kept (a screen that holds [searchSources] for a while compares it).
  int indexVersion = 0;

  bool? _hasFts;

  /// The filling of the index, one for a database (more than one of these repositories is made for it).
  static final _fills = Expando<_Fill>();
  _Fill get _fill => _fills[_db] ??= _Fill();

  /// How long one transaction of the backfill goes on taking notes.
  static Duration batchLength = const Duration(milliseconds: 40);

  /// For tests: awaited between two transactions of the backfill, in place of the pause there.
  static Future<void> Function()? betweenBatches;

  /// How many of the live, unlocked notes are in the index while it is being filled; null when nothing is being filled.
  IndexingProgress? get indexing => _fill.at;

  /// Told when [indexing] changes.
  Stream<void> get indexingChanges => _fill.changes.stream;

  final Map<String, int> _noteTextVersions = {};

  /// Counts the times the text read from the PDF or the handwriting of note [id] was saved: what was made of its text before is out of date when it changed.
  int textVersionOf(String id) => _noteTextVersions[id] ?? 0;

  /// The text of each page of a PDF (once read, see PdfIndexer), or null when the note is locked, has none or has not been read yet.
  Future<List<String>?> pdfPages(String id) async {
    final live = await _db.query('notes', columns: ['id'], where: 'id = ? AND lock_mode = 0 AND deleted_at IS NULL AND pdf_path IS NOT NULL', whereArgs: [id]);
    if (live.isEmpty) return null;
    final rows = await _db.query('pdf_text', columns: ['page_index', 'text'], where: 'note_id = ?', whereArgs: [id], orderBy: 'page_index');
    if (rows.isEmpty) return null;
    final pages = List.filled((rows.last['page_index'] as int) + 1, '');
    for (final r in rows) {
      pages[r['page_index'] as int] = r['text'] as String;
    }
    return pages;
  }

  /// The text of the first [pages] pages of an imported PDF (once read, see PdfIndexer): where a paper has its title and DOI.
  Future<String> pdfStartText(String id, {int pages = 3}) async {
    final rows = await _db.query('pdf_text', columns: ['text'], where: 'note_id = ? AND page_index < ?', whereArgs: [id, pages], orderBy: 'page_index');
    return rows.map((r) => r['text'] as String).join('\n');
  }

  /// The words of a note: its title, the name of its PDF, the written document and its
  /// text boxes, the text of its PDF pages (once read, see PdfIndexer) and its handwriting (once read, see `InkIndexer`), at most [limit]
  /// characters.
  Future<String> noteText(String id, {int limit = 8000}) async {
    final notes = await _db.query('notes', columns: ['title', 'pdf_name', 'document_text'], where: 'id = ? AND lock_mode = 0', whereArgs: [id]);
    if (notes.isEmpty) return ''; // (a locked note is not read by anything else)
    final n = notes.single;
    final parts = <String>[
      n['title'] as String,
      if (n['pdf_name'] != null) (n['pdf_name'] as String).replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '').replaceAll(RegExp(r'[_\-]+'), ' '),
      withoutDataPlots(n['document_text'] as String),
      for (final b in await _db.query('text_boxes', columns: ['text'], where: 'note_id = ?', whereArgs: [id], orderBy: 'page_index, seq')) b['text'] as String,
      for (final b in await _db.query('pdf_text', columns: ['text'], where: 'note_id = ?', whereArgs: [id], orderBy: 'page_index')) b['text'] as String,
      for (final b in await _db.query('ink_text', columns: ['text'], where: 'note_id = ?', whereArgs: [id], orderBy: 'page_index, top, left')) b['text'] as String,
      for (final f in await inkFormulas(id)) '\$${f.latex}\$',
    ].where((t) => t.trim().isNotEmpty).toList();
    final text = parts.join('\n');
    return text.length > limit ? text.substring(0, limit) : text;
  }

  static final RegExp _ftsToken = RegExp(r'[\p{L}\p{N}]+', unicode: true);

  static Future<bool> _hasFtsTable(DatabaseExecutor db) async {
    final rows = await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'note_fts'");
    return rows.isNotEmpty;
  }

  /// The places of a note that are rows of `note_fts`.
  static const _indexed = [SearchPlace.title, SearchPlace.pdfName, SearchPlace.document, SearchPlace.textBox, SearchPlace.pdfText, SearchPlace.handwriting];

  /// (false in the copy made before an upgrade from an older schema, which is purged too)
  static Future<bool> _hasSearchRows(DatabaseExecutor db) async =>
      (await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'note_search_rows'")).isNotEmpty;

  static Future<void> _forgetSearchRows(DatabaseExecutor txn, String noteId) async {
    if (await _hasSearchRows(txn)) await txn.delete('note_search_rows', where: 'note_id = ?', whereArgs: [noteId]);
  }

  /// Takes the rows of [places] of note [noteId] out of `note_fts`, for an ordinary save that writes them again. `note_search_rows` is
  /// only a shortcut: a place is deleted by rowid when it has an entry and every row the entry names is still there and is of this note
  /// and place. Otherwise it is found by note_id, which reads the whole index. Its entry is removed first, so that whatever fails
  /// afterwards leaves it missing. (What removes text for good does not use this: see [deleteNoteFts] and [purgeNoteFts].)
  static Future<void> _dropPlaces(DatabaseExecutor txn, String noteId, List<SearchPlace> places) async {
    final known = <String, List<int>>{};
    for (final r in await txn.query('note_search_rows', columns: ['place', 'ids'], where: 'note_id = ?', whereArgs: [noteId])) {
      final text = r['ids'] as String;
      final ids = [if (text.isNotEmpty) for (final part in text.split(',')) int.tryParse(part)];
      if (!ids.contains(null)) known[r['place'] as String] = ids.cast<int>();
    }
    final named = [for (final p in places) ...?known[p.name]];
    final found = <int, String>{};
    if (named.isNotEmpty) {
      // (numbers that were just parsed: written into the statement, as a long PDF has more rows than a statement may have parameters)
      for (final r in await txn.rawQuery('SELECT rowid AS r, note_id, place FROM note_fts WHERE rowid IN (${named.join(',')})')) {
        if (r['note_id'] == noteId) found[r['r'] as int] = r['place'] as String;
      }
    }
    final direct = <int>[];
    final search = <String>[];
    for (final p in places) {
      final ids = known[p.name];
      if (ids != null && ids.every((id) => found[id] == p.name)) {
        direct.addAll(ids);
      } else {
        search.add(p.name);
      }
    }
    final marks = List.filled(places.length, '?').join(',');
    await txn.delete('note_search_rows', where: 'note_id = ? AND place IN ($marks)', whereArgs: [noteId, for (final p in places) p.name]);
    if (direct.isNotEmpty) await txn.rawDelete('DELETE FROM note_fts WHERE rowid IN (${direct.join(',')})');
    if (search.length == _indexed.length) {
      await txn.delete('note_fts', where: 'note_id = ?', whereArgs: [noteId]);
    } else if (search.isNotEmpty) {
      await txn.delete('note_fts', where: 'note_id = ? AND place IN (${List.filled(search.length, '?').join(',')})', whereArgs: [noteId, ...search]);
    }
  }

  /// Removes every FTS5 entry for [noteId] inside [txn], reading the whole index: nothing of the note may stay.
  static Future<void> deleteNoteFts(DatabaseExecutor txn, String noteId) async {
    await _forgetSearchRows(txn, noteId);
    if (!await _hasFtsTable(txn)) return;
    try {
      await txn.delete('note_fts', where: 'note_id = ?', whereArgs: [noteId]);
    } on DatabaseException {
      // FTS5 unavailable in this environment.
    }
  }

  /// Removes every FTS5 entry for [noteId] and rebuilds `note_fts` so that no plain token of it stays in the shadow tables. A rebuild
  /// reads every note again (seconds in a big library), so it is left out only when the database shows that nothing of this note can be
  /// there: it has no rows now, and it was locked before this change ([wasLocked]; by default [lockedBefore]). A locked note is never
  /// indexed (see [reindexNoteFts]) and was rebuilt away here when it was locked. Whenever that cannot be told, it is rebuilt.
  ///
  /// Do not replace the rebuild with FTS5's `secure-delete` option (or a plain delete): the first word of each index page is also kept,
  /// as a separator, in `note_fts_idx`, and neither takes it from there. Measured with SQLite 3.46: after `secure-delete` with
  /// `PRAGMA secure_delete = ON` and a checkpoint, up to 17 of 1,500 words that only the deleted note had could still be read in the
  /// database file; after `rebuild`, none (test/security/locked_note_scrub_test.dart).
  static Future<void> purgeNoteFts(DatabaseExecutor txn, String noteId, {bool? wasLocked}) async {
    await _forgetSearchRows(txn, noteId);
    if (!await _hasFtsTable(txn)) return;
    try {
      final removed = await txn.delete('note_fts', where: 'note_id = ?', whereArgs: [noteId]);
      if (removed == 0 && (wasLocked ?? await lockedBefore(txn, noteId))) return;
      await txn.execute("INSERT INTO note_fts(note_fts) VALUES('rebuild')");
    } on DatabaseException catch (e) {
      // (any other failure must undo the whole change: rows that are gone without the rebuild would pass for a scrubbed note)
      if (!'$e'.contains('no such module')) rethrow; // FTS5 unavailable in this environment.
    }
  }

  /// Whether note [noteId] is locked already: marked so in `notes` and with its lock kept in `note_locks`. False when either cannot be
  /// told (no such row, a database of an older schema).
  static Future<bool> lockedBefore(DatabaseExecutor txn, String noteId) async {
    try {
      final rows = await txn.rawQuery(
          'SELECT 1 FROM notes n JOIN note_locks l ON l.note_id = n.id WHERE n.id = ? AND n.lock_mode != 0', [noteId]);
      return rows.isNotEmpty;
    } on DatabaseException {
      return false;
    }
  }

  /// Rebuilds FTS5 rows for [noteId] inside [txn]; removes them if the note is missing, trashed, or locked.
  /// With [scan] the old rows are found by reading the whole index, not through `note_search_rows`: for a write that replaces the note
  /// (a restore from a backup), after which nothing of what was there before may stay.
  static Future<void> reindexNoteFts(DatabaseExecutor txn, String noteId, {bool scan = false}) => _reindexNoteFts(txn, noteId, null, scan: scan);

  /// Rebuilds only the specified [places] of [noteId] in `note_fts` inside [txn], leaving other places (such as large `pdf_text`) untouched.
  /// If the note is missing, trashed, or locked, all of its FTS5 rows are removed.
  static Future<void> reindexNotePlaces(DatabaseExecutor txn, String noteId, Set<SearchPlace> places) {
    if (places.isEmpty) return Future.value();
    return _reindexNoteFts(txn, noteId, places);
  }

  static Future<void> _reindexNoteFts(DatabaseExecutor txn, String noteId, Set<SearchPlace>? places, {bool scan = false, bool fresh = false}) async {
    if (!await _hasFtsTable(txn)) return;
    try {
      final wantHandwriting = places == null || places.contains(SearchPlace.handwriting);
      List<Map<String, Object?>> notes;
      try {
        notes = await txn.query(
          'notes',
          columns: [
            'title',
            'pdf_name',
            'document_text',
            if (wantHandwriting) 'ink_looks',
          ],
          where: 'id = ? AND deleted_at IS NULL AND lock_mode = 0',
          whereArgs: [noteId],
        );
      } on DatabaseException {
        notes = await txn.query(
          'notes',
          columns: ['title', 'pdf_name', 'document_text'],
          where: 'id = ? AND deleted_at IS NULL AND lock_mode = 0',
          whereArgs: [noteId],
        );
      }
      if (notes.isEmpty) {
        // (trashed, locked or gone: all of it goes)
        await deleteNoteFts(txn, noteId);
        return;
      }
      final n = notes.single;
      final wanted = places == null ? _indexed : [for (final p in _indexed) if (places.contains(p)) p];
      final batch = txn.batch();
      final added = <SearchPlace>[];
      void add(SearchPlace place, int page, String text) {
        if (text.isEmpty) return;
        added.add(place);
        batch.insert('note_fts', {
          'note_id': noteId,
          'place': place.name,
          'page': page,
          'text': text,
        });
      }

      if (places == null || places.contains(SearchPlace.title)) {
        add(SearchPlace.title, -1, n['title'] as String);
      }
      if (places == null || places.contains(SearchPlace.pdfName)) {
        final pdfName = n['pdf_name'] as String?;
        if (pdfName != null) add(SearchPlace.pdfName, -1, pdfName);
      }
      if (places == null || places.contains(SearchPlace.document)) {
        add(SearchPlace.document, 0, withoutDataPlots(n['document_text'] as String));
      }
      if (places == null || places.contains(SearchPlace.textBox)) {
        for (final b in await txn.query('text_boxes', columns: ['page_index', 'text'], where: 'note_id = ?', whereArgs: [noteId], orderBy: 'page_index, seq')) {
          add(SearchPlace.textBox, b['page_index'] as int, b['text'] as String);
        }
      }
      if (places == null || places.contains(SearchPlace.pdfText)) {
        for (final b in await txn.query('pdf_text', columns: ['page_index', 'text'], where: 'note_id = ?', whereArgs: [noteId], orderBy: 'page_index')) {
          add(SearchPlace.pdfText, b['page_index'] as int, b['text'] as String);
        }
      }
      if (wantHandwriting) {
        for (final b in await txn.query('ink_text', columns: ['page_index', 'text'], where: 'note_id = ?', whereArgs: [noteId], orderBy: 'page_index, top, left')) {
          add(SearchPlace.handwriting, b['page_index'] as int, b['text'] as String);
        }
        if (n.containsKey('ink_looks') && n['ink_looks'] != null) {
          for (final t in await _typedLookTextsFromJson(txn, noteId, n['ink_looks'])) {
            add(SearchPlace.handwriting, t.page, t.text);
          }
        }
      }
      if (scan) {
        await deleteNoteFts(txn, noteId);
      } else if (!fresh) {
        await _dropPlaces(txn, noteId, wanted);
      }
      final ids = await batch.commit();
      final entries = txn.batch();
      for (final place in wanted) {
        entries.insert(
            'note_search_rows', {'note_id': noteId, 'place': place.name, 'ids': [for (var i = 0; i < added.length; i++) if (added[i] == place) ids[i]].join(',')},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await entries.commit(noResult: true);
    } on DatabaseException {
      // FTS5 unavailable in this environment.
    }
  }

  /// Removes every FTS5 entry for [noteId] inside [txn].
  Future<void> deleteNoteFtsIn(DatabaseExecutor txn, String noteId) => deleteNoteFts(txn, noteId);

  /// Rebuilds FTS5 rows for [noteId] inside [txn].
  Future<void> reindexNoteFtsIn(DatabaseExecutor txn, String noteId) => reindexNoteFts(txn, noteId);

  /// One-time lazy backfill of `note_fts` for existing live, unlocked notes; done when this returns.
  Future<void> ensureFtsPopulated() async {
    if (_startFill() case final started?) await started;
    if (_fill.running case final running?) await running;
  }

  /// Starts the backfill if it is needed and not running. What it gives completes once it is known what is left; null when that is known
  /// already, so that a search then goes on in the same step.
  Future<void>? _startFill() {
    final fill = _fill;
    if (fill.done) return null;
    if (fill.running == null) {
      // (sync: who waits goes on at once, before the first notes are written)
      final started = fill.started = Completer<void>.sync();
      fill.running = _runFill(fill, started).whenComplete(() => fill.running = null);
    }
    final started = fill.started!;
    return started.isCompleted ? null : started.future;
  }

  /// The backfill, a few notes to a transaction, so that saves come in between. What a transaction wrote stays: after an interruption the
  /// next run goes on with the rest.
  Future<void> _runFill(_Fill fill, Completer<void> started) async {
    try {
      _hasFts ??= await _hasFtsTable(_db);
      if (!_hasFts!) return;
      final flag = await _db.query('settings', columns: ['value'], where: 'key = ?', whereArgs: ['fts_indexed']);
      if (flag.isNotEmpty && flag.single['value'] == '1') {
        fill.done = true;
        return;
      }
      final live = [for (final r in await _db.query('notes', columns: ['id'], where: 'deleted_at IS NULL AND lock_mode = 0')) r['id'] as String];
      if (live.isEmpty) return;
      final withRows = {for (final r in await _db.rawQuery('SELECT DISTINCT note_id FROM note_fts')) r['note_id'] as String};
      final entries = {for (final r in await _db.rawQuery('SELECT note_id, COUNT(*) AS n FROM note_search_rows GROUP BY note_id')) r['note_id'] as String: r['n'] as int};
      // (left to do: a note with no rows, and one of which a save between two batches has indexed only the places it changed, which an
      // interrupted run would otherwise take for done. Rows without any entry are of a note indexed whole, before schema 95. Entries
      // without rows are of a note without words, or of rows that were lost: it is cheap to look again.)
      final todo = [
        for (final id in live)
          if (!withRows.contains(id) || (entries[id] != null && entries[id]! < _indexed.length)) id,
      ];
      var next = 0;
      void tell() {
        fill.at = (done: live.length - todo.length + next, all: live.length);
        fill.changes.add(null);
      }

      if (todo.isNotEmpty) tell();
      started.complete();
      while (next < todo.length) {
        // (what waits for the database gets its turn)
        if (next > 0) await (betweenBatches?.call() ?? Future<void>.delayed(Duration.zero));
        await _db.transaction((txn) async {
          final watch = Stopwatch()..start();
          do {
            final id = todo[next++];
            // (nothing to look for when it had no rows and nothing has indexed it since: the search by note_id reads the whole index)
            final fresh = !withRows.contains(id) && (await txn.query('note_search_rows', columns: ['place'], where: 'note_id = ?', whereArgs: [id], limit: 1)).isEmpty;
            await _reindexNoteFts(txn, id, null, fresh: fresh);
          } while (next < todo.length && watch.elapsed < batchLength);
        });
        tell();
      }
      await _db.insert('settings', {'key': 'fts_indexed', 'value': '1'}, conflictAlgorithm: ConflictAlgorithm.replace);
      fill.done = true;
    } on DatabaseException {
      // FTS5 or settings unavailable in this partial database, or the database was closed meanwhile.
    } finally {
      if (fill.at != null) {
        fill.at = null;
        fill.changes.add(null);
      }
      if (!started.isCompleted) started.complete();
    }
  }

  /// The text the person typed or imported into notes (documents, text boxes, titles, the text of PDFs), not what was read from
  /// handwriting: the words the handwriting reader is steered to (see `GlmWordBias`). Locked and deleted notes are left out.
  Future<List<String>> typedTexts() async {
    _hasFts ??= await _hasFtsTable(_db);
    if (!_hasFts!) return const [];
    await ensureFtsPopulated();
    final rows = await _db.rawQuery('''
      SELECT text FROM note_fts
      WHERE place != 'handwriting'
        AND note_id IN (SELECT id FROM notes WHERE deleted_at IS NULL AND lock_mode = 0)
    ''');
    return [for (final r in rows) if (r['text'] is String) r['text'] as String];
  }

  static String _escapeLike(String s) => s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  /// Queries `note_fts` with sanitized prefix-quoted tokens; returns `null` when FTS5 cannot be used or [query] has no tokens.
  /// Optional filter arguments push note/place/tag predicates into SQLite before `LIMIT` is applied. With [wait] false it does not wait
  /// for the backfill: it answers from what is in the index so far, and [indexing] says whether that is all.
  Future<List<SearchSource>?> searchFts(
    String query, {
    int limit = 500,
    Set<String>? folderIds,
    bool favoritesOnly = false,
    bool? isPdf,
    int? sinceMs,
    Set<SearchPlace>? places,
    Set<String>? tags,
    bool wait = true,
  }) async {
    _hasFts ??= await _hasFtsTable(_db);
    if (!_hasFts!) return null;
    final tokens = [
      for (final m in _ftsToken.allMatches(query)) '"${m.group(0)!.replaceAll('"', '""')}"*',
    ];
    if (tokens.isEmpty) return null;
    if (folderIds != null && folderIds.isEmpty) return const [];
    if (places != null && places.isEmpty) return const [];
    final filterPlaces = places != null && places.length < SearchPlace.values.length ? places : null;
    final paramCount = 2 + (folderIds?.length ?? 0) + (filterPlaces?.length ?? 0) + (tags?.length ?? 0) * 2 + (sinceMs == null ? 0 : 1);
    if (paramCount > 900) return null;
    if (wait) {
      if (!_fill.done) await ensureFtsPopulated();
    } else if (_startFill() case final started?) {
      await started;
    }
    final ftsQuery = tokens.join(' ');
    final whereParts = <String>[
      'note_fts MATCH ?',
      'n.deleted_at IS NULL',
      'n.lock_mode = 0',
    ];
    final args = <Object?>[ftsQuery];
    if (folderIds != null) {
      final list = folderIds.toList();
      whereParts.add('n.folder_id IN (${List.filled(list.length, '?').join(',')})');
      args.addAll(list);
    }
    if (favoritesOnly) {
      whereParts.add('n.favorite = 1');
    }
    if (isPdf == true) {
      whereParts.add('n.pdf_path IS NOT NULL');
    } else if (isPdf == false) {
      whereParts.add('n.pdf_path IS NULL');
    }
    if (sinceMs != null) {
      whereParts.add('n.updated_at >= ?');
      args.add(sinceMs);
    }
    if (filterPlaces != null) {
      final list = [for (final p in filterPlaces) p.name];
      whereParts.add('note_fts.place IN (${List.filled(list.length, '?').join(',')})');
      args.addAll(list);
    }
    if (tags != null && tags.isNotEmpty) {
      final tagClauses = <String>[];
      for (final tag in tags) {
        tagClauses.add("(t.tag = ? OR t.tag LIKE ? ESCAPE '\\')");
        args.add(tag);
        args.add('${_escapeLike(tag)}/%');
      }
      whereParts.add('EXISTS (SELECT 1 FROM note_tags t WHERE t.note_id = n.id AND (${tagClauses.join(' OR ')}))');
    }
    args.add(limit);
    try {
      final rows = await _db.rawQuery('''
        SELECT note_fts.note_id, note_fts.place, note_fts.page, note_fts.text
        FROM note_fts
        JOIN notes n ON n.id = note_fts.note_id
        WHERE ${whereParts.join(' AND ')}
        ORDER BY bm25(note_fts)
        LIMIT ?
      ''', args);
      final placeByName = {for (final p in SearchPlace.values) p.name: p};
      final out = <SearchSource>[];
      for (final r in rows) {
        final place = placeByName[r['place'] as String?];
        if (place == null) continue;
        final rawPage = r['page'];
        final page = rawPage is int ? rawPage : int.tryParse('$rawPage') ?? -1;
        out.add(SearchSource(
          r['note_id'] as String,
          place,
          r['text'] as String,
          page: page < 0 ? -1 : page,
        ));
      }
      return out;
    } on DatabaseException {
      return null;
    }
  }

  /// Every piece of text there is to search: titles, the names of PDFs, written documents, text boxes and the text of PDF pages
  /// that has been read. Of one note if [noteId] is given.
  Future<List<SearchSource>> searchSources({String? noteId}) async {
    final where = noteId == null ? 'deleted_at IS NULL AND lock_mode = 0' : 'id = ?';
    final args = noteId == null ? <Object?>[] : [noteId];
    final sources = <SearchSource>[];
    final withInkLooks = <(String, Object?)>[];
    List<Map<String, Object?>> noteRows;
    try {
      noteRows = await _db.query(
        'notes',
        columns: ['id', 'title', 'pdf_name', 'document_text', 'ink_looks', 'lock_mode'],
        where: where,
        whereArgs: args,
      );
    } on DatabaseException {
      noteRows = await _db.query('notes', columns: ['id', 'title', 'pdf_name', 'document_text'], where: where, whereArgs: args);
    }
    for (final n in noteRows) {
      final id = n['id'] as String;
      sources.add(SearchSource(id, SearchPlace.title, n['title'] as String));
      if (n['pdf_name'] != null) sources.add(SearchSource(id, SearchPlace.pdfName, n['pdf_name'] as String));
      if ((n['document_text'] as String).isNotEmpty) sources.add(SearchSource(id, SearchPlace.document, withoutDataPlots(n['document_text'] as String), page: 0));
      if (n['ink_looks'] != null && (noteId == null || (n['lock_mode'] as int? ?? 0) == 0)) {
        withInkLooks.add((id, n['ink_looks']));
      }
    }
    final live = noteId == null ? 'note_id IN (SELECT id FROM notes WHERE deleted_at IS NULL AND lock_mode = 0)' : 'note_id = ?';
    for (final b in await _db.query('text_boxes', columns: ['note_id', 'page_index', 'text'], where: live, whereArgs: args, orderBy: 'note_id, page_index, seq')) {
      if ((b['text'] as String).isEmpty) continue;
      sources.add(SearchSource(b['note_id'] as String, SearchPlace.textBox, b['text'] as String, page: b['page_index'] as int));
    }
    for (final b in await _db.query('pdf_text', columns: ['note_id', 'page_index', 'text'], where: live, whereArgs: args, orderBy: 'note_id, page_index')) {
      if ((b['text'] as String).isEmpty) continue;
      sources.add(SearchSource(b['note_id'] as String, SearchPlace.pdfText, b['text'] as String, page: b['page_index'] as int));
    }
    for (final b in await _db.query('ink_text', columns: ['note_id', 'page_index', 'text'], where: live, whereArgs: args, orderBy: 'note_id, page_index, top, left')) {
      if ((b['text'] as String).isEmpty) continue;
      sources.add(SearchSource(b['note_id'] as String, SearchPlace.handwriting, b['text'] as String, page: b['page_index'] as int));
    }
    for (final (id, rawInkLooks) in withInkLooks) {
      for (final t in await _typedLookTextsFromJson(_db, id, rawInkLooks)) {
        sources.add(SearchSource(id, SearchPlace.handwriting, t.text, page: t.page));
      }
    }
    return sources;
  }

  /// What the person typed over handwriting shown as text where it could not be kept with a block's reading (see [InkLook.edited]): it is
  /// text of the note like a reading, beside [inkTexts]. One whose strokes are not all there any more is left out. A locked note has none.
  Future<List<InkText>> typedLookTexts(String noteId) => _typedLookTexts(_db, noteId);

  static Future<List<InkText>> _typedLookTexts(DatabaseExecutor db, String noteId) async {
    final Object? raw;
    try {
      final rows = await db.query('notes', columns: ['ink_looks'], where: 'id = ? AND lock_mode = 0', whereArgs: [noteId]);
      if (rows.isEmpty || rows.single['ink_looks'] == null) return const [];
      raw = rows.single['ink_looks'];
    } on DatabaseException {
      return const []; // (a database that is partly there)
    }
    return _typedLookTextsFromJson(db, noteId, raw);
  }

  static Future<List<InkText>> _typedLookTextsFromJson(DatabaseExecutor db, String noteId, Object? rawInkLooks) async {
    if (rawInkLooks == null) return const [];
    final typed = [for (final l in inkLooksFromJson(rawInkLooks).values) if (l.shown && l.edited && l.text.trim().isNotEmpty) l];
    if (typed.isEmpty) return const [];
    final out = <InkText>[];
    for (final look in typed) {
      final found = <Map<String, Object?>>[];
      for (var i = 0; i < look.ids.length; i += 400) {
        final part = look.ids.skip(i).take(400).toList();
        found.addAll(await db.query('strokes', columns: ['page_index', 'points'], where: 'note_id = ? AND uid IN (${List.filled(part.length, '?').join(',')})', whereArgs: [noteId, ...part]));
      }
      if (found.length != look.ids.length) continue;
      Rect? bounds;
      for (final r in found) {
        for (final p in decodePoints(r['points'] as Uint8List)) {
          final at = Rect.fromLTWH(p.dx, p.dy, 0, 0);
          bounds = bounds == null ? at : bounds.expandToInclude(at);
        }
      }
      out.add(InkText(key: 'look:${look.id}', page: found.first['page_index'] as int, text: look.text, bounds: bounds ?? Rect.zero));
    }
    return out;
  }

  /// The notes (not in the trash, not locked) that have pen strokes.
  Future<List<String>> noteIdsWithInk() async => [
        for (final r in await _db.rawQuery(
            'SELECT DISTINCT note_id FROM strokes WHERE note_id IN (SELECT id FROM notes WHERE deleted_at IS NULL AND lock_mode = 0)'))
          r['note_id'] as String,
      ];

  /// Like [noteIdsWithInk], the most recently changed note first, each with the time it was changed (milliseconds): the order the
  /// background reading of the library goes in, and what it remembers a note as read at.
  Future<List<({String id, int updatedAt})>> noteIdsWithInkByRecent() async => [
        for (final r in await _db.rawQuery(
            'SELECT n.id AS id, n.updated_at AS updated_at FROM notes n WHERE n.deleted_at IS NULL AND n.lock_mode = 0 '
            'AND EXISTS (SELECT 1 FROM strokes s WHERE s.note_id = n.id) ORDER BY n.updated_at DESC'))
          (id: r['id'] as String, updatedAt: wholeNumber(r['updated_at'])),
      ];

  /// What was read of the handwriting of a note (see `InkIndexer`), blocks that came out empty included.
  Future<List<InkText>> inkTexts(String noteId) async => [
        for (final r in await _db.query('ink_text', where: 'note_id = ?', whereArgs: [noteId], orderBy: 'page_index, top, left'))
          InkText(
            key: r['key'] as String,
            page: r['page_index'] as int,
            text: r['text'] as String,
            bounds: Rect.fromLTRB((r['left'] as num).toDouble(), (r['top'] as num).toDouble(), (r['right'] as num).toDouble(), (r['bottom'] as num).toDouble()),
            unsure: (r['unsure'] as String?) ?? '',
            corrected: (r['corrected'] as num? ?? 0) != 0,
            ids: (r['ids'] as String?) ?? '',
            reader: (r['reader'] as String?) ?? '',
            correctedAt: (r['corrected_at'] as num? ?? 0).toInt(),
          ),
      ];

  /// The readings of handwriting the person corrected, as pairs to train the reader on their handwriting: the key of the block, its note,
  /// the ids of its strokes (to draw the writing again, see `inkTrainingSamples`) and what they say it says. Left out: notes in the trash
  /// and locked notes (a locked note keeps nothing readable in the open), a correction with no text (the person emptied it: it is no
  /// writing), one that is only a formula (a formula reader's business, not this reader's) and one whose strokes are not known.
  Future<List<InkTrainingPair>> inkTrainingPairs() async {
    final rows = await _db.query('ink_text',
        columns: ['note_id', 'key', 'ids', 'text'],
        where: "corrected = 1 AND ids IS NOT NULL AND ids != '' AND text != '' AND note_id IN (SELECT id FROM notes WHERE deleted_at IS NULL AND lock_mode = 0)",
        orderBy: 'note_id, page_index, top, left');
    return [
      for (final r in rows)
        if (!_onlyFormulas(r['text'] as String)) (key: r['key'] as String, noteId: r['note_id'] as String, strokeIds: (r['ids'] as String).split(',').where((i) => i.isNotEmpty).toList(), text: (r['text'] as String).trim()),
    ];
  }

  /// Whether [text] says nothing but formulas in dollar signs (see `onlyMaths` of the prefetcher: this is the same test).
  static bool _onlyFormulas(String text) {
    final t = text.trim();
    if (!t.contains(r'$')) return false;
    return !t.replaceAll(RegExp(r'\$\$[^$]+\$\$|\$[^$]+\$'), '').contains(RegExp(r'[\p{L}\p{N}$]', unicode: true));
  }

  /// The rows of the strokes of [noteId] with the ids [ids] (their `uid`), as they are stored: colour, width, points, pressure, brush.
  /// Nothing for a locked note.
  Future<List<Map<String, Object?>>> inkStrokeRows(String noteId, Iterable<String> ids) async {
    final want = ids.toSet();
    if (want.isEmpty) return const [];
    final live = await _db.query('notes', columns: ['id'], where: 'id = ? AND lock_mode = 0', whereArgs: [noteId]);
    if (live.isEmpty) return const [];
    final out = <Map<String, Object?>>[];
    final list = want.toList();
    for (var i = 0; i < list.length; i += 400) {
      final part = list.skip(i).take(400).toList();
      out.addAll(await _db.query('strokes',
          columns: ['uid', 'page_index', 'color', 'width', 'points', 'pressure', 'brush', 'author', 'synthetic'], where: 'note_id = ? AND uid IN (${List.filled(part.length, '?').join(',')})', whereArgs: [noteId, ...part], orderBy: 'id'));
    }
    return out;
  }

  /// Keeps what was read of the handwriting of [noteId]: [read] are added or replaced, and what is not among [alive] (the keys of
  /// the blocks of strokes the note has now) is dropped, as its strokes are gone or have changed.
  ///
  /// A reading the person corrected ([InkText.corrected]) is an edit of the note: its version moves on, so that the sync takes the
  /// correction to the other devices (a machine reading is not: every device can make its own).
  Future<void> saveInkText(String noteId, Iterable<InkText> read, Set<String> alive) async {
    await _db.write((txn, changes) async {
      final changed = await _writeInkText(txn, noteId, read, alive, stamp: true);
      if (changed) {
        final rows = await txn.query('notes', columns: ['updated_at'], where: 'id = ?', whereArgs: [noteId]);
        if (rows.isNotEmpty) {
          final now = DateTime.now().millisecondsSinceEpoch, was = rows.single['updated_at'] as int;
          await txn.update('notes', {'updated_at': now > was ? now : was + 1}, where: 'id = ?', whereArgs: [noteId]);
        }
      }
      changes.after(() {
        indexVersion++;
        _noteTextVersions[noteId] = textVersionOf(noteId) + 1;
      });
      if (changed) changes.add(RepoKind.note, [noteId]);
    });
  }

  /// Like [saveInkText] inside the transaction [txn] of the caller (the search index is told by the caller once it has committed). The
  /// version of the note is not moved: this is what the sync and the opening of a file put in.
  ///
  /// A correction that comes in here is from another device (or an older file): it replaces a machine reading, and of two corrections of
  /// the same strokes the one made later wins (a correction with no time, from a file made before the time was kept, counts as the oldest).
  Future<void> saveInkTextIn(DatabaseExecutor txn, String noteId, Iterable<InkText> read, Set<String> alive) => _writeInkText(txn, noteId, read, alive);

  /// Writes [read]; says whether a correction by the person was added or changed. A correction is never replaced by a machine reading
  /// of the same strokes (whichever device it came from), and a correction replaces any reading. With [stamp] (what the editor of this
  /// device keeps) a correction that is new here is made now; without it (from another device) the time it came with is kept as it is.
  Future<bool> _writeInkText(DatabaseExecutor txn, String noteId, Iterable<InkText> read, Set<String> alive, {bool stamp = false}) async {
    final batch = txn.batch();
    final have = <String, ({bool corrected, String text, int at})>{};
    for (final r in await txn.query('ink_text', columns: ['key', 'text', 'corrected', 'corrected_at'], where: 'note_id = ?', whereArgs: [noteId])) {
      final key = r['key'] as String;
      if (!alive.contains(key)) {
        batch.delete('ink_text', where: 'note_id = ? AND key = ?', whereArgs: [noteId, key]);
      } else {
        have[key] = (corrected: (r['corrected'] as num? ?? 0) != 0, text: r['text'] as String, at: (r['corrected_at'] as num? ?? 0).toInt());
      }
    }
    var fixed = false;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final t in read) {
      final was = have[t.key];
      if (was != null && was.corrected && !t.corrected) continue; // (a machine reading does not undo what the person said)
      var at = 0;
      if (t.corrected) {
        // (the same words again keep the time they were said at; new words are made now when this device made them)
        at = was != null && was.corrected && was.text == t.text ? (t.correctedAt > was.at ? t.correctedAt : was.at) : (t.correctedAt > 0 ? t.correctedAt : (stamp ? now : 0));
        if (was != null && was.corrected && was.text != t.text && at < was.at) continue; // (the correction here is the later one)
      }
      if (t.corrected && (was == null || !was.corrected || was.text != t.text)) fixed = true;
      batch.insert(
        'ink_text',
        {
          'note_id': noteId,
          'key': t.key,
          'page_index': t.page,
          'text': t.text,
          'left': t.bounds.left,
          'top': t.bounds.top,
          'right': t.bounds.right,
          'bottom': t.bounds.bottom,
          'unsure': t.unsure.isEmpty ? null : t.unsure,
          'corrected': t.corrected ? 1 : 0,
          'corrected_at': t.corrected && at > 0 ? at : null,
          'ids': t.corrected && t.ids.isNotEmpty ? t.ids : null,
          'reader': t.reader.isEmpty ? null : t.reader,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
    await reindexNoteFts(txn, noteId);
    return fixed;
  }

  /// What was read of the handwriting of [noteId] that is not for the search (see `ink_reads`): formulas, and conversions of
  /// selections that are not a whole block.
  ///
  /// With [reader] (the tag of the reader in use, see [sameInkReader]), the text of a conversion that another reader made counts as not
  /// read (it is read again when it is next needed; a row with nothing else in it is left out). The formulas are of the formula reader, not
  /// of the handwriting reader: they stay.
  Future<List<InkRead>> inkReads(String noteId, {String? reader}) async => [
        for (final r in await _db.query('ink_reads', where: 'note_id = ?', whereArgs: [noteId]))
          if (reader == null || sameInkReader(r['reader'] as String?, reader) || r['text'] == null || r['latex'] != null)
            (
              key: r['key'] as String,
              ids: r['ids'] as String,
              text: reader == null || sameInkReader(r['reader'] as String?, reader) ? r['text'] as String? : null,
              latex: r['latex'] as String?,
              place: r['page_index'] == null ? null : (page: r['page_index'] as int, top: (r['top'] as num? ?? 0).toDouble(), left: (r['left'] as num? ?? 0).toDouble()),
            ),
      ];

  /// The notes that have formulas read in their handwriting (or handwriting shown as text, which the person may have typed over), and those
  /// that have a recording: the others need not be asked for either.
  Future<({Set<String> formulas, Set<String> sound})> notesWithFormulasOrSound() async => (
        formulas: {for (final r in await _db.rawQuery('SELECT DISTINCT note_id AS id FROM ink_reads WHERE latex IS NOT NULL UNION SELECT id FROM notes WHERE ink_looks IS NOT NULL')) r['id'] as String},
        sound: {for (final r in await _db.rawQuery("SELECT DISTINCT note_id AS id FROM note_audio WHERE kind = 'recording'")) r['id'] as String},
      );

  /// The page (zero-based) the written document of the notes made from a PDF is on (see [documentPageOf]); one that is not in here has it
  /// on its first page. Of one note if [id] is given.
  Future<Map<String, int>> documentPages({String? id}) async {
    final out = <String, int>{};
    for (final r in await _db.query('notes', columns: ['id', 'pdf_page_count', 'native_pages', 'document_page'], where: "pdf_path IS NOT NULL AND document_text != ''${id == null ? '' : ' AND id = ?'}", whereArgs: [?id])) {
      final native = {for (final p in jsonDecode(r['native_pages'] as String? ?? '[]') as List) if (p is num) p.toInt()};
      if (native.isEmpty) continue;
      final last = native.reduce(math.max) + 1;
      final page = documentPageOf(isBlank: false, infinite: false, nativePages: native, pageCount: math.max(last, r['pdf_page_count'] as int? ?? 0), kept: r['document_page'] as int?);
      if (page != null) out[r['id'] as String] = page;
    }
    return out;
  }

  /// The formulas read in the handwriting of [noteId] whose place is known, in reading order (page, top, left): what the assistant
  /// and the search of all notes are given of them. A locked note has none.
  Future<List<({int page, double top, double left, String latex})>> inkFormulas(String noteId) async {
    final rows = await _db.query('ink_reads',
        where: "note_id = ? AND ids = '' AND latex IS NOT NULL AND latex != '' AND page_index IS NOT NULL AND note_id IN (SELECT id FROM notes WHERE lock_mode = 0)",
        whereArgs: [noteId],
        orderBy: 'page_index, top, left');
    if (rows.isEmpty) return const [];
    // (a block that is only a formula has the formula reader's reading as its text already: it is not given twice)
    final texts = {for (final t in await _db.query('ink_text', columns: ['key', 'text'], where: 'note_id = ?', whereArgs: [noteId])) t['key'] as String: (t['text'] as String).trim()};
    return [
      for (final r in rows)
        if (texts[r['key'] as String] != '\$${(r['latex'] as String).trim()}\$')
          (page: r['page_index'] as int, top: (r['top'] as num? ?? 0).toDouble(), left: (r['left'] as num? ?? 0).toDouble(), latex: r['latex'] as String),
    ];
  }

  /// Keeps [reads] of [noteId] in place of what was kept before (they are few: a note's formulas and conversions).
  /// [reader] is the tag of the reader that made the texts among them (see [sameInkReader]).
  Future<void> saveInkReads(String noteId, Iterable<InkRead> reads, {String reader = ''}) => _db.transaction((txn) => saveInkReadsIn(txn, noteId, reads, reader: reader));

  /// Like [saveInkReads] inside the transaction [txn] of the caller.
  Future<void> saveInkReadsIn(DatabaseExecutor txn, String noteId, Iterable<InkRead> reads, {String reader = ''}) async {
        final batch = txn.batch()..delete('ink_reads', where: 'note_id = ?', whereArgs: [noteId]);
        for (final r in reads) {
          batch.insert(
              'ink_reads',
              {
                'note_id': noteId, 'key': r.key, 'ids': r.ids, 'text': r.text, 'latex': r.latex, //
                'page_index': r.place?.page, 'top': r.place?.top, 'left': r.place?.left, 'reader': reader.isEmpty ? null : reader,
              },
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
  }

  /// PDF notes whose text has not been read completely yet: id, the file and the number of pages.
  Future<List<({String id, String path, int pages, NotePdfs? table})>> pdfsToRead() async {
    final rows = await _db.rawQuery('''
      SELECT n.id, n.pdf_path, n.pdf_page_count, n.pdf_files,
             (SELECT COUNT(*) FROM pdf_text t WHERE t.note_id = n.id) AS done
        FROM notes n
       WHERE n.deleted_at IS NULL AND n.lock_mode = 0 AND n.pdf_path IS NOT NULL AND COALESCE(n.pdf_page_count, 0) > 0
    ''');
    return [
      for (final r in rows)
        if ((r['done'] as int) < (r['pdf_page_count'] as int)) (id: r['id'] as String, path: r['pdf_path'] as String, pages: r['pdf_page_count'] as int, table: NotePdfs.fromJsonText(r['pdf_files'] as String?)),
    ];
  }

  /// Keeps the text of the pages of PDF note [noteId], page 0 first.
  Future<void> savePdfText(String noteId, List<String> pages) async {
    await _savePdfText(noteId, pages);
    indexVersion++;
    _noteTextVersions[noteId] = textVersionOf(noteId) + 1;
  }

  Future<void> _savePdfText(String noteId, List<String> pages) => _db.transaction((txn) async {
        await txn.delete('pdf_text', where: 'note_id = ?', whereArgs: [noteId]);
        final batch = txn.batch();
        for (var i = 0; i < pages.length; i++) {
          batch.insert('pdf_text', {'note_id': noteId, 'page_index': i, 'text': pages[i]});
        }
        await batch.commit(noResult: true);
        await reindexNoteFts(txn, noteId);
      });
}
