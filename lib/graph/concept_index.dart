import 'dart:async';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/concept_repository.dart';
import '../data/note_repository.dart';
import 'package:notation_content/util/apart.dart';
import '../util/whole_number.dart';
import 'concept_graph.dart';
import 'concept_lookup.dart';
import 'concept_merge.dart';
import 'concept_model.dart';

/// The concepts of the notes, merged and ready to be looked up (see [ConceptData]). Made when first asked for, off the UI thread, kept
/// while the kept mentions stay as they are and let go when nothing asked for a while.
///
/// **What may be seen:** only the mentions and relations of notes that are not locked and not in the trash, and with `only` of those
/// notes, go into the merge. So no name, definition, alias or relation that only another note states can come out of it.
class ConceptIndex {
  final NoteRepository _notes;

  /// How long what was made is held after it was last asked for.
  final Duration idle;

  ConceptIndex(this._notes, {this.idle = const Duration(minutes: 3)});

  static final _ofDatabase = Expando<ConceptIndex>();

  /// The one of this database.
  static ConceptIndex of(NoteRepository notes) => _ofDatabase[notes.database] ??= ConceptIndex(notes);

  Database get _db => _notes.database;

  static const _visible = 'n.deleted_at IS NULL AND n.lock_mode = 0';

  /// Whether anything was read from the notes that may be seen; nothing is made to say so.
  Future<bool> hasData({Set<String>? only}) async {
    if (only != null && only.isEmpty) return false;
    final rows = await _db.rawQuery('SELECT ${only == null ? '1 AS one' : 'DISTINCT c.note_id'} FROM concept_mentions c JOIN notes n ON n.id = c.note_id WHERE $_visible${only == null ? ' LIMIT 1' : ''}');
    return only == null ? rows.isNotEmpty : rows.any((r) => only.contains(r['note_id']));
  }

  final Map<String, ({String stamp, Future<ConceptData?> data})> _held = {};
  Timer? _timer;

  /// How many sets of sources are held: all of the notes, and the last limit.
  static const _most = 2;

  /// What may be seen (of the notes [only]); null when there is nothing. A note that was locked, trashed or read again since the last
  /// time makes it be made again.
  Future<ConceptData?> data({Set<String>? only}) async {
    if (!await hasData(only: only)) return null;
    final key = only == null ? '*' : (only.toList()..sort()).join(',');
    final stamp = await _stamp();
    var held = _held.remove(key);
    if (held == null || held.stamp != stamp) held = (stamp: stamp, data: _make(only, stamp));
    _held[key] = held;
    while (_held.length > _most) {
      _held.remove(_held.keys.first);
    }
    _timer?.cancel();
    _timer = Timer(idle, clear);
    try {
      final data = await held.data;
      if (data == null) _held.remove(key);
      return data;
    } catch (_) {
      _held.remove(key);
      rethrow;
    }
  }

  void clear() {
    _held.clear();
    _timer?.cancel();
    _timer = null;
  }

  /// Changes whenever what may be seen does: ids are never given twice, so a note read again, locked or trashed shows.
  Future<String> _stamp() async {
    final out = StringBuffer();
    for (final table in ['concept_mentions', 'concept_relations']) {
      for (final r in await _db.rawQuery('SELECT c.note_id, COUNT(*) AS n, MAX(c.id) AS last FROM $table c JOIN notes n ON n.id = c.note_id WHERE $_visible GROUP BY c.note_id ORDER BY c.note_id')) {
        out.write('${r['note_id']}:${r['n']}:${r['last']};');
      }
      out.write('|');
    }
    for (final a in await ConceptRepository(_db).answers()) {
      out.write('${a.nameA}~${a.scopeA}~${a.nameB}~${a.scopeB}~${a.same};');
    }
    out.write('|');
    for (final w in await ConceptRepository(_db).wrong()) {
      out.write('${w.from}~${w.fromScope}~${w.kind.name}~${w.to}~${w.toScope};');
    }
    return '$out';
  }

  Future<ConceptData?> _make(Set<String>? only, String stamp) async {
    final store = ConceptRepository(_db);
    bool seen(String id) => only == null || only.contains(id);
    final mentions = [for (final m in await store.allMentions()) if (seen(m.noteId)) m];
    final relations = [for (final r in await store.allRelations()) if (seen(r.noteId)) r];
    if (mentions.isEmpty) return null;
    final real = wholeNumber((await _db.rawQuery("SELECT COUNT(*) AS n FROM concept_state WHERE model != 'lexical'")).single['n']) > 0;
    final data = await _buildApart(mentions, relations, await store.answers(), real, await store.wrong());
    // (a note locked while this was being made: what was read is not to be kept, and the next question makes it anew)
    return await _stamp() == stamp ? data : null;
  }
}

// (outside the class, so that the closure takes nothing else along to the other isolate)
Future<ConceptData> _buildApart(List<ConceptMention> mentions, List<ConceptRelationRow> relations, List<ConceptAnswer> answers, bool real, List<ConceptWrong> wrong) => runApart(() => buildConceptData(mentions, relations, answers, real: real, wrong: wrong));

/// The concepts of [mentions] with the [relations] stated between them, without the vectors: they are only needed to merge. [real]: the
/// vectors are of a sentence model, not of words only.
ConceptData buildConceptData(List<ConceptMention> mentions, List<ConceptRelationRow> relations, List<ConceptAnswer> answers, {bool real = true, List<ConceptWrong> wrong = const []}) {
  final like = real ? const ConceptThresholds() : ConceptThresholds.lexical;
  // (nothing is asked from here: no pair has to be found by its vectors)
  final merged = mergeConcepts(mentions, answers: answers, said: relations, thresholds: ConceptThresholds(homonymFloor: like.homonymFloor, likelyFloor: 2, containedFloor: 2));
  final at = {for (final (i, c) in merged.concepts.indexed) conceptNodeId(c.key): i};
  final concepts = <IndexedConcept>[
    for (final c in merged.concepts)
      () {
        final defined = c.definition.isEmpty ? null : c.mentions.where((m) => m.definition == c.definition).firstOrNull;
        final places = <(String, int?), ConceptSpot>{};
        for (final m in c.mentions) {
          places.putIfAbsent((m.noteId, m.page), () => (noteId: m.noteId, page: m.page, quote: m.quote));
        }
        return IndexedConcept(
          name: c.name,
          aliases: c.aliases,
          kind: c.kind,
          definition: defined == null ? '' : c.definition,
          definedAt: defined == null ? null : (noteId: defined.noteId, page: defined.page, quote: defined.quote),
          places: places.values.toList(),
        );
      }(),
  ];
  // the two ends of a relation are found as the graph finds them
  final edges = <(int, ConceptRelation, int), List<ConceptSpot>>{};
  for (final link in conceptGraphData(merged.concepts, relations, wrong: wrong).relations) {
    final a = at[link.from], b = at[link.to];
    if (a == null || b == null) continue;
    final said = edges[(a, link.relation.kind, b)] ??= [];
    for (final e in link.relation.evidence) {
      final spot = (noteId: e.noteId, page: e.page, quote: e.quote);
      if (!said.contains(spot)) said.add(spot);
    }
  }
  return ConceptData(concepts, [for (final e in edges.entries) ConceptEdge(e.key.$1, e.key.$2, e.key.$3, e.value)]);
}
