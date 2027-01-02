import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../citations/citation_document.dart' show findCitations;
import '../core/hlc.dart';
import 'link_repository.dart';
import 'locked_graphs.dart';
import 'locked_study.dart';
import 'package:notation_content/data/note_data.dart';
import '../util/whole_number.dart';

/// What is worked out from the text of notes and kept: the vector of a note, its passages (see `NoteKnowledge`), its facts and the
/// graph built from them (see `GraphService`), and the links and citations written in notes. Locked and deleted notes are left out.
class KnowledgeRepository {
  final Database _db;

  KnowledgeRepository(this._db);

  /// Told (`graph:<uid>`) when a graph is made, renamed or removed here - not when the sync takes one in - so that the sync of the
  /// devices (which listens for what changed) carries it soon, as it does a note that was saved.
  void Function(String id)? onChange;

  /// What was kept of the reading of note [id] by [model]; null if nothing, or if it was by another model.
  Future<({int textHash, Float32List vector})?> noteEmbedding(String id, String model) async {
    final rows = await _db.query('note_embeddings', where: 'note_id = ? AND model = ?', whereArgs: [id, model]);
    if (rows.isEmpty) return null;
    final bytes = rows.single['vector'] as Uint8List;
    return (
      textHash: wholeNumber( rows.single['text_hash']),
      vector: Float32List.fromList(Float32List.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes ~/ 4)),
    );
  }

  /// Every note reading [model] kept (note id -> vector), in one go.
  Future<Map<String, Float32List>> noteEmbeddings(String model) async {
    final rows = await _db.query('note_embeddings', columns: ['note_id', 'vector'], where: 'model = ?', whereArgs: [model]);
    return {
      for (final r in rows)
        r['note_id'] as String: () {
          final bytes = r['vector'] as Uint8List;
          return Float32List.fromList(Float32List.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes ~/ 4));
        }(),
    };
  }

  Future<void> saveNoteEmbedding(String id, String model, int textHash, Float32List vector) => _db.insert(
        'note_embeddings',
        {
          'note_id': id,
          'model': model,
          'text_hash': textHash,
          'vector': Uint8List.view(vector.buffer, vector.offsetInBytes, vector.lengthInBytes),
        },
        conflictAlgorithm: ConflictAlgorithm.replace
      );

  // ---- passages (see NoteKnowledge)

  /// The model and the hash of the text the passages of note [id] were made from; null if there are none.
  Future<({String model, int textHash})?> chunkState(String id) async {
    final rows = await _db.query('note_chunk_state', where: 'note_id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : (model: rows.single['model'] as String, textHash: wholeNumber( rows.single['text_hash']),);
  }

  /// Says that the passages of note [id] are about to be made from its text as it is now: a change from here on marks them as behind
  /// again (see the `passages_*` triggers). Call it before the text is read.
  Future<void> beginChunks(String id) => _db.transaction((txn) async {
        if (await txn.update('note_chunk_state', {'dirty': 2}, where: 'note_id = ?', whereArgs: [id]) > 0) return;
        if ((await txn.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [id])).isEmpty) return;
        await txn.insert('note_chunk_state', {'note_id': id, 'model': '', 'text_hash': 0, 'dirty': 2});
      });

  /// Whether the passages kept of note [id] each have their words worked out in the form [version].
  Future<bool> chunksHaveTerms(String id, int version) async =>
      (await _db.rawQuery('SELECT 1 FROM note_chunks WHERE note_id = ? AND (terms IS NULL OR substr(terms, 1, 1) != ?) LIMIT 1', [id, Uint8List.fromList([version])])).isEmpty;

  /// What was kept is what the note says: unmarks it, unless it changed since [beginChunks].
  Future<void> settleChunks(String id) => _db.update('note_chunk_state', {'dirty': 0}, where: 'note_id = ? AND dirty = 2', whereArgs: [id]);

  /// The notes of [ids] whose kept passages are those of their text as it is, read by [model] (any model when it is empty).
  Future<Set<String>> freshChunks(List<String> ids, String model) async {
    final out = <String>{};
    for (var i = 0; i < ids.length; i += 400) {
      final part = ids.skip(i).take(400).toList();
      final rows = await _db.query('note_chunk_state',
          columns: ['note_id'],
          where: "dirty = 0 AND note_id IN (${List.filled(part.length, '?').join(',')})${model.isEmpty ? '' : ' AND model = ?'}",
          whereArgs: [...part, if (model.isNotEmpty) model]);
      out.addAll([for (final r in rows) r['note_id'] as String]);
    }
    return out;
  }

  /// The passages of the notes [ids] without their text, for the search to hold: place, words, vector. In their order.
  Future<List<Map<String, Object?>>> chunkIndexRows(List<String> ids) => _db.query('note_chunks',
      columns: ['note_id', 'idx', 'page', 'label', 'vector', 'terms', 'audio_id', 'at_ms'],
      where: "note_id IN (${List.filled(ids.length, '?').join(',')})",
      whereArgs: ids,
      orderBy: 'note_id, idx');

  /// Text, words and exact vector of single passages: of each note of [wanted] those at the places given.
  Future<Map<String, Map<int, ({String text, Uint8List? terms, Float32List? vector})>>> chunkTexts(Map<String, List<int>> wanted) async {
    final batch = _db.batch();
    final ids = wanted.keys.toList();
    for (final id in ids) {
      final at = wanted[id]!;
      batch.query('note_chunks', columns: ['idx', 'text', 'terms', 'vector'], where: "note_id = ? AND idx IN (${at.join(',')})", whereArgs: [id]);
    }
    final results = await batch.commit();
    return {
      for (final (i, id) in ids.indexed)
        id: {
          for (final r in results[i] as List)
            (r as Map)['idx'] as int: (text: r['text'] as String, terms: r['terms'] as Uint8List?, vector: _vectorOf(r['vector'] as Uint8List?)),
        },
    };
  }

  static Float32List? _vectorOf(Uint8List? bytes) =>
      bytes == null ? null : Float32List.fromList(Float32List.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes ~/ 4));

  /// The passage state for notes in [ids] that were read by [model], batched in chunks of 400.
  Future<Map<String, ({int textHash, String model})>> chunkStatesOfAll(List<String> ids, String model) async {
    final out = <String, ({int textHash, String model})>{};
    for (var i = 0; i < ids.length; i += 400) {
      final part = ids.skip(i).take(400).toList();
      final rows = await _db.query(
        'note_chunk_state',
        columns: ['note_id', 'model', 'text_hash'],
        where: 'model = ? AND note_id IN (${List.filled(part.length, '?').join(',')})',
        whereArgs: [model, ...part],
      );
      for (final r in rows) {
        out[r['note_id'] as String] = (textHash: wholeNumber(r['text_hash']), model: r['model'] as String);
      }
    }
    return out;
  }

  /// Keeps [chunks] as the passages of note [id].
  Future<void> saveChunks(String id, String model, int textHash, List<StoredChunk> chunks) => _db.transaction((txn) async {
        // (a note locked while its passages were made keeps none of them)
        if (chunks.isNotEmpty && (await txn.query('notes', columns: ['id'], where: 'id = ? AND lock_mode != 0', whereArgs: [id])).isNotEmpty) return;
        await txn.delete('note_chunks', where: 'note_id = ?', whereArgs: [id]);
        final batch = txn.batch();
        for (var i = 0; i < chunks.length; i++) {
          final c = chunks[i];
          batch.insert('note_chunks', {
            'note_id': id,
            'idx': i,
            'page': c.page,
            'label': c.label,
            'text': c.text,
            'vector': c.vector == null ? null : Uint8List.view(c.vector!.buffer, c.vector!.offsetInBytes, c.vector!.lengthInBytes),
            'terms': c.terms,
            'audio_id': c.audioId,
            'at_ms': c.at,
          });
        }
        await batch.commit(noResult: true);
        // (current only when [beginChunks] came before and nothing changed the note since)
        final updated = await txn.rawUpdate('UPDATE note_chunk_state SET model = ?, text_hash = ?, dirty = CASE dirty WHEN 2 THEN 0 ELSE dirty END WHERE note_id = ?', [model, textHash, id]);
        if (updated == 0) await txn.insert('note_chunk_state', {'note_id': id, 'model': model, 'text_hash': textHash});
      });

  Future<List<StoredChunk>> chunksOf(String id) async => [
        for (final r in await _db.query('note_chunks', where: 'note_id = ?', whereArgs: [id], orderBy: 'idx')) _chunkOf(r),
      ];

  /// The passages kept of the notes [ids] that were read by [model], in one go (note id -> passages); a note without any is left out.
  Future<Map<String, List<StoredChunk>>> chunksOfAll(List<String> ids, String model) async {
    final out = <String, List<StoredChunk>>{};
    for (var i = 0; i < ids.length; i += 400) {
      final part = ids.skip(i).take(400).toList();
      final rows = await _db.rawQuery(
          'SELECT c.* FROM note_chunks c JOIN note_chunk_state s ON s.note_id = c.note_id WHERE s.model = ? AND c.note_id IN (${List.filled(part.length, '?').join(',')}) ORDER BY c.note_id, c.idx',
          [model, ...part]);
      for (final r in rows) {
        (out[r['note_id'] as String] ??= []).add(_chunkOf(r));
      }
    }
    return out;
  }

  static StoredChunk _chunkOf(Map<String, Object?> r) {
    final bytes = r['vector'] as Uint8List?;
    return StoredChunk(r['page'] as int?, r['label'] as String, r['text'] as String, bytes == null ? null : Float32List.fromList(Float32List.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes ~/ 4)));
  }

  // ---- facts and the graph (see GraphService)

  /// Changes when a note is read, or read again, for facts and concepts (by anyone: a graph being made, the background reading).
  Future<String> readStamp() async {
    final out = <Object?>[];
    for (final table in const ['fact_state', 'concept_state']) {
      final row = (await _db.rawQuery('SELECT COUNT(*) AS n, TOTAL(text_hash % 1000003) AS s FROM $table')).single;
      out.add('${row['n']}:${row['s']}');
    }
    return out.join('|');
  }

  /// Whether note [id] is there to be read: not in the trash and not locked.
  Future<bool> readable(String id) async => (await _db.query('notes', columns: ['id'], where: 'id = ? AND lock_mode = 0 AND deleted_at IS NULL', whereArgs: [id])).isNotEmpty;

  /// What tells, without reading it, whether a note may say something else than it did: when it was edited, and how much text the
  /// readers of PDFs and handwriting have left of it (they write without editing the note). Of every note that is not in the trash.
  Future<Map<String, NoteStamp>> noteStamps() async {
    String size(String table, String column, [String where = '']) =>
        "(SELECT COUNT(*) || ':' || COALESCE(SUM(LENGTH($column)), 0) FROM $table WHERE note_id = n.id$where)";
    final rows = await _db.rawQuery('SELECT n.id, n.updated_at, n.folder_id, n.lock_mode, ${size('pdf_text', 'text')} AS pdf, ${size('ink_text', 'text')} AS ink, '
        "${size('ink_reads', 'latex', " AND ids = '' AND latex IS NOT NULL")} AS formulas FROM notes n WHERE n.deleted_at IS NULL");
    return {
      for (final r in rows)
        r['id'] as String: (
          editedAt: r['updated_at'] as int,
          folderId: r['folder_id'] as String?,
          locked: r['lock_mode'] != 0,
          text: '${r['updated_at']}|${r['pdf']}|${r['ink']}|${r['formulas']}',
        ),
    };
  }

  Future<({int textHash, String model, String extractor})?> factState(String id) async {
    final rows = await _db.query('fact_state', where: 'note_id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    return (textHash: wholeNumber( rows.single['text_hash']), model: rows.single['model'] as String, extractor: rows.single['extractor'] as String);
  }

  /// Puts the [facts] just read of note [id] in the place of what was kept of it. Nothing is written when the note is gone or was locked
  /// while it was being read: what a locked note says must not come back.
  Future<void> replaceFacts(String id, int textHash, String model, String extractor, List<StoredFact> facts) => _db.transaction((txn) async {
        if ((await txn.query('notes', columns: ['id'], where: 'id = ? AND lock_mode = 0', whereArgs: [id])).isEmpty) return;
        await txn.delete('facts', where: 'note_id = ?', whereArgs: [id]);
        final batch = txn.batch();
        for (final f in facts) {
          batch.insert('facts', {
            'note_id': id,
            'page': f.page,
            'title': f.title,
            'tag': f.tag,
            'sentence': f.sentence,
            'keywords': f.keywords.join(','),
            'vector': f.vector == null ? null : Uint8List.view(f.vector!.buffer, f.vector!.offsetInBytes, f.vector!.lengthInBytes),
          });
        }
        await batch.commit(noResult: true);
        await txn.insert('fact_state', {'note_id': id, 'text_hash': textHash, 'model': model, 'extractor': extractor}, conflictAlgorithm: ConflictAlgorithm.replace);
      });

  /// The facts of the notes that are not in the trash and not locked.
  Future<List<StoredFact>> allFacts() async {
    final rows = await _db.rawQuery('''
      SELECT f.* FROM facts f JOIN notes n ON n.id = f.note_id
       WHERE n.deleted_at IS NULL AND n.lock_mode = 0 ORDER BY f.note_id, f.id
    ''');
    return [for (final r in rows) _factOf(r)];
  }

  /// The facts kept of note [id].
  Future<List<StoredFact>> factsOf(String id) async => [
        for (final r in await _db.query('facts', where: 'note_id = ?', whereArgs: [id], orderBy: 'id')) _factOf(r),
      ];

  static StoredFact _factOf(Map<String, Object?> r) {
    final bytes = r['vector'] as Uint8List?;
    return StoredFact(
      id: r['id'] as int,
      noteId: r['note_id'] as String,
      page: r['page'] as int?,
      title: r['title'] as String,
      tag: r['tag'] as String,
      sentence: r['sentence'] as String,
      keywords: (r['keywords'] as String).isEmpty ? const [] : (r['keywords'] as String).split(','),
      vector: bytes == null ? null : Float32List.fromList(Float32List.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes ~/ 4)),
    );
  }

  /// Gives the kept facts of note [id] new [vectors] (by fact id), made as [model] says. The rows stay as they are otherwise, with
  /// their ids.
  Future<void> updateFactVectors(String id, String model, Map<int, Float32List> vectors) => _db.transaction((txn) async {
        final batch = txn.batch();
        for (final e in vectors.entries) {
          batch.update('facts', {'vector': Uint8List.view(e.value.buffer, e.value.offsetInBytes, e.value.lengthInBytes)}, where: 'id = ? AND note_id = ?', whereArgs: [e.key, id]);
        }
        batch.update('fact_state', {'model': model}, where: 'note_id = ?', whereArgs: [id]);
        await batch.commit(noResult: true);
      });

  /// Keeps a graph as a new one ([replace] null; returns its id) or in the place of the graph [replace] (name kept).

  Future<int> saveGraph({
    required String name,
    required String mode,
    required String? folderId,
    required String payload,
    int? replace,
  }) async {
    final at = DateTime.now().millisecondsSinceEpoch;
    if (replace != null) {
      await _archive(where: 'id = ?', args: [replace]);
      final changed = await _db.update(
        'saved_graphs',
        {
          'mode': mode,
          'folder_id': folderId,
          'built_at': at,
          'updated_at': at, 'payload': payload},
        where: 'id = ?',
        whereArgs: [replace],
      );
      if (changed > 0) {
        await _told(replace);
        return replace;
      }
    }
    final id = await _db.insert('saved_graphs', {
      'uid': newGraphUid(),
      'name': name,
      'mode': mode,
      'folder_id': folderId,
      'built_at': at,
      'updated_at': at,
      'payload': payload,
    });
    await _told(id);
    return id;
  }

  /// How many earlier pictures are kept for each graph.
  static const keptVersions = 5;

  /// Puts the picture of the graph that [where] finds into `graph_versions` (before it is replaced), and drops the oldest ones past
  /// [keptVersions]. Nothing when there is no such graph.
  Future<void> _archive({required String where, required List<Object?> args}) async {
    final rows = await _db.query('saved_graphs', columns: ['uid', 'mode', 'built_at', 'payload'], where: where, whereArgs: args);
    if (rows.isEmpty) return;
    final r = rows.single;
    final uid = r['uid'] as String;
    var nodes = 0;
    try {
      nodes = ((jsonDecode(r['payload'] as String) as Map)['nodes'] as List).length;
    } catch (_) {}
    await _db.insert('graph_versions', {'graph_uid': uid, 'mode': r['mode'], 'built_at': r['built_at'], 'nodes': nodes, 'payload': r['payload']});
    await _db.delete(
      'graph_versions',
      where: 'graph_uid = ? AND id NOT IN (SELECT id FROM graph_versions WHERE graph_uid = ? ORDER BY id DESC LIMIT $keptVersions)',
      whereArgs: [uid, uid],
    );
  }

  /// The earlier pictures that are kept (without the pictures), newest first; of the graph [uid], or of all.
  Future<List<GraphVersion>> listGraphVersions({String? uid}) async {
    final rows = await _db.query(
      'graph_versions',
      columns: ['id', 'graph_uid', 'mode', 'built_at', 'nodes'],
      where: uid == null ? null : 'graph_uid = ?',
      whereArgs: uid == null ? null : [uid],
      orderBy: 'id DESC',
    );
    return [
      for (final r in rows)
        GraphVersion(
          id: r['id'] as int,
          graphUid: r['graph_uid'] as String,
          mode: r['mode'] as String,
          builtAt: DateTime.fromMillisecondsSinceEpoch(r['built_at'] as int),
          nodes: r['nodes'] as int,
        ),
    ];
  }

  Future<String?> loadGraphVersion(int id) async {
    final rows = await _db.query('graph_versions', columns: ['payload'], where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : rows.single['payload'] as String;
  }

  Future<void> deleteGraphVersion(int id) => _db.delete('graph_versions', where: 'id = ?', whereArgs: [id]);

  /// Brings an earlier picture back as the graph's picture; the one that was there takes its place in the list. Returns the id of the
  /// graph, or null when the picture or its graph is gone. The graph counts as changed now (the other devices take it over).
  Future<int?> restoreGraphVersion(int id) async {
    final found = await _db.query('graph_versions', where: 'id = ?', whereArgs: [id]);
    if (found.isEmpty) return null;
    final v = found.single;
    final graph = await _db.query('saved_graphs', columns: ['id'], where: 'uid = ?', whereArgs: [v['graph_uid']]);
    if (graph.isEmpty) return null;
    final graphId = graph.single['id'] as int;
    await _archive(where: 'id = ?', args: [graphId]);
    await _db.delete('graph_versions', where: 'id = ?', whereArgs: [id]);
    await _db.update(
      'saved_graphs',
      {'mode': v['mode'], 'built_at': v['built_at'], 'updated_at': DateTime.now().millisecondsSinceEpoch, 'payload': v['payload']},
      where: 'id = ?',
      whereArgs: [graphId],
    );
    await _told(graphId);
    return graphId;
  }

  /// Tells the listeners that the graph with the number [id] changed.

  Future<void> _told(int id) async {
    final rows = await _db.query(
      'saved_graphs',
      columns: ['uid'], where: 'id = ?', whereArgs: [id],
    );
    if (rows.isNotEmpty) onChange?.call('graph:${rows.single['uid']}');
  }

  /// A name for a graph that is the same on every device (made at random: two devices never make the same).
  static String newGraphUid() {
    final random = Random.secure();
    return List.generate(
      8,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  /// The kept graphs, oldest first, without their payload (which is big): see [loadGraph].
  Future<List<SavedGraph>> listGraphs() async {
    final rows = await _db.query(
      'saved_graphs',
      columns: [
        'id',
        'uid',
        'name',
        'mode',
        'folder_id',
        'built_at',
        'updated_at',
        'hlc',
      ],
      orderBy: 'id',
    );
    return [
      for (final r in rows)
        SavedGraph(
          id: r['id'] as int,
          uid: r['uid'] as String,
          name: r['name'] as String,mode: r['mode'] as String,
          folderId: r['folder_id'] as String?,
          builtAt: DateTime.fromMillisecondsSinceEpoch(r['built_at'] as int),
          updatedAt: r['updated_at'] as int,
          hlc: r['hlc'] == null ? null : wholeNumber(r['hlc']),
        ),
    ];
  }

  /// The [SavedGraph.uid] of the graph with the number [id].
  Future<String?> graphUid(int id) async {
    final rows = await _db.query('saved_graphs', columns: ['uid'], where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : rows.single['uid'] as String;
  }

  Future<String?> loadGraph(int id) async {
    final rows = await _db.query(
      'saved_graphs',
      columns: ['payload'],
      where: 'id = ?',
      whereArgs: [id]);
    return rows.isEmpty ? null : rows.single['payload'] as String;
  }

  /// The picture of the graph that goes by [uid] on every device (for the sync).
  Future<String?> loadGraphByUid(String uid) async {
    final rows = await _db.query(
      'saved_graphs',
      columns: ['payload'],
      where: 'uid = ?',
      whereArgs: [uid],
    );
    return rows.isEmpty ? null : rows.single['payload'] as String;
  }

  Future<void> renameGraph(int id, String name) async {
    await _db.update(
      'saved_graphs',
      {'name': name, 'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'id = ?',
      whereArgs: [id],
    );
    await _told(id);
  }

  /// Removes a graph and remembers that it was (as a note or folder that was deleted is), so that the other devices remove it too.
  Future<void> deleteGraph(int id) async {
    final rows = await _db.query(
      'saved_graphs',
      columns: ['uid'],
      where: 'id = ?',
      whereArgs: [id],
    );
    if (rows.isEmpty) return;
    final uid = rows.single['uid'] as String;
    await _removeGraph(uid, DateTime.now().millisecondsSinceEpoch);
    onChange?.call('graph:$uid');
  }

  /// Removes the graph [uid] because another device did, at the time it did (not now: a change made elsewhere since must not look as if
  /// it came before the deletion).
  Future<void> deleteGraphByUid(String uid, {required int at}) =>
      _removeGraph(uid, at);

  Future<void> _removeGraph(String uid, int at) async {
    await _db.delete('saved_graphs', where: 'uid = ?', whereArgs: [uid]);
    await _db.delete('graph_versions', where: 'graph_uid = ?', whereArgs: [uid]);
    final rows = await _db.query(
      'sync_tombstones',
      columns: ['deleted_at'],
      where: 'kind = ? AND id = ?',
      whereArgs: ['graph', uid],
    );
    if (rows.isNotEmpty && (rows.single['deleted_at'] as int) >= at) return;
    await _db.insert('sync_tombstones', {
      'kind': 'graph',
      'id': uid,
      'deleted_at': at,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Takes over a graph that another device made, renamed or made again (the sync): put in the place of the one that goes by the same
  /// [SavedGraph.uid], or added.
  Future<void> applySyncedGraph(SavedGraph g, String payload) async {
    // (nothing of a locked note that is put away comes back with a graph from a device that did not know of the lock yet)
    payload = graphWithout(payload, await LockedStudy.closedNotes(_db)) ?? payload;
    final values = {
      'name': g.name,
      'mode': g.mode,
      'folder_id': g.folderId,
      'built_at': g.builtAt.millisecondsSinceEpoch,
      'updated_at': g.updatedAt,
      'hlc': g.hlc ?? Hlc.fromMs(g.updatedAt),
      'payload': payload,
    };
    // (the picture that is replaced is kept, unless it is the same one)
    final there = await _db.query('saved_graphs', columns: ['payload'], where: 'uid = ?', whereArgs: [g.uid]);
    if (there.isNotEmpty && there.single['payload'] != payload) await _archive(where: 'uid = ?', args: [g.uid]);
    final changed = await _db.update(
      'saved_graphs',
      values,
      where: 'uid = ?',
      whereArgs: [g.uid],
    );
    if (changed == 0) await _db.insert('saved_graphs', {'uid': g.uid, ...values});
    await _db.delete(
      'sync_tombstones',
      where: 'kind = ? AND id = ?',
      whereArgs: ['graph', g.uid],
    );
  }

  /// The links from one note to another that are written in the notes (`note:<id>`): (from, to).
  Future<List<(String, String)>> noteLinks() async {
    await LinkRepository(_db).ensureLinksPopulated();
    final rows = await _db.rawQuery('''
      SELECT DISTINCT l.source_id, l.target_id
      FROM note_links l
      JOIN notes src ON src.id = l.source_id AND src.deleted_at IS NULL AND src.lock_mode = 0
      JOIN notes dst ON dst.id = l.target_id AND dst.deleted_at IS NULL AND dst.lock_mode = 0
      WHERE l.target_id IS NOT NULL
        AND l.source_id != l.target_id
    ''');
    return [for (final r in rows) (r['source_id'] as String, r['target_id'] as String)];
  }

  /// The sources each note cites (`[@key]` or `@key` in its text boxes and written document), by the id of the note: the keys of the library.
  /// Notes without citations, deleted and locked notes are not in it. An `@name` in a sentence is a citation only if [isSource] says
  /// the library has it (without [isSource] those are left out).
  Future<Map<String, Set<String>>> noteCitations({bool Function(String key)? isSource}) async {
    final live = {for (final r in await _db.query('notes', columns: ['id'], where: 'deleted_at IS NULL AND lock_mode = 0')) r['id'] as String};
    final found = <String, Set<String>>{};
    void scan(String note, String text) {
      if (!live.contains(note)) return;
      for (final mark in findCitations(text)) {
        for (final ref in mark.items) {
          if (ref.narrative && !(isSource?.call(ref.key) ?? false)) continue;
          (found[note] ??= {}).add(ref.key);
        }
      }
    }

    for (final r in await _db.query('text_boxes', columns: ['note_id', 'text'], where: "text LIKE '%@%'")) {
      scan(r['note_id'] as String, r['text'] as String);
    }
    for (final r in await _db.query('notes', columns: ['id', 'document_text'], where: "document_text LIKE '%@%'")) {
      scan(r['id'] as String, r['document_text'] as String);
    }
    return found;
  }
}

/// An earlier picture of a kept graph (see [KnowledgeRepository.listGraphVersions]).
class GraphVersion {
  final int id;

  /// The [SavedGraph.uid] of the graph it belonged to.
  final String graphUid;
  final String mode;

  /// When that picture was made, and how many nodes it has.
  final DateTime builtAt;
  final int nodes;
  const GraphVersion({required this.id, required this.graphUid, required this.mode, required this.builtAt, required this.nodes});
}

/// See [KnowledgeRepository.noteStamps].
typedef NoteStamp = ({int editedAt, String? folderId, bool locked, String text});

/// A graph that was kept: what it is called, what it was made of and when (its picture is loaded by [KnowledgeRepository.loadGraph]).
class SavedGraph {
  /// This device's number for it (the tab), and the name it goes by on every device of the profile ([uid]).
  final int id;
  final String uid;
  final String name;

  /// 'notes', 'facts' or 'concepts'.
  final String mode;

  /// The folder (with its subfolders) it was made of; null: all notes.
  final String? folderId;
  final DateTime builtAt;

  /// When it was last made, made again or renamed (milliseconds): the newer of two copies wins in the sync.
  final int updatedAt;

  /// The version of it that the sync compares (a hybrid logical clock, see `Hlc`); null: [updatedAt] as one.
  final int? hlc;
  const SavedGraph({
    required this.id,
    required this.uid,
    required this.name,
    required this.mode,
    required this.folderId,
    required this.builtAt,
    required this.updatedAt,
    this.hlc,
  });

  SavedGraph named(String newName) => SavedGraph(
    id: id,
    uid: uid,
    name: newName,
    mode: mode,
    folderId: folderId,
    builtAt: builtAt,
    updatedAt: updatedAt,
    hlc: hlc,
  );
}
