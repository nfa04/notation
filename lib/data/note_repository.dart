import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';

import 'package:notation_content/core/content_text.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/connector.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/bezier.dart';
import '../models/gradient.dart';
import 'package:notation_content/models/ink_link.dart';
import 'package:notation_content/models/stroke_label.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notation_content/models/page_background.dart';
import 'package:notation_content/models/page_format.dart';
import '../models/pdf_models.dart';
import 'package:notation_content/models/rich_text.dart';
import 'card_repository.dart';
import 'concept_repository.dart';
import 'locked_graphs.dart' show forgetGraphSources;
import 'content_store.dart';
import 'folder_circles.dart';
import 'knowledge_repository.dart';
import 'learning_repository.dart';
import 'link_repository.dart';
import 'lock_repository.dart';
import 'note_ai_repository.dart';
import 'property_repository.dart';
import 'note_activity.dart';
import 'cited_places_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'note_sort.dart';
import 'note_text_repository.dart';
import 'repo_changes.dart';
import 'repo_write.dart';
import 'settings_repository.dart';
import 'template_repository.dart';
import 'package:notation_content/data/point_codec.dart';
import '../util/whole_number.dart';
import '../core/quote_keys.dart';
import '../core/hlc.dart';
import 'package:notation_content/search/search_query.dart' show SearchPlace;

/// The settings of the trash: the days a note stays (0: never emptied by itself) and when it was last emptied by itself.
const trashKeepDaysKey = 'trash_keep_days';
const trashLastAutoEmptyKey = 'trash_last_auto_empty';

/// Reads and writes notes. Saving replaces a note's annotations wholesale in
/// one transaction: simple, and fast enough for a few thousand strokes.
class NoteRepository {
  final Database _db;

  /// App settings kept with the notes, and the pen palette.
  final SettingsRepository settings;

  /// Locks of notes, and which locked notes are open now.
  final LockRepository locks;

  /// Saved templates.
  final TemplateRepository templates;

  /// The words of notes, for the search and the AI.
  final NoteTextRepository text;

  /// Vectors, passages, facts and the graph made from the notes.
  final KnowledgeRepository knowledge;

  /// What the AI made of a note.
  final NoteAiRepository ai;

  /// Where the made items cite (see [CitedPlacesRepository]).
  final CitedPlacesRepository cited;

  /// The typed properties of notes (they travel inside the note's file).
  final PropertyRepository properties;

  NoteRepository(Database db)
      : _db = db,
        settings = SettingsRepository(db),
        locks = LockRepository(db),
        templates = TemplateRepository(db),
        text = NoteTextRepository(db),
        knowledge = KnowledgeRepository(db),
        ai = NoteAiRepository(db),
        cited = CitedPlacesRepository(db),
        properties = PropertyRepository(db) {
    knowledge.onChange = (id) => _db.tellWritten((changes) => _changed(changes, id));
  }

  /// The database itself, for what has to read or write every table (the whole-library backup, see `LibraryBackup`).
  Database get database => _db;

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  static String newId() {
    final r = Random.secure();
    final hex = List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    return '${_now().toRadixString(36)}-$hex';
  }

  /// Keeps what the person wrote or changed of what the AI made (see [NoteAiRepository]). It is an edit of the note, unlike something the
  /// AI just made: the note's version moves on, which is what makes the sync between the devices and the cloud folder carry it. Nothing is
  /// kept for a note that is locked and closed (its text must not lie about in the open) or that is not there.
  Future<void> keepAi(NoteAiRow row) async {
    if (!await locks.isReadable(row.noteId)) return;
    await _db.write((txn, changes) async {
      if (await txn.update('notes', {'updated_at': _now()}, where: 'id = ?', whereArgs: [row.noteId]) == 0) return false;
      await ai.put(row, txn);
      _changed(changes, row.noteId);
      return true;
    });
  }

  /// The banner image of a note (null removes it). Kept apart from [saveNote]:
  /// it is not part of what the editor autosaves.
  Future<void> setNoteThemeImage(String id, String? path, [DatabaseExecutor? within]) =>
      (within ?? _db).update('notes', {'theme_image': path, 'updated_at': _now()}, where: 'id = ?', whereArgs: [id]);

  /// Sets the dates of a note (a note put back from a lock keeps the dates it had).
  ///
  /// The dates are for showing: the sync's version of the note ([hlc]) is not an edit of the note and stays what it was (or becomes [hlc]).
  Future<void> setTimes(String id, {required DateTime created, required DateTime edited, int? hlc}) => _db.transaction((txn) async {
        final was = await txn.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [id]);
        if (was.isEmpty) return;
        await txn.update('notes', {'created_at': created.millisecondsSinceEpoch, 'updated_at': edited.millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [id]);
        // (writing the date moved the version on, as a save does: it is put back, or set)
        await txn.update('notes', {'hlc': hlc ?? (was.single['hlc'] == null ? null : wholeNumber(was.single['hlc']))}, where: 'id = ?', whereArgs: [id]);
      });

  /// The sync's version of a note (see `Hlc`), or null if there is no such note.
  Future<int?> noteHlc(String id) async {
    final rows = await _db.query('notes', columns: ['hlc', 'updated_at'], where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    return rows.single['hlc'] != null ? wholeNumber(rows.single['hlc']) : Hlc.fromMs(wholeNumber(rows.single['updated_at']));
  }

  /// When a note was made and last edited, or null if there is no such note.
  Future<({DateTime created, DateTime edited})?> noteTimes(String id) async {
    final rows = await _db.query('notes', columns: ['created_at', 'updated_at'], where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    return (
      created: DateTime.fromMillisecondsSinceEpoch(rows.single['created_at'] as int),
      edited: DateTime.fromMillisecondsSinceEpoch(rows.single['updated_at'] as int),
    );
  }

  /// Whether note [id] exists and is not in the trash.
  static Object? _decodeJson(String source) {
    try {
      return jsonDecode(source);
    } catch (_) {
      return null;
    }
  }

  Future<bool> noteExists(String id) async =>
      (await _db.query('notes', columns: ['id'], where: 'id = ? AND deleted_at IS NULL', whereArgs: [id])).isNotEmpty;

  static const _noteSummarySelect = '''
      SELECT n.id, n.title, n.updated_at, n.created_at, n.pdf_path, n.folder_id, n.favorite, n.lock_mode,
             CASE WHEN n.lock_mode = 0 THEN COALESCE(n.theme_image, f.theme_image) ELSE NULL END AS theme_image
        FROM notes n LEFT JOIN folders f ON f.id = n.folder_id
    ''';

  Future<List<NoteSummary>> listNotes() async {
    // a note without a banner of its own shows the one of its folder
    final rows = await _db.rawQuery('$_noteSummarySelect WHERE n.deleted_at IS NULL ORDER BY n.updated_at DESC');
    return [for (final r in rows) _summaryFromRow(r)];
  }

  /// Non-deleted notes matching [ids], batched in chunks of 400 to stay within SQLite's parameter limit.
  Future<List<NoteSummary>> listNotesByIds(List<String> ids) async {
    if (ids.isEmpty) return const [];
    final unique = ids.toSet().toList();
    final out = <NoteSummary>[];
    for (var i = 0; i < unique.length; i += 400) {
      final part = unique.sublist(i, min(i + 400, unique.length));
      final marks = List.filled(part.length, '?').join(',');
      final rows = await _db.rawQuery('$_noteSummarySelect WHERE n.deleted_at IS NULL AND n.id IN ($marks)', part);
      for (final r in rows) {
        out.add(_summaryFromRow(r));
      }
    }
    return out;
  }

  static NoteSummary _summaryFromRow(Map<String, Object?> r) => NoteSummary(
        id: r['id'] as String,
        title: r['title'] as String,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(r['updated_at'] as int),
        created: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
        isPdf: r['pdf_path'] != null,
        folderId: r['folder_id'] as String?,
        themeImage: r['theme_image'] as String?,
        favorite: (r['favorite'] as int) == 1,
        lockMode: r['lock_mode'] as int,
      );

  /// A page of non-deleted notes filtered and ordered to match [sortNotes].
  Future<List<NoteSummary>> listNotesPage({
    String? folderId,
    bool unfiledOnly = false,
    bool favoritesOnly = false,
    NoteKind kind = NoteKind.all,
    Set<String>? onlyIds,
    NoteSort sort = NoteSort.changed,
    bool starredFirst = true,
    int limit = 100,
    int offset = 0,
  }) async {
    if (limit <= 0) return const [];
    final safeOffset = offset < 0 ? 0 : offset;
    if (onlyIds != null && onlyIds.isEmpty) return const [];

    final whereParts = <String>['n.deleted_at IS NULL'];
    final whereArgs = <Object?>[];
    if (folderId != null) {
      whereParts.add('n.folder_id = ?');
      whereArgs.add(folderId);
    }
    if (unfiledOnly) {
      whereParts.add('n.folder_id IS NULL');
    }
    if (favoritesOnly) {
      whereParts.add('n.favorite = 1');
    }
    if (kind == NoteKind.notes) whereParts.add('n.pdf_path IS NULL');
    if (kind == NoteKind.pdfs) whereParts.add('n.pdf_path IS NOT NULL');

    // Keep within SQLite's 999 bind-parameter limit: chunk large id sets, otherwise paginate directly in SQL.
    if (onlyIds != null && onlyIds.length > 500) {
      final ids = onlyIds.toList();
      final matched = <NoteSummary>[];
      final baseWhere = whereParts.join(' AND ');
      for (var i = 0; i < ids.length; i += 500) {
        final part = ids.sublist(i, min(i + 500, ids.length));
        final marks = List.filled(part.length, '?').join(',');
        final rows = await _db.rawQuery(
          '$_noteSummarySelect WHERE $baseWhere AND n.id IN ($marks)',
          [...whereArgs, ...part],
        );
        for (final r in rows) {
          matched.add(_summaryFromRow(r));
        }
      }
      final sorted = sortNotes(matched, sort, starredFirst: starredFirst);
      if (safeOffset >= sorted.length) return const [];
      return sorted.sublist(safeOffset, min(safeOffset + limit, sorted.length));
    }

    if (onlyIds != null) {
      final marks = List.filled(onlyIds.length, '?').join(',');
      whereParts.add('n.id IN ($marks)');
      whereArgs.addAll(onlyIds);
    }

    final lockedTitle = contentTr('Locked note').toLowerCase();
    final untitledTitle = contentTr('Untitled').toLowerCase();
    const titleExpr =
        "CASE WHEN n.lock_mode != 0 THEN ? WHEN TRIM(n.title) = '' OR TRIM(n.title) = 'Untitled Note' THEN ? ELSE LOWER(n.title) END";
    final titleArgs = [lockedTitle, untitledTitle];

    final orderParts = <String>[];
    final orderArgs = <Object?>[];
    if (starredFirst) {
      orderParts.add('n.favorite DESC');
    }
    switch (sort) {
      case NoteSort.changed:
        orderParts.add('n.updated_at DESC');
      case NoteSort.oldest:
        orderParts.add('n.updated_at ASC');
      case NoteSort.created:
        orderParts.add('n.created_at DESC');
      case NoteSort.titleAscending:
        orderParts.add('$titleExpr ASC');
        orderArgs.addAll(titleArgs);
      case NoteSort.titleDescending:
        orderParts.add('$titleExpr DESC');
        orderArgs.addAll(titleArgs);
      case NoteSort.type:
        orderParts.add('(n.pdf_path IS NOT NULL) ASC');
        orderParts.add('n.updated_at DESC');
    }
    orderParts.add('$titleExpr ASC');
    orderArgs.addAll(titleArgs);
    orderParts.add('n.id ASC');

    final rows = await _db.rawQuery(
      '$_noteSummarySelect WHERE ${whereParts.join(' AND ')} ORDER BY ${orderParts.join(', ')} LIMIT ? OFFSET ?',
      [...whereArgs, ...orderArgs, limit, safeOffset],
    );
    return [for (final r in rows) _summaryFromRow(r)];
  }

  /// Counts of non-deleted notes across the sidebar pseudo-folders.
  Future<({int all, int favorites, int unfiled})> noteScopeCounts() async {
    final row = (await _db.rawQuery('''
      SELECT COUNT(*) AS all_count,
             COALESCE(SUM(CASE WHEN favorite = 1 THEN 1 ELSE 0 END), 0) AS fav_count,
             COALESCE(SUM(CASE WHEN folder_id IS NULL THEN 1 ELSE 0 END), 0) AS unfiled_count
        FROM notes
       WHERE deleted_at IS NULL
    ''')).single;
    return (
      all: wholeNumber(row['all_count']),
      favorites: wholeNumber(row['fav_count']),
      unfiled: wholeNumber(row['unfiled_count']),
    );
  }

  /// Ids of non-deleted notes directly inside [folderIds].
  Future<List<String>> noteIdsInFolders(Set<String> folderIds, {bool excludeLocked = false}) async {
    if (folderIds.isEmpty) return const [];
    final ids = folderIds.toList();
    final lockFilter = excludeLocked ? ' AND lock_mode = 0' : '';
    final out = <String>[];
    for (var i = 0; i < ids.length; i += 500) {
      final part = ids.sublist(i, min(i + 500, ids.length));
      final marks = List.filled(part.length, '?').join(',');
      final rows = await _db.rawQuery(
        'SELECT id FROM notes WHERE deleted_at IS NULL$lockFilter AND folder_id IN ($marks)',
        part,
      );
      for (final r in rows) {
        out.add(r['id'] as String);
      }
    }
    return out;
  }

  /// Stars a note, or takes the star away. (Not an edit: the note keeps its place in the list of recent ones.)
  Future<void> setFavorite(String id, bool favorite) async {
    await _db.writeRow((db, changes) async {
      await db.update('notes', {'favorite': favorite ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
      _changed(changes, id);
    });
  }

  Future<bool> isFavorite(String id) async {
    final rows = await _db.query('notes', columns: ['favorite'], where: 'id = ?', whereArgs: [id]);
    return rows.isNotEmpty && rows.single['favorite'] == 1;
  }

  final StreamController<String> _createdNotes = StreamController<String>.broadcast();

  /// The ids of notes as they are created.
  Stream<String> get created => _createdNotes.stream;

  /// A note's title and folder, or null if there is no such note.
  Future<({String title, String? folderId, String? pdfName})?> noteInfo(String id) async {
    final rows = await _db.query('notes', columns: ['title', 'folder_id', 'pdf_name'], where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    return (
      title: rows.single['title'] as String,
      folderId: rows.single['folder_id'] as String?,
      pdfName: rows.single['pdf_name'] as String?,
    );
  }

  /// Notes the user has not opened since [before] (an edit made some other way
  /// counts as an opening, and so does the note's making). Not those in the trash.
  Future<List<({String id, String title, String? folderId, String? pdfName, DateTime lastOpened})>> staleNotes(
      DateTime before) async {
    final rows = await _db.rawQuery('''
      SELECT id, title, folder_id, pdf_name,
             COALESCE(last_opened_at, updated_at, created_at) AS last_opened
        FROM notes
       WHERE deleted_at IS NULL AND COALESCE(last_opened_at, updated_at, created_at) < ?
    ''', [before.millisecondsSinceEpoch]);
    return [
      for (final r in rows)
        (
          id: r['id'] as String,
          title: r['title'] as String,
          folderId: r['folder_id'] as String?,
          pdfName: r['pdf_name'] as String?,
          lastOpened: DateTime.fromMillisecondsSinceEpoch(r['last_opened'] as int),
        ),
    ];
  }

  /// The ids of the notes, the one opened (or else edited) last first (what a quick switcher offers before anything is typed).
  Future<List<String>> recentlyOpenedIds({int limit = 200}) async {
    final rows = await _db.rawQuery('SELECT id FROM notes WHERE deleted_at IS NULL ORDER BY COALESCE(last_opened_at, updated_at, created_at) DESC LIMIT ?', [limit]);
    return [for (final r in rows) r['id'] as String];
  }

  /// Notes that the user opened now. Not an edit: `updated_at` stays.
  Future<void> markOpened(String id, {DateTime? at}) => _db.update(
        'notes',
        {'last_opened_at': (at ?? DateTime.now()).millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [id],
      );

  /// Adds (or replaces) one text box of a note without touching the rest of it,
  /// and removes the ones of the same page whose id starts with [replacePrefix].
  /// For text made by an automation while the note may be open elsewhere.
  ///
  /// It is an edit: the note's time moves on (that is its version for the sync, and what tells an editor kept out of sight to read it
  /// again) and [changes] hears of it. Not [saved]: that starts the rules that run when a note is left alone, and a rule that writes a
  /// box would start itself again.
  Future<void> putTextBox(
    String noteId,
    int page,
    TextBoxWidgetModel box, {
    String? replacePrefix,
  }) async {
    await _db.write((txn, changes) async {
      final touched = await txn.update('notes', {'updated_at': _now()}, where: 'id = ?', whereArgs: [noteId]);
      if (touched == 0) return false; // (no such note: no rows for it)
      if (replacePrefix != null) {
        final rows = await txn.query('text_boxes',
            columns: ['id'], where: 'note_id = ? AND page_index = ?', whereArgs: [noteId, page]);
        for (final r in rows) {
          final id = r['id'] as String;
          if (id.startsWith(replacePrefix)) {
            await txn.delete('text_boxes', where: 'note_id = ? AND id = ?', whereArgs: [noteId, id]);
          }
        }
      }
      final top = await txn.rawQuery('SELECT COALESCE(MAX(seq), -1) + 1 AS next FROM text_boxes WHERE note_id = ?', [noteId]);
      final seq = (top.single['next'] as int?) ?? 0;
      await txn.insert(
          'text_boxes',
          {
            'id': box.id,
            'note_id': noteId,
            'page_index': page,
            'x': box.position.dx,
            'y': box.position.dy,
            'width': box.size.width,
            'height': box.size.height,
            'font_size': box.fontSize,
            'text': box.text,
            'spans': _encodeSpans(box.attributes),
            'style': box.style.isDefault ? null : jsonEncode(box.style.toJson()),
            'seq': seq,
            'author': box.author,
            'layer': box.layer == baseLayerId ? null : box.layer,
            'grp': box.group == noGroup ? null : box.group,
            'chain_id': box.chainId,
            'chain_order': box.chainId == null ? 0 : box.chainOrder,
          },
          conflictAlgorithm: ConflictAlgorithm.replace);
      await NoteTextRepository.reindexNoteFts(txn, noteId);
      await LinkRepository.reindexNoteLinks(txn, noteId);
      _changed(changes, noteId);
      return true;
    });
  }

  Future<String> createNote({String title = '', String? folderId, String? id}) async {
    id ??= newId();
    final now = _now();
    await _db.writeRow((db, changes) async {
      await db.insert('notes', {
        'id': id,
        'title': title,
        'folder_id': folderId,
        'created_at': now,
        'updated_at': now,
      });
      if (title.isNotEmpty) await NoteTextRepository.reindexNoteFts(db, id!);
      changes.after(() => _createdNotes.add(id!));
      changes.add(RepoKind.note, [id!]);
    });
    return id;
  }

  /// When the note was last edited (not opened, not moved), or null if there is no such note.
  /// Automations use it to run only on notes that changed since they last ran.
  Future<DateTime?> noteEditedAt(String id) async {
    final rows = await _db.query('notes', columns: ['updated_at'], where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : DateTime.fromMillisecondsSinceEpoch(rows.single['updated_at'] as int);
  }

  /// The notes that lie in a folder (the trash excluded), with that folder.
  Future<List<({String id, String folderId})>> filedNotes() async {
    final rows = await _db.query('notes', columns: ['id', 'folder_id'], where: 'deleted_at IS NULL AND folder_id IS NOT NULL');
    return [for (final r in rows) (id: r['id'] as String, folderId: r['folder_id'] as String)];
  }

  /// Moves a note into [folderId], or out of all folders when null. Moving is
  /// not an edit, so `updated_at` stays as it was.
  Future<void> moveNote(String noteId, String? folderId) async {
    await _db.writeRow((db, changes) async {
      await db.update(
        'notes',
        {'folder_id': folderId},
        where: 'id = ?',
        whereArgs: [noteId],
      );
      _changed(changes, noteId);
    });
  }

  // ---- folders -------------------------------------------------------------

  /// All folders, siblings in name order.
  Future<List<FolderEntry>> listFolders() async {
    final rows = await _db.rawQuery('''
      SELECT f.id, f.parent_id, f.name, f.theme_image,
             (SELECT COUNT(*) FROM notes n
               WHERE n.folder_id = f.id AND n.deleted_at IS NULL) AS note_count
        FROM folders f
       ORDER BY f.sort_order, f.name COLLATE NOCASE
    ''');
    return [
      for (final r in rows)
        FolderEntry(
          id: r['id'] as String,
          parentId: r['parent_id'] as String?,
          name: r['name'] as String,
          noteCount: r['note_count'] as int,
          themeImage: r['theme_image'] as String?,
        ),
    ];
  }

  Future<String> createFolder(String name, {String? parentId}) async {
    final id = newId();
    final now = _now();
    await _db.writeRow((db, changes) async {
      await db.insert('folders', {
        'id': id,
        'parent_id': parentId,
        'name': name,
        'created_at': now,
        'updated_at': now,
      });
      _changed(changes, id, RepoKind.folder);
    });
    return id;
  }

  /// Sets (or with null clears) the folder's banner image path.
  Future<void> setFolderThemeImage(String id, String? path) async {
    await _db.writeRow((db, changes) async {
      await db.update(
        'folders',
        {'theme_image': path, 'updated_at': _now()},
        where: 'id = ?',
        whereArgs: [id],
      );
      _changed(changes, id, RepoKind.folder);
    });
  }

  /// Takes the text box [id] of page [page] out of note [noteId] without touching the rest of it (what an automation put there). For a
  /// note that is not open.
  Future<void> removeTextBox(String noteId, int page, String id) async {
    await _db.write((txn, changes) async {
      final n = await txn.delete('text_boxes', where: 'note_id = ? AND page_index = ? AND id = ?', whereArgs: [noteId, page, id]);
      if (n > 0) {
        await txn.update('notes', {'updated_at': _now()}, where: 'id = ?', whereArgs: [noteId]); // (an edit, as in [putTextBox])
        await NoteTextRepository.reindexNoteFts(txn, noteId);
        await LinkRepository.reindexNoteLinks(txn, noteId);
        _changed(changes, noteId);
      }
    });
  }

  /// Gives note [id] the title [title] without touching the rest of it. For a note that is not open: an open one is named through its editor.
  Future<void> renameNote(String id, String title) async {
    await _db.write((txn, changes) async {
      await txn.update('notes', {'title': title, 'updated_at': _now()}, where: 'id = ?', whereArgs: [id]);
      await NoteTextRepository.reindexNoteFts(txn, id);
      _changed(changes, id);
    });
  }

  Future<void> renameFolder(String id, String name) async {
    await _db.writeRow((db, changes) async {
      await db.update(
        'folders',
        {'name': name, 'updated_at': _now()},
        where: 'id = ?',
        whereArgs: [id],
      );
      _changed(changes, id, RepoKind.folder);
    });
  }

  /// Moves [id] under [parentId] (null = top level). Throws [ArgumentError]
  /// if that would put a folder inside itself or one of its own subfolders.
  Future<void> moveFolder(String id, String? parentId) async {
    final seen = <String>{};
    for (String? p = parentId; p != null && seen.add(p);) {
      if (p == id) throw ArgumentError('a folder cannot be moved into itself');
      final rows = await _db.query('folders', columns: ['parent_id'], where: 'id = ?', whereArgs: [p]);
      p = rows.isEmpty ? null : rows.single['parent_id'] as String?;
    }
    await _db.writeRow((db, changes) async {
      await db.update(
        'folders',
        {'parent_id': parentId, 'updated_at': _now()},
        where: 'id = ?',
        whereArgs: [id],
      );
      _changed(changes, id, RepoKind.folder);
    });
  }

  /// Puts at the top level what [folderCuts] says, as a change made now, so that every device gets the same tree. To be run after a sync
  /// took folders in, and at the start (for a library that has a circle from before). Gives how many folders were moved.
  Future<int> cutFolderCircles() async {
    final cuts = await _db.write((txn, changes) async {
      final rows = await txn.query('folders', columns: ['id', 'parent_id', 'updated_at']);
      final cuts = folderCuts({for (final r in rows) r['id'] as String: r['parent_id'] as String?});
      for (final r in rows) {
        if (!cuts.contains(r['id'])) continue;
        await txn.update('folders', {'parent_id': null, 'updated_at': max(_now(), (r['updated_at'] as int) + 1)}, where: 'id = ?', whereArgs: [r['id']]);
      }
      for (final id in cuts) {
        _changed(changes, id, RepoKind.folder);
      }
      return cuts;
    });
    return cuts.length;
  }

  /// Deletes the folder and its subfolders; the notes inside are kept and end
  /// up in no folder. [deletedAt]: when it was deleted, if that was somewhere else and this is the news of it (see [_tombstone]).
  Future<void> deleteFolder(String id, {int? deletedAt}) async {
    // (the folders, saved_graphs cleanup and their tombstones in one go: a folder that went without its tombstone would come back from the other devices)
    final images = await _db.write((txn, changes) async {
      final rows = await txn.query('folders', columns: ['id', 'parent_id', 'theme_image']);
      final gone = <String>{id};
      for (var grew = true; grew;) {
        grew = false;
        for (final r in rows) {
          final fid = r['id'] as String;
          final pid = r['parent_id'] as String?;
          if (pid != null && gone.contains(pid) && gone.add(fid)) grew = true;
        }
      }
      final images = <String>[
        for (final r in rows)
          if (gone.contains(r['id']) && r['theme_image'] is String && (r['theme_image'] as String).isNotEmpty) r['theme_image'] as String,
      ];
      await txn.delete('folders', where: 'id = ?', whereArgs: [id]);
      final goneList = gone.toList();
      for (var i = 0; i < goneList.length; i += 400) {
        final part = goneList.sublist(i, min(i + 400, goneList.length));
        final marks = List.filled(part.length, '?').join(',');
        await txn.rawUpdate('UPDATE saved_graphs SET folder_id = NULL WHERE folder_id IN ($marks)', part);
      }
      for (final g in gone) {
        await _tombstone(txn, 'folder', g, deletedAt);
      }
      _changed(changes, id, RepoKind.folder);
      changes.add(RepoKind.note); // (the notes in it moved up)
      return images;
    });
    for (final path in images) {
      await File(path).delete().catchError((Object _) => File(path)); // (waited for: a caller that goes on at once finds the pictures gone)
    }
  }

  /// Remembers that a note or folder was deleted for good, so that the other devices of the profile delete it too. It says when: a
  /// note or folder changed later than that is not deleted by it. Told by another device that deleted it, it is the time that device
  /// put there ([at]), not now: a change made elsewhere between the two must not look as if it came before the deletion. A time that is
  /// there already is only moved on, never back.
  Future<void> _tombstone(DatabaseExecutor db, String kind, String id, [int? at]) async {
    final when = at ?? _now();
    final rows = await db.query('sync_tombstones', columns: ['deleted_at'], where: 'kind = ? AND id = ?', whereArgs: [kind, id]);
    if (rows.isNotEmpty && (rows.single['deleted_at'] as int) >= when) return;
    await db.insert('sync_tombstones', {'kind': kind, 'id': id, 'deleted_at': when}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// The time that deleting the note [row] (its `deleted_at` and `hlc`), which is in the trash, for good counts from: that it was thrown
  /// away, and not that the trash was emptied. What was done to the note elsewhere in between - it was brought back - is then the later.
  /// It is never before the version that is here, or the other devices would keep theirs.
  static int _deletionOf(Map<String, Object?> row) {
    final version = row['hlc'] == null ? 0 : Hlc.ms(wholeNumber(row['hlc'])) + 1;
    return max(row['deleted_at'] as int, version);
  }

  /// The time of a deletion made now of a note that is not in the trash: a note changed in this very millisecond was changed before it.
  static int _afterLastChange(Map<String, Object?>? row) {
    final now = _now();
    return row?['hlc'] != null && Hlc.ms(wholeNumber(row!['hlc'])) == now ? now + 1 : now;
  }

  /// How far back a deletion may be dated (see [_deletionOf]): the sync forgets deletions after `SyncPeers.forgetAfter`, and the other
  /// devices have to hear of this one before.
  static const _oldestDeletion = Duration(days: 60);

  /// Puts the note in the trash (it can be brought back until the trash is emptied, see [purgeTrash]).
  Future<void> trashNote(String id) async {
    await _db.write((txn, changes) async {
      await txn.update('notes', {'deleted_at': _now()}, where: 'id = ? AND deleted_at IS NULL', whereArgs: [id]);
      await NoteTextRepository.deleteNoteFts(txn, id);
      await LinkRepository.deleteNoteLinks(txn, id);
      _changed(changes, id);
    });
  }

  /// Brings the note back from the trash. Its version moves on past the time it was put there (the time it was edited stays), so that
  /// another device that empties its trash without having heard of this does not delete it (see [_deletionOf]).
  Future<void> restoreNote(String id) async {
    await _db.write((txn, changes) async {
      final row = (await txn.query('notes', columns: ['deleted_at', 'hlc'], where: 'id = ?', whereArgs: [id])).firstOrNull;
      await txn.update('notes', {'deleted_at': null, if (row?['deleted_at'] != null) 'hlc': Hlc.tick(Hlc.fromMs(_deletionOf(row!)))}, where: 'id = ?', whereArgs: [id]);
      await NoteTextRepository.reindexNoteFts(txn, id);
      await LinkRepository.reindexNoteLinks(txn, id);
      _changed(changes, id);
    });
  }

  /// The notes in the trash, the last thrown away first.
  Future<List<TrashedNote>> listTrash() async {
    final rows = await _db.query('notes',
        columns: ['id', 'title', 'deleted_at', 'pdf_path', 'lock_mode'], where: 'deleted_at IS NOT NULL', orderBy: 'deleted_at DESC');
    return [
      for (final r in rows)
        TrashedNote(
          id: r['id'] as String,
          title: r['title'] as String,
          deletedAt: DateTime.fromMillisecondsSinceEpoch(r['deleted_at'] as int),
          isPdf: r['pdf_path'] != null,
          lockMode: r['lock_mode'] as int,
        ),
    ];
  }

  /// Deletes for good what has lain in the trash for longer than [keep] (everything when [keep] is null).
  Future<int> purgeTrash({Duration? keep = const Duration(days: 30), DateTime? now}) async {
    final rows = keep == null
        ? await _db.query('notes', columns: ['id'], where: 'deleted_at IS NOT NULL')
        : await _db.query('notes',
            columns: ['id'], where: 'deleted_at IS NOT NULL AND deleted_at <= ?', whereArgs: [(now ?? DateTime.now()).subtract(keep).millisecondsSinceEpoch]);
    for (final r in rows) {
      await deleteNote(r['id'] as String);
    }
    return rows.length;
  }

  /// How many days a note stays in the trash before it is deleted for good (0: never), a setting; 30 when none was chosen.
  Future<int> trashKeepDays() async {
    final v = int.tryParse(await settings.get(trashKeepDaysKey) ?? '');
    return v == null || v < 0 ? 30 : v;
  }

  /// Empties the trash of what lay in it for longer than the setting says, at most once a day (so a start-up does not read the trash every
  /// time). It goes through [purgeTrash] and so [deleteNote]: the tombstones are written and the other devices delete the notes too.
  /// Returns how many notes were deleted.
  Future<int> autoEmptyTrash({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final days = await trashKeepDays();
    if (days == 0) return 0;
    final last = int.tryParse(await settings.get(trashLastAutoEmptyKey) ?? '');
    if (last != null && at.millisecondsSinceEpoch - last < const Duration(days: 1).inMilliseconds && at.millisecondsSinceEpoch >= last) return 0;
    await settings.set(trashLastAutoEmptyKey, '${at.millisecondsSinceEpoch}');
    return purgeTrash(keep: Duration(days: days), now: at);
  }

  static Future<bool> _hasTable(DatabaseExecutor db, String table) async =>
      (await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [table])).isNotEmpty;

  /// Deletes the note for good, with all it holds. [deletedAt]: when it was deleted, if that was on another device and this is the
  /// news of it (see [_tombstone]).
  Future<void> deleteNote(String id, {int? deletedAt}) async {
    // (the note, its study/aux rows and its tombstone in one go: a note that went without its tombstone would come back from the other devices)
    final result = await _db.write((txn, changes) async {
      final rows = await txn.query('notes', columns: ['theme_image', 'deleted_at', 'hlc'], where: 'id = ?', whereArgs: [id]);
      final trashed = rows.isNotEmpty && rows.single['deleted_at'] != null;
      final at = deletedAt ?? (trashed ? max(_deletionOf(rows.single), _now() - _oldestDeletion.inMilliseconds) : _afterLastChange(rows.firstOrNull));
      String? dataSha;
      final lockCols = await txn.rawQuery('PRAGMA table_info(note_locks)');
      if (lockCols.any((c) => c['name'] == 'data_sha')) {
        final lockRows = await txn.query('note_locks', columns: ['data_sha'], where: 'note_id = ?', whereArgs: [id]);
        if (lockRows.isNotEmpty) dataSha = lockRows.single['data_sha'] as String?;
      }
      await NoteTextRepository.deleteNoteFts(txn, id);
      await LinkRepository.deleteNoteLinks(txn, id);
      if (await _hasTable(txn, 'note_links')) {
        await txn.delete('note_links', where: 'target_id = ?', whereArgs: [id]);
      }
      await txn.delete('notes', where: 'id = ?', whereArgs: [id]);
      // (the concepts read from it went with it; the answers about which names are one concept hold names too)
      if (await _hasTable(txn, 'concept_same')) await ConceptRepository.forgetUnusedNames(txn);
      await forgetGraphSources(txn, {id}, gone: true);
      if (await _hasTable(txn, 'cited_places')) {
        await txn.delete('cited_places', where: 'note_id = ?', whereArgs: [id]);
      }
      if (await _hasTable(txn, 'sync_marks')) {
        await txn.delete('sync_marks', where: "kind = 'note' AND id = ?", whereArgs: [id]);
      }
      if (await _hasTable(txn, 'sync_digest')) {
        await txn.delete('sync_digest', where: 'id = ?', whereArgs: [id]);
      }
      // (what quizzes showed of it goes with it; the note's tombstone keeps the other devices from bringing it back, see MasterySync)
      final goneMastery = await txn.delete('mastery_log', where: 'note_id = ?', whereArgs: [id]) > 0;
      await txn.delete('page_moves', where: 'note_id = ?', whereArgs: [id]);
      await txn.delete('reminders', where: 'kind = ? AND ref_id = ?', whereArgs: ['note', id]);
      await txn.delete('locked_study', where: 'note_id = ?', whereArgs: [id]);
      await txn.delete(
        'settings',
        where: 'key IN (?, ?, ?, ?, ?)',
        whereArgs: ['assistant_chat:$id', 'hidden_study:$id', 'tutor_on:$id', 'note_page_$id', 'note_mode_$id'],
      );
      // (and the words of it that were kept about quotes)
      final typed = '$quoteTextPrefix$id/';
      await txn.delete('settings', where: 'key = ? OR substr(key, 1, ?) = ?', whereArgs: ['$quoteHeadingsPrefix$id', typed.length, typed]);
      await LearningRepository.forgetCoach(txn, id);
      await txn.delete('sync_stubs', where: 'id = ?', whereArgs: [id]);
      final pendingBlobs = <String>[];
      final study = await _forgetStudy(id, txn, pendingBlobs);
      await _tombstone(txn, 'note', id, at);
      _changed(changes, id);
      return (
        image: rows.isEmpty ? null : rows.single['theme_image'] as String?,
        dataSha: dataSha,
        goneMastery: goneMastery,
        cardsRemoved: study.cardsRemoved,
        groups: study.groups,
        pendingBlobs: pendingBlobs,
      );
    });
    locks.hidden.announce(); // (a conversation may hold a placeholder for what drew on it)
    if (result.goneMastery) masteryChangedElsewhere();
    if (result.cardsRemoved) cardsChangedElsewhere();
    if (result.groups.isNotEmpty) LearningRepository.announce(_db, result.groups);
    // (the pictures of answers that were written to quizzes that went with the note)
    if (result.groups.isNotEmpty) await CardRepository.prunePicturesIn(_db);
    if (result.dataSha != null) await BlobColumn.release(_db, ContentStore.shared, result.dataSha);
    for (final sha in result.pendingBlobs) {
      await BlobColumn.release(_db, ContentStore.shared, sha);
    }
    if (result.image != null) {
      File(result.image!).delete().catchError((Object _) => File(result.image!)); // already gone is fine
    }
  }

  late final CardRepository _cards = CardRepository(_db);

  /// Takes the flashcards made from the note [id] (with their answers, and the pictures nothing else shows) and the saved quizzes that are
  /// only about it. The cards get their tombstones (see `CardSync`), the quizzes are marked removed (see `LearningSync`), so the other devices
  /// let them go too. Cards of other sources (Anki decks, hand decks, the graph) are kept. Only a note deleted for good gets here, never one in the trash.
  Future<({bool cardsRemoved, Set<String> groups})> _forgetStudy(String id, Transaction txn, List<String> pendingBlobs) async {
    final cards = [for (final r in await txn.query('review_cards', columns: ['id'], where: 'source = ?', whereArgs: [id])) r['id'] as String];
    final announcedGroups = <String>{};
    if (cards.isNotEmpty) {
      for (var i = 0; i < cards.length; i += 400) {
        final part = cards.sublist(i, min(i + 400, cards.length));
        await txn.delete('card_meta', where: 'card_id IN (${List.filled(part.length, '?').join(',')})', whereArgs: part);
      }
      for (final c in cards) {
        announcedGroups.add(LearningRepository.cardGroup(c));
      }
      await _cards.removeAll(cards, within: txn, pendingBlobReleases: pendingBlobs);
    }
    // quizzes whose every question is about this note (a quiz over several notes stays; its questions just point at nothing)
    final groups = <String>{};
    // what was made from several notes: what is kept with this one, and what was made from it alone; and the lines of exam sheets
    // that were taken from it
    for (final r in await txn.query('learning_items', columns: ['id', 'grp', 'kind', 'hlc', 'data'], where: "removed = 0 AND ((grp >= 'mc:' AND grp < 'mc;') OR (grp >= 'mn:' AND grp < 'mn;') OR (grp >= 'xs:' AND grp < 'xs;'))")) {
      final data = LearningRepository.decodeData(r['data']);
      final cites = CitedPlace.listFrom(data['cites']);
      final line = (r['grp'] as String).startsWith(LearningRepository.examSheetPrefix) && data['noteId'] == id;
      if (!line && r['grp'] != '${LearningRepository.noteMadePrefix}$id' && !(cites.isNotEmpty && cites.every((c) => c.noteId == id))) continue;
      final hlc = Hlc.tick(wholeNumber(r['hlc']));
      // (an update, not a row written over another: the trigger takes away what it cited)
      await txn.update('learning_items', {'data': '{}', 'hlc': hlc, 'updated_at': Hlc.ms(hlc), 'removed': 1}, where: 'id = ?', whereArgs: [r['id']]);
      announcedGroups.add(r['grp'] as String);
    }
    for (final r in await txn.query('learning_items', columns: ['grp', 'data'], where: "kind = 'question' AND removed = 0 AND data LIKE ?", whereArgs: ['%${id.replaceAll('%', '').replaceAll('_', '')}%'])) {
      try {
        if ((jsonDecode(r['data'] as String) as Map)['noteId'] == id) groups.add(r['grp'] as String);
      } catch (_) {}
    }
    for (final g in groups) {
      final others = await txn.query('learning_items', columns: ['data'], where: "grp = ? AND kind = 'question' AND removed = 0", whereArgs: [g]);
      final only = others.every((r) {
        try {
          return (jsonDecode(r['data'] as String) as Map)['noteId'] == id;
        } catch (_) {
          return false;
        }
      });
      if (only) {
        for (final r in await txn.query('learning_items', columns: ['id', 'grp', 'kind', 'hlc'], where: 'grp = ? AND removed = 0', whereArgs: [g])) {
          final hlc = Hlc.tick(wholeNumber(r['hlc']));
          await txn.insert(
            'learning_items',
            {'id': r['id'], 'grp': r['grp'], 'kind': r['kind'], 'data': '{}', 'hlc': hlc, 'updated_at': Hlc.ms(hlc), 'removed': 1},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          await txn.delete('cited_places', where: "made_kind = 'quiz' AND made_id = ?", whereArgs: [r['id']]);
          announcedGroups.add(r['grp'] as String);
        }
      }
    }
    return (cardsRemoved: cards.isNotEmpty, groups: announcedGroups);
  }

  /// The note with all its annotations, or null if it does not exist.
  ///
  /// Its tables are read in one batch, which SQLite runs as one transaction: a save that came in between the strokes and the text boxes
  /// would otherwise give a note that was never stored (the sync reads notes while the editor saves them). One batch is also one trip to
  /// the database instead of six.
  Future<NoteData?> loadNote(String id) async {
    final read = _db.batch()
      ..query('notes', where: 'id = ?', whereArgs: [id])
      ..rawQuery('SELECT theme_image FROM folders WHERE id = (SELECT folder_id FROM notes WHERE id = ?)', [id])
      ..query('strokes', where: 'note_id = ?', whereArgs: [id], orderBy: 'id')
      ..query('text_boxes', where: 'note_id = ?', whereArgs: [id], orderBy: 'seq')
      ..query('images', where: 'note_id = ?', whereArgs: [id], orderBy: 'seq')
      ..query('highlights', where: 'note_id = ?', whereArgs: [id], orderBy: 'id');
    final results = [for (final r in await read.commit()) (r as List).cast<Map<String, Object?>>()];
    final rows = results[0];
    if (rows.isEmpty) return null;
    final r = rows.single;
    final folderImage = results[1].map((f) => f['theme_image'] as String?).firstOrNull;

    final note = NoteData(
      id: id,
      title: r['title'] as String,
      background: PageBackground.stored(r['paper'], r['background']),
      pageFormat: PageFormat.values.firstWhere(
        (f) => f.name == r['page_format'],
        orElse: () => PageFormat.a4,
      ),
      landscape: (r['landscape'] as int? ?? 0) != 0,
      themeImage: r['theme_image'] as String?,
      folderThemeImage: folderImage,
      lockMode: r['lock_mode'] as int? ?? 0,
      marginLeft: (r['margin_left'] as num?)?.toDouble() ?? 56,
      marginRight: (r['margin_right'] as num?)?.toDouble() ?? 56,
      marginTop: (r['margin_top'] as num?)?.toDouble() ?? 56,
      marginBottom: (r['margin_bottom'] as num?)?.toDouble() ?? 56,
      documentText: r['document_text'] as String,
      documentSpans: _decodeSpans(r['document_spans'] as String),
      pdfName: r['pdf_name'] as String?,
      pdfPath: r['pdf_path'] as String?,
      pdfSha256: r['pdf_sha256'] as String?,
      pdfPageCount: r['pdf_page_count'] as int?,
      pdfs: NotePdfs.fromJsonText(r['pdf_files'] as String?),
      nativePages: _decodePages(r['native_pages'] as String?),
      documentPage: r['document_page'] as int?,
      layers: LayerStack.fromJsonText(r['layers'] as String?),
      formValues: decodeFormValues(r['form_values'] as String?),
      inkLooks: inkLooksFromJson(r['ink_looks'] as String?),
    );

    for (final s in results[2]) {
      final stroke = DrawingStroke(
        id: s['uid'] as String?,
        color: Color(s['color'] as int),
        width: realNumber(s['width']),
        points: StrokePoints.owning(decodePoints(s['points'] as Uint8List)),
        author: s['author'] as String?,
        dash: StrokeDash.byIndex(s['dash'] as int?),
        fill: s['fill'] == null ? null : Color(s['fill'] as int),
        brush: (s['brush'] as String?) ?? penBrushId,
        layer: (s['layer'] as String?) ?? baseLayerId,
        link: StrokeLink.decode(s['link'] as String?),
        group: (s['grp'] as String?) ?? noGroup,
        curve: CurvedPath.decode(s['curve'] as String?),
        gradient: FillGradient.decode(s['gradient'] as String?),
        label: StrokeLabel.decode(s['label'] as String?),
        inkLink: InkLink.decode(s['ink_link'] as String?),
        synthetic: wholeNumber(s['synthetic']) == 1,
      );
      final pressure = s['pressure'] as Uint8List?;
      if (pressure != null && pressure.length == stroke.points.length) stroke.pressures = List.of(pressure);
      // a stroke from before strokes had ids got one just now: a stamp that never matches has it written at the next save
      _stored[stroke] = _StoredStroke(id, s['id'] as int, s['page_index'] as int, s['uid'] == null ? -1 : stroke.stamp);
      note.strokes.putIfAbsent(s['page_index'] as int, () => []).add(stroke);
    }

    for (final b in results[3]) {
      final box = TextBoxWidgetModel(
        id: b['id'] as String,
        position: Offset(realNumber(b['x']), realNumber(b['y'])),
        // notes from before boxes could be resized all say 140, which was never a choice
        size: Size(realNumber(b['width']), (realNumber(b['height'])) == 140 ? 0 : realNumber(b['height'])),
        initialText: b['text'] as String,
        fontSize: realNumber(b['font_size']),
        style: b['style'] == null ? TextBoxStyle.defaults : TextBoxStyle.fromJson(_decodeJson(b['style'] as String)),
        author: b['author'] as String?,
        layer: (b['layer'] as String?) ?? baseLayerId,
        group: (b['grp'] as String?) ?? noGroup,
        chainId: b['chain_id'] as String?,
        chainOrder: b['chain_id'] == null ? 0 : wholeNumber(b['chain_order']),
      );
      box.attributes.addAll(_decodeSpans(b['spans'] as String));
      note.textBoxes.putIfAbsent(b['page_index'] as int, () => []).add(box);
    }

    for (final m in results[4]) {
      note.images.putIfAbsent(m['page_index'] as int, () => []).add(ImageItem(
            id: m['id'] as String,
            path: m['path'] as String,
            position: Offset(realNumber(m['x']), realNumber(m['y'])),
            size: Size(realNumber(m['width']), realNumber(m['height'])),
            author: m['author'] as String?,
            layer: (m['layer'] as String?) ?? baseLayerId,
            group: (m['grp'] as String?) ?? noGroup,
          ));
    }

    for (final h in results[5]) {
      note.highlights.putIfAbsent(h['page_index'] as int, () => []).add(PdfHighlight(
            id: h['uid'] as String?,
            rect: Rect.fromLTRB(realNumber(h['left']), realNumber(h['top']),
                realNumber(h['right']), realNumber(h['bottom'])),
            color: Color(h['color'] as int),
            commentBox: h['comment_box'] as String?,
            author: h['author'] as String?,
          ));
    }
    _hold(note);
    return note;
  }

  /// What each note held when it was last loaded or saved here, to tell at the next save what the save added. A note that was not
  /// loaded since the app started has no entry: its first save adds nothing (there is nothing to compare with).
  final _held = <String, NoteHeld>{};
  final _lastSavedUpdatedAt = <String, int>{};

  /// The `updated_at` millisecond timestamp committed by the most recent [saveNote] / [saveNoteIn] for [noteId], if still cached.
  int? lastSavedUpdatedAt(String noteId) => _lastSavedUpdatedAt[noteId];

  void _rememberSavedUpdatedAt(String noteId, int updatedAt) {
    _lastSavedUpdatedAt.remove(noteId);
    _lastSavedUpdatedAt[noteId] = updatedAt;
    if (_lastSavedUpdatedAt.length > 200) _lastSavedUpdatedAt.remove(_lastSavedUpdatedAt.keys.first);
  }

  void _hold(NoteData note) {
    _held.remove(note.id);
    _held[note.id] = NoteHeld.of(note);
    if (_held.length > 100) _held.remove(_held.keys.first);
  }

  final StreamController<NoteActivity> _activity = StreamController<NoteActivity>.broadcast();

  /// What saves added to notes: pages that got something on them, highlights, links to other notes (see [NoteActivity]).
  Stream<NoteActivity> get activity => _activity.stream;

  /// Which row each stroke object was last written to (or read from), so that a save writes
  /// only the strokes that are new or changed instead of all of them.
  final Expando<_StoredStroke> _stored = Expando('stored strokes');

  /// Writes the note. The note row is written each time; its strokes, text boxes, pictures
  /// and highlights only where they differ from what is stored: new ones are added, changed
  /// ones updated, removed ones deleted. What is stored is read from the database, as another
  /// writer may have changed it since the note was loaded.
  ///
  /// When [expectedUpdatedAt] is provided, the update is guarded by `updated_at = expectedUpdatedAt`;
  /// if another writer updated the note in the meantime, [onConflict] is invoked and the write
  /// returns early without touching child tables or indexes.
  Future<void> saveNote(NoteData n, {int? expectedUpdatedAt, void Function()? onConflict}) async {
    final written = <(DrawingStroke, _StoredStroke)>[];
    final result = await _db.transaction((txn) => _writeNote(txn, n, written, expectedUpdatedAt: expectedUpdatedAt));
    if (result.status == _WriteResult.conflict) {
      onConflict?.call();
      return;
    }
    if (result.status == _WriteResult.missing) return;
    _savedAfterCommit(n, written, result.updatedAt);
    // (a locked note that is open: its encrypted copy is written again, so that it is current if the app stops)
    if (locks.unlocked.contains(n.id)) await locks.afterSave?.call(n.id);
  }

  /// Runs [action] in one transaction (all its writes happen or none do).
  Future<T> inTransaction<T>(Future<T> Function(Transaction txn, Changes changes) action) => _db.write(action);

  /// Like [saveNote], but inside the transaction [txn] of the caller, who writes other rows in it too. Returns what is to be run once the
  /// transaction has committed (tells the screens that the note is saved); never run it if the transaction fails.
  Future<void Function()> saveNoteIn(Transaction txn, NoteData n, {int? expectedUpdatedAt, void Function()? onConflict}) async {
    final written = <(DrawingStroke, _StoredStroke)>[];
    final result = await _writeNote(txn, n, written, expectedUpdatedAt: expectedUpdatedAt);
    if (result.status == _WriteResult.conflict) {
      onConflict?.call();
      return () {};
    }
    if (result.status == _WriteResult.missing) return () {};
    return () => _savedAfterCommit(n, written, result.updatedAt);
  }

  /// The paths of the files the rows of note [id] point to: its PDFs, its pictures and its banner.
  Future<Set<String>> filesOf(String id, [DatabaseExecutor? within]) async {
    final db = within ?? _db;
    final paths = <String>{};
    final row = (await db.query('notes', columns: ['pdf_path', 'pdf_files', 'theme_image'], where: 'id = ?', whereArgs: [id])).firstOrNull;
    if (row != null) {
      if (row['pdf_path'] != null) paths.add(row['pdf_path'] as String);
      if (row['theme_image'] != null) paths.add(row['theme_image'] as String);
      for (final f in NotePdfs.fromJsonText(row['pdf_files'] as String?)?.files ?? const <NotePdf>[]) {
        paths.add(f.path);
      }
    }
    for (final r in await db.query('images', columns: ['path'], where: 'note_id = ?', whereArgs: [id])) {
      paths.add(r['path'] as String);
    }
    return paths;
  }

  /// The PDF files of note [id] (name as imported, path of the stored copy), in the order of the note.
  Future<List<({String name, String path})>> pdfFilesOf(String id) async {
    final row = (await _db.query('notes', columns: ['pdf_name', 'pdf_path', 'pdf_files'], where: 'id = ?', whereArgs: [id])).firstOrNull;
    if (row == null) return const [];
    final files = NotePdfs.fromJsonText(row['pdf_files'] as String?)?.files;
    if (files != null && files.isNotEmpty) return [for (final f in files) (name: f.name, path: f.path)];
    final path = row['pdf_path'] as String?;
    return path == null ? const [] : [(name: (row['pdf_name'] as String?) ?? 'document.pdf', path: path)];
  }

  static final _documentImage = RegExp(r'\(image:([^)\s]+)\)');

  /// Whether any note row points to the file [path] (a picture or PDF file is never deleted while one does).
  Future<bool> fileInUse(String path) async {
    if ((await _db.query('notes', columns: ['id'], where: 'pdf_path = ? OR theme_image = ?', whereArgs: [path, path], limit: 1)).isNotEmpty) return true;
    for (final r in await _db.query('notes', columns: ['pdf_files'], where: 'pdf_files IS NOT NULL')) {
      if (NotePdfs.fromJsonText(r['pdf_files'] as String?)?.files.any((f) => f.path == path) ?? false) return true;
    }
    if ((await _db.query('images', columns: ['id'], where: 'path = ?', whereArgs: [path], limit: 1)).isNotEmpty) return true;
    final name = p.basename(path);
    if (name.isNotEmpty) {
      for (final r in await _db.rawQuery("SELECT document_text FROM notes WHERE instr(document_text, 'image:') > 0 AND instr(document_text, ?) > 0", [name])) {
        for (final m in _documentImage.allMatches(r['document_text'] as String)) {
          if (p.basename(m.group(1)!) == name) return true;
        }
      }
    }
    return false;
  }

  static bool _sameTextList(List<(int, String)> a, List<(int, String)> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].$1 != b[i].$1 || a[i].$2 != b[i].$2) return false;
    }
    return true;
  }

  Future<({_WriteResult status, int updatedAt})> _writeNote(DatabaseExecutor txn, NoteData n, List<(DrawingStroke, _StoredStroke)> written, {int? expectedUpdatedAt}) async {
    {
      final updatedAt = _now();
      final newInkLooks = encodeInkLooks(n.inkLooks);
      final newPdfFiles = n.pdfs?.toJsonText();
      final before = (await txn.query(
        'notes',
        columns: ['title', 'pdf_name', 'document_text', 'ink_looks', 'pdf_files', 'pdf_sha256'],
        where: 'id = ?',
        whereArgs: [n.id],
      )).firstOrNull;
      final updated = await txn.update(
        'notes',
        {
          'title': n.title,
          'background': n.background.legacyName,
          'paper': n.background.paperName,
          'layers': n.layers.toJsonText(),
          'page_format': n.pageFormat.name,
          'landscape': n.landscape ? 1 : 0,
          'margin_left': n.marginLeft,
          'margin_right': n.marginRight,
          'margin_top': n.marginTop,
          'margin_bottom': n.marginBottom,
          'document_text': n.documentText,
          'document_spans': _encodeSpans(n.documentSpans),
          'pdf_name': n.pdfName,
          'pdf_path': n.pdfPath,
          'pdf_sha256': n.pdfSha256,
          'pdf_page_count': n.pdfPageCount,
          'pdf_files': newPdfFiles,
          'native_pages': jsonEncode((n.nativePages.toList()..sort())),
          'document_page': n.documentPage,
          'form_values': encodeFormValues(n.formValues),
          'ink_looks': newInkLooks,
          'updated_at': updatedAt,
        },
        where: expectedUpdatedAt == null ? 'id = ?' : 'id = ? AND updated_at = ?',
        whereArgs: expectedUpdatedAt == null ? [n.id] : [n.id, expectedUpdatedAt],
      );
      if (updated == 0) {
        if (expectedUpdatedAt != null) {
          final exists = (await txn.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [n.id])).isNotEmpty;
          if (exists) return (status: _WriteResult.conflict, updatedAt: updatedAt);
        }
        return (status: _WriteResult.missing, updatedAt: updatedAt); // deleted meanwhile: do not resurrect its rows
      }
      // (the text read from the pages of the PDFs is by page: when the files or the order of their pages changed it is read again)
      // (and of the one PDF of a note: replaced slides must not leave the old words behind)
      final pdfCleared = before?['pdf_files'] != newPdfFiles || before?['pdf_sha256'] != n.pdfSha256;
      if (pdfCleared) await txn.delete('pdf_text', where: 'note_id = ?', whereArgs: [n.id]);

      final storedBoxes = await txn.query('text_boxes', where: 'note_id = ?', whereArgs: [n.id], orderBy: 'page_index, seq');
      final beforeBoxes = [
        for (final r in storedBoxes)
          if ((r['text'] as String).isNotEmpty) (r['page_index'] as int, r['text'] as String),
      ];
      final afterBoxes = <(int, String)>[];
      final boxPages = n.textBoxes.keys.toList()..sort();
      for (final page in boxPages) {
        for (final b in n.textBoxes[page]!) {
          if (b.text.isNotEmpty) afterBoxes.add((page, b.text));
        }
      }
      final textBoxesChanged = !_sameTextList(beforeBoxes, afterBoxes);

      final beforeInkLinks = {
        for (final r in await txn.query('strokes', columns: ['page_index', 'ink_link'], where: 'note_id = ? AND ink_link IS NOT NULL', whereArgs: [n.id]))
          (r['page_index'] as int, r['ink_link'] as String),
      };
      final afterInkLinks = <(int, String)>{};
      n.strokes.forEach((page, list) {
        for (final s in list) {
          if (s.points.length < 2 || s.inkLink == null) continue;
          afterInkLinks.add((page, s.inkLink!.encode()));
        }
      });
      final inkLinksChanged = beforeInkLinks.length != afterInkLinks.length || !beforeInkLinks.containsAll(afterInkLinks);

      // ---- strokes: what is there, then what differs. Everything about a stroke that gets
      // written (its bytes and its stamp) is taken in one go, after the reading and before the
      // writing: a stroke that changes while the writing waits is written as it was, and
      // is seen as changed by the next save.
      final existing = {
        for (final r in await txn.query('strokes', columns: ['id'], where: 'note_id = ?', whereArgs: [n.id])) r['id'] as int,
      };
      final keep = <int>{};
      final changed = <_StrokeWrite>[];
      final added = <_StrokeWrite>[];
      var inOrder = true;
      n.strokes.forEach((page, list) {
        var lastRow = -1;
        var sawNew = false;
        for (final s in list) {
          if (s.points.length < 2) continue; // a tap that never became a line
          final was = _stored[s];
          final stamp = s.stamp;
          if (was != null && was.noteId == n.id && was.page == page && existing.contains(was.rowId) && keep.add(was.rowId)) {
            // rows are read back in the order they were made: a stroke that went back in the
            // middle of a list (an undone erase) does not keep its place, so the note is rewritten
            if (sawNew || was.rowId < lastRow) inOrder = false;
            lastRow = was.rowId;
            if (was.stamp != stamp) changed.add(_StrokeWrite(s, page, stamp, was.rowId));
          } else {
            sawNew = true;
            added.add(_StrokeWrite(s, page, stamp));
          }
        }
      });
      if (!inOrder) {
        // all of them again, in order
        keep.clear();
        changed.clear();
        added.clear();
        n.strokes.forEach((page, list) {
          for (final s in list) {
            if (s.points.length >= 2) added.add(_StrokeWrite(s, page, s.stamp));
          }
        });
      }

      final gone = existing.difference(keep);
      if (gone.isNotEmpty) {
        final batch = txn.batch();
        for (final id in gone) {
          batch.delete('strokes', where: 'id = ?', whereArgs: [id]);
        }
        await batch.commit(noResult: true);
      }
      if (changed.isNotEmpty) {
        final batch = txn.batch();
        for (final w in changed) {
          batch.update('strokes', w.columns(n.id)..remove('note_id'), where: 'id = ?', whereArgs: [w.row]);
        }
        await batch.commit(noResult: true);
        for (final w in changed) {
          written.add((w.stroke, _StoredStroke(n.id, w.row!, w.page, w.stamp)));
        }
      }
      if (added.isNotEmpty) {
        final batch = txn.batch();
        for (final w in added) {
          batch.insert('strokes', w.columns(n.id));
        }
        final ids = await batch.commit();
        for (var i = 0; i < added.length; i++) {
          written.add((added[i].stroke, _StoredStroke(n.id, ids[i] as int, added[i].page, added[i].stamp)));
        }
      }

      final boxRows = <Map<String, Object?>>[];
      n.textBoxes.forEach((page, list) {
        for (var i = 0; i < list.length; i++) {
          final b = list[i];
          boxRows.add({
            'id': b.id,
            'note_id': n.id,
            'page_index': page,
            'x': b.position.dx,
            'y': b.position.dy,
            'width': b.size.width,
            'height': b.size.height,
            'font_size': b.fontSize,
            'text': b.text,
            'spans': _encodeSpans(b.attributes),
            'style': b.style.isDefault ? null : jsonEncode(b.style.toJson()),
            'seq': i,
            'author': b.author,
            'layer': b.layer == baseLayerId ? null : b.layer,
            'grp': b.group == noGroup ? null : b.group,
            'chain_id': b.chainId,
            'chain_order': b.chainId == null ? 0 : b.chainOrder,
          });
        }
      });
      final imageRows = <Map<String, Object?>>[];
      n.images.forEach((page, list) {
        for (var i = 0; i < list.length; i++) {
          final m = list[i];
          imageRows.add({
            'id': m.id,
            'note_id': n.id,
            'page_index': page,
            'path': m.path,
            'x': m.position.dx,
            'y': m.position.dy,
            'width': m.size.width,
            'height': m.size.height,
            'seq': i,
            'author': m.author,
            'layer': m.layer == baseLayerId ? null : m.layer,
            'grp': m.group == noGroup ? null : m.group,
          });
        }
      });
      final storedImages = await txn.query('images', where: 'note_id = ?', whereArgs: [n.id]);
      final storedHighlights = await txn.query('highlights', where: 'note_id = ?', whereArgs: [n.id], orderBy: 'id');
      final batch = txn.batch();
      _writeRows(batch, 'text_boxes', n.id, storedBoxes, boxRows);
      _writeRows(batch, 'images', n.id, storedImages, imageRows);
      _writeHighlights(batch, n, storedHighlights);
      await batch.commit(noResult: true);
      final titleChanged = before?['title'] != n.title;
      final pdfNameChanged = before?['pdf_name'] != n.pdfName;
      final docChanged = before?['document_text'] != n.documentText;
      final inkLooksChanged = before?['ink_looks'] != newInkLooks;
      final placesToReindex = <SearchPlace>{
        if (titleChanged) SearchPlace.title,
        if (pdfNameChanged) SearchPlace.pdfName,
        if (docChanged) SearchPlace.document,
        if (textBoxesChanged) SearchPlace.textBox,
        if (pdfCleared) SearchPlace.pdfText,
        if (inkLooksChanged) SearchPlace.handwriting,
      };
      if (placesToReindex.isNotEmpty) {
        await NoteTextRepository.reindexNotePlaces(txn, n.id, placesToReindex);
      }
      if (docChanged || textBoxesChanged || inkLinksChanged) {
        await LinkRepository.reindexNoteLinks(txn, n.id);
      }
      return (status: _WriteResult.written, updatedAt: updatedAt);
    }
  }

  /// Whether the row [stored] holds what [wanted] would write.
  static bool _sameRow(Map<String, Object?> stored, Map<String, Object?> wanted) => wanted.entries.every((e) => stored[e.key] == e.value);

  /// Makes the rows of [table] (keyed by note and `id`) of note [noteId], which are [stored], into [wanted], writing only what differs.
  /// Two wanted rows with one id fail the save, as the key asks.
  static void _writeRows(Batch batch, String table, String noteId, List<Map<String, Object?>> stored, List<Map<String, Object?>> wanted) {
    final left = {for (final r in stored) r['id']: r};
    for (final row in wanted) {
      final was = left.remove(row['id']);
      if (was == null) {
        batch.insert(table, row);
      } else if (!_sameRow(was, row)) {
        batch.update(table, row, where: 'note_id = ? AND id = ?', whereArgs: [noteId, row['id']]);
      }
    }
    for (final id in left.keys) {
      batch.delete(table, where: 'note_id = ? AND id = ?', whereArgs: [noteId, id]);
    }
  }

  /// The highlights of [n] against the rows [stored] (in the order of their row ids, which is the order they are read back in): a
  /// highlight keeps its row, found by its `uid`. When the order of a page no longer follows the row ids, all are written again.
  static void _writeHighlights(Batch batch, NoteData n, List<Map<String, Object?>> stored) {
    final left = <Object?, List<Map<String, Object?>>>{};
    for (final r in stored) {
      (left[r['uid']] ??= []).add(r);
    }
    final all = <Map<String, Object?>>[];
    final added = <Map<String, Object?>>[];
    final changed = <(int, Map<String, Object?>)>[];
    final kept = <int>{};
    var inOrder = true;
    n.highlights.forEach((page, list) {
      var lastRow = -1;
      var sawNew = false;
      for (final h in list) {
        final row = <String, Object?>{
          'uid': h.id,
          'note_id': n.id,
          'page_index': page,
          'left': h.rect.left,
          'top': h.rect.top,
          'right': h.rect.right,
          'bottom': h.rect.bottom,
          'color': h.color.toARGB32(),
          'comment_box': h.commentBox,
          'author': h.author,
        };
        all.add(row);
        final same = left[h.id];
        if (same == null || same.isEmpty) {
          sawNew = true;
          added.add(row);
          continue;
        }
        final was = same.removeAt(0);
        final rowId = was['id'] as int;
        if (sawNew || rowId < lastRow) inOrder = false;
        lastRow = rowId;
        kept.add(rowId);
        if (!_sameRow(was, row)) changed.add((rowId, row));
      }
    });
    if (!inOrder) {
      batch.delete('highlights', where: 'note_id = ?', whereArgs: [n.id]);
      for (final row in all) {
        batch.insert('highlights', row);
      }
      return;
    }
    for (final r in stored) {
      if (!kept.contains(r['id'])) batch.delete('highlights', where: 'id = ?', whereArgs: [r['id']]);
    }
    for (final (rowId, row) in changed) {
      batch.update('highlights', row, where: 'id = ?', whereArgs: [rowId]);
    }
    for (final row in added) {
      batch.insert('highlights', row);
    }
  }

  void _savedAfterCommit(NoteData n, List<(DrawingStroke, _StoredStroke)> written, int updatedAt) {
    // only now, with the changes safely written, are the rows remembered
    _rememberSavedUpdatedAt(n.id, updatedAt);
    for (final (stroke, row) in written) {
      _stored[stroke] = row;
    }
    final before = _held[n.id];
    _hold(n);
    if (before != null && !_activity.isClosed) {
      final added = NoteActivity.between(n.id, before, _held[n.id]!);
      if (added.any) _activity.add(added);
    }
    if (!_savedNotes.isClosed) _savedNotes.add(n.id);
    _db.tellWritten((changes) => _changed(changes, n.id));
  }

  final StreamController<String> _savedNotes = StreamController<String>.broadcast();
  final StreamController<String> _changes = StreamController<String>.broadcast();

  void _changed(Changes changes, String id, [RepoKind kind = RepoKind.note]) {
    changes.after(() {
      if (!_changes.isClosed) _changes.add(id);
    });
    changes.add(kind, [id]);
  }

  /// The ids of notes and folders as something about them changes that the sync between the devices carries: a note saved (as in
  /// [saved]), moved, starred, put in the trash, brought back or deleted, and a folder made, renamed, moved or deleted.
  Stream<String> get changes => _changes.stream;

  /// The ids of notes as they are saved (whoever saved them: the editor, a merge, a session).
  Stream<String> get saved => _savedNotes.stream;

  static String _encodeSpans(List<TextSpanAttribute> spans) => jsonEncode([
        for (final s in spans) {'s': s.start, 'e': s.end, 't': s.type.name, if (s.value != null) 'v': s.value},
      ]);

  /// The pages in [json]; a column that is not a list of numbers (hand-edited, damaged) has none rather than keeping the note from opening.
  static Set<int> _decodePages(String? json) {
    if (json == null) return {};
    try {
      final list = jsonDecode(json);
      return list is List ? {for (final i in list) if (i is int && i >= 0) i} : {};
    } on FormatException {
      return {};
    }
  }

  static List<TextSpanAttribute> _decodeSpans(String json) {
    try {
      final decoded = jsonDecode(json);
      if (decoded is! List) return const [];
      final out = <TextSpanAttribute>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final s = item['s'], e = item['e'], t = item['t'], v = item['v'];
        if (s is! int || e is! int || t is! String) continue;
        final type = AttributeType.values.where((a) => a.name == t).firstOrNull;
        if (type == null) continue;
        out.add(TextSpanAttribute(start: s, end: e, type: type, value: v is String ? v : null));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}

/// A stroke to write, as it was when the save looked at it.
class _StrokeWrite {
  final DrawingStroke stroke;
  final int page, stamp;

  /// The row it replaces; null for a new one.
  final int? row;
  final Uint8List _points;

  _StrokeWrite(this.stroke, this.page, this.stamp, [this.row]) : _points = encodePoints(stroke.points);

  Map<String, Object?> columns(String noteId) => {
        'note_id': noteId,
        'uid': stroke.id,
        'page_index': page,
        'color': stroke.color.toARGB32(),
        'width': stroke.width,
        'points': _points,
        'author': stroke.author,
        'fill': stroke.fill?.toARGB32(),
        'dash': stroke.dash.index,
        'pressure': stroke.pressures == null ? null : Uint8List.fromList(stroke.pressures!),
        'brush': stroke.brush == penBrushId ? null : stroke.brush,
        'layer': stroke.layer == baseLayerId ? null : stroke.layer,
        'link': stroke.link?.encode(),
        'grp': stroke.group == noGroup ? null : stroke.group,
        'curve': stroke.curve?.encode(),
        'gradient': stroke.gradient?.encode(),
        'label': stroke.label?.encode(),
        'ink_link': stroke.inkLink?.encode(),
        'synthetic': stroke.synthetic ? 1 : 0,
      };
}

/// Where a stroke is stored: the note, the row and page, and its [DrawingStroke.stamp] when it was written.
class _StoredStroke {
  final String noteId;
  final int rowId, page, stamp;

  const _StoredStroke(this.noteId, this.rowId, this.page, this.stamp);
}

enum _WriteResult { written, conflict, missing }
