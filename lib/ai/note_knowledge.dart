import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier, TargetPlatform, defaultTargetPlatform, kIsWeb, listEquals, visibleForTesting;

import '../automations/note_sorter.dart';
import '../citations/citation_service.dart';
import '../citations/source.dart';
import '../data/audio_repository.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../data/repo_changes.dart';
import '../data/tag_repository.dart';
import '../models/spoken.dart';
import '../graph/concept_answer.dart' show relationLine;
import '../graph/concept_index.dart';
import '../graph/concept_lookup.dart';
import '../graph/concept_model.dart' show conceptWords;
import '../graph/connecting_question.dart';
import '../graph/graph_builder.dart' show telltaleWords;
import '../l10n/language.dart';
import '../llm/embedding_service.dart';
import '../search/pdf_indexer.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:notation_content/util/apart.dart';
import 'ai_texts.dart';
import 'citations.dart' show handwritingMark;
import 'document_index.dart';
import 'passage_index.dart';
import 'rank_terms.dart';
import 'search_passages.dart';

/// Stands in for the sentence model where there is none: the words alone decide then.
class NoEmbedder implements TextEmbedder {
  const NoEmbedder();
  @override
  String get modelId => '';
  @override
  Future<Float32List> embed(String text) => throw StateError('There is no sentence model.');
}

/// A passage of one of the notes that was found for a question.
class Passage {
  final String noteId;
  final String title;

  /// 'Page 3', 'Title'.
  final String label;

  /// Zero-based; null when the passage belongs to no page.
  final int? page;
  final String text;
  final double score;

  /// When the note was last changed; set for a question about time ("my latest notes"), to be told to the assistant.
  final DateTime? edited;

  /// For something that was said: the recording and the moment (in ms).
  final String audioId;
  final int? at;

  /// How it ranks among the others found: which of them are given when there is no room for all.
  final double rank;

  /// The folder of the note ('' for none): what tells two notes of the same title apart.
  final String folder;

  const Passage(this.noteId, this.title, this.label, this.page, this.text, this.score, {this.edited, this.audioId = '', this.at, this.rank = 0, this.folder = ''});

  /// What it is marked with for the assistant, in brackets.
  String get mark {
    final e = edited;
    return e == null ? '[$title - $label]' : '[$title - $label - changed ${e.year}-${e.month.toString().padLeft(2, '0')}-${e.day.toString().padLeft(2, '0')}]';
  }

  /// The same passage of a note called [name].
  Passage named(String name) => name == title ? this : Passage(noteId, name, label, page, text, score, edited: edited, audioId: audioId, at: at, rank: rank, folder: folder);
}

final _recent = RegExp(
    r'\b(?:latest|recent(?:ly)?|newest|last (?:few|week|days?|month)|this (?:week|month)|today|yesterday|lately|'
    r'neueste[nmrs]?|letzte[nmrs]?|zuletzt|kürzlich|heute|gestern|diese (?:woche|monat)|derniers?|dernières?|récents?)\b',
    caseSensitive: false,
    unicode: true);

/// Whether [question] asks about what is new ("my latest notes", "what did I write this week"): the notes are then ranked by how
/// recently they changed, not only by what they say.
bool asksAboutRecent(String question) => _recent.hasMatch(question);

/// The setting: whether a question to the assistant about how things are connected also follows the relations between the concepts of
/// the notes (see [NoteKnowledge.retrieve]). On unless it is '0'; what it gains and costs is in tool/retrieval_bench/README.md. Without a
/// graph of concepts it changes nothing.
const conceptBoostSetting = 'assistant_follow_concepts';

/// A relation between two concepts, and where a note states it.
typedef ConnectionLine = ({String noteId, int? page, String text});

/// What was found in the notes for a question: the notes that are closest (best first) and, from them, the passages that answer it.
class Retrieval {
  final List<({String id, String title, double score})> notes;
  final List<Passage> passages;

  /// How many of the notes looked in were matched by their words alone, because the sentence model has not read them (as they are now) yet.
  final int byWords;

  /// For an overview: how many notes it is about, and the titles of (some of) those there was no room for.
  final int total;
  final List<String> left;

  /// The passages are only the closest there are: they may well have nothing to do with the question.
  final bool weak;

  /// How what the question names is connected, told beside the passages (see [conceptBoostSetting]).
  final List<ConnectionLine> connections;

  const Retrieval(this.notes, this.passages, {this.byWords = 0, this.total = 0, this.left = const [], this.weak = false, this.connections = const []});

  /// The same with other [passages].
  Retrieval withPassages(List<Passage> passages) => Retrieval(notes, passages, byWords: byWords, total: total, left: left, weak: weak, connections: connections);

  /// The [connections] as they are told, at most a tenth of [budget] characters; only those stated on a page that [given] has, so
  /// that each can be cited by its mark.
  String _connectionsFor(int budget, List<Passage> given) {
    if (connections.isEmpty) return '';
    final heading = AiTexts.connections.fill();
    final out = StringBuffer(heading);
    for (final c in connections) {
      final on = given.where((p) => p.noteId == c.noteId && p.page == c.page && p.at == null).firstOrNull;
      if (on == null) continue;
      final line = '\n- ${c.text} ${on.mark}';
      if (out.length + line.length + 2 > budget ~/ 10) break;
      out.write(line);
    }
    return out.length == heading.length ? '' : '$out';
  }

  /// The same with only the passages that fit [budget] characters, the ones that fit the question best first in line, kept in their order.
  /// What a model is given and what is named as its sources both come from this.
  Retrieval fitting(int budget) {
    // (room for the connections; with fewer passages they only get shorter)
    final beside = _connectionsFor(budget, passages);
    final room = beside.isEmpty ? budget : budget - beside.length - 2;
    final order = [for (var i = 0; i < passages.length; i++) i]..sort((a, b) => passages[b].rank != passages[a].rank ? passages[b].rank.compareTo(passages[a].rank) : a.compareTo(b));
    final keep = <int>{};
    final marks = <String>{};
    var used = 0;
    for (final i in order) {
      final p = passages[i];
      final cost = p.text.length + 1 + (marks.contains(p.mark) ? 0 : p.mark.length + 3);
      if (used + cost > room && keep.isNotEmpty) continue;
      keep.add(i);
      marks.add(p.mark);
      used += cost;
    }
    return withPassages([for (var i = 0; i < passages.length; i++) if (keep.contains(i)) passages[i]]);
  }

  /// The passages as the assistant reads them, each marked with its note and page, as much as fits in [budget] characters.
  String render(int budget) {
    final out = StringBuffer();
    String? last;
    final given = fitting(budget).passages;
    for (final p in given) {
      if (p.mark != last) {
        if (out.isNotEmpty) out.write('\n\n');
        out.write('${p.mark}\n');
        last = p.mark;
      } else {
        out.write('\n');
      }
      out.write(p.text);
    }
    final beside = _connectionsFor(budget, given);
    if (beside.isNotEmpty) out.write('\n\n$beside');
    return out.toString();
  }
}

/// The text of note [id] cut into passages: the title, the written document, the text boxes and the text of the PDF, each
/// with its page. A locked note has none. With [spoken], also what was said in its recordings (see [spokenChunks]): the assistant and the
/// search read that; what is made of a note, its maps and its "changed since" do not.
///
/// Summaries and facts are kept with the hash of this text: what it gives must not change (the search has `passagesForSearch`).
Future<List<DocChunk>> chunksOfNote(NoteRepository notes, String id, {bool spoken = false}) async {
  if (await notes.locks.lockModeOf(id) != 0) return const [];
  final chunks = <DocChunk>[];
  for (final s in await notes.text.searchSources(noteId: id)) {
    if (s.place == SearchPlace.pdfName || s.text.trim().isEmpty) continue;
    final page = s.page >= 0 ? s.page : null;
    final label = s.place == SearchPlace.title ? tr('Title') : tr('Page {n}', {'n': (page ?? 0) + 1});
    // (what was read from handwriting is marked as such, for the model and the person)
    chunks.addAll(chunkText(label, page, s.place == SearchPlace.handwriting ? '$handwritingMark${s.text.trim()}' : s.text));
  }
  // the formulas read in the handwriting, a page's together
  final formulas = <int, List<String>>{};
  for (final f in await notes.text.inkFormulas(id)) {
    formulas.putIfAbsent(f.page, () => []).add('$handwritingMark\$${f.latex.trim()}\$');
  }
  for (final e in formulas.entries) {
    chunks.addAll(chunkText(tr('Page {n}', {'n': e.key + 1}), e.key, e.value.join('\n')));
  }
  if (spoken) chunks.addAll(await spokenChunks(notes, id));
  return chunks;
}

/// What was said in the recordings of note [id] as passages marked with their moments (`▶ 14:32`); nothing of a locked note.
Future<List<DocChunk>> spokenChunks(NoteRepository notes, String id) async => [
      for (final p in await AudioRepository.of(notes.database)?.spokenOf(id) ?? const <SpokenPassage>[]) DocChunk(p.label, null, p.text, audioId: p.audioId, at: p.startMs),
    ];

/// Finds what the notes say about a question in one stage: every note is cut into passages once, each with a vector of its own, kept
/// until the note changes (made in the background while the app is idle, see [startIndexing]); a question is matched against all
/// passages at once, by words and vectors fused by rank. Without a sentence model the words alone decide.
///
/// Of a kept passage only the hashes of its words and its vector in eight bits are held in memory (see `passage_index.dart`); its
/// text and exact vector are read for the passages a question comes to, the best by either order first. A note whose kept passages
/// are behind its text is cut up again from the text. A locked note is in neither.
class NoteKnowledge {
  final NoteRepository _notes;
  final TextEmbedder _embedder;
  final NoteSorter _sorter;

  /// Whether the sentence model is there to read with.
  final bool Function() ready;

  /// The library of sources: a question that names one (an author, a title, a key) is answered with the notes that cite it.
  final CitationService? citations;

  /// The most notes held in memory (see [_index]); what bounds it in practice is [maxPassages].
  static const defaultMaxCachedNotes = 1 << 30;

  /// The most notes held by this instance, the least recently used let go first.
  final int maxCachedNotes;

  /// The most passages a question looks in, the newest notes first: beyond that, older notes are left out.
  final int maxPassages;

  /// The most of those that are compared by meaning as well; beyond that, a passage is found by its words.
  final int maxVectors;

  /// How many of the passages that look closest by their eight bits, and how many of the best by their words, are read for a question
  /// to be compared exactly.
  static const rescoredByVector = 600, rescoredByWords = 100;

  /// Whether the relations between the concepts are followed whatever [conceptBoostSetting] says; null: as the setting says.
  final bool? conceptBoost;

  Future<bool> _followsConcepts() async => conceptBoost ?? await _notes.settings.get(conceptBoostSetting) != '0';

  NoteKnowledge(this._notes, this._embedder, this._sorter,
      {required this.ready, this.citations, this.maxCachedNotes = defaultMaxCachedNotes, int? maxPassages, int? maxVectors, this.conceptBoost})
      : maxPassages = maxPassages ?? (_little ? 150000 : 400000),
        maxVectors = maxVectors ?? (_little ? 40000 : 100000) {
    _listen(this);
  }

  /// Whether an app may hold little memory here: in a browser, and on a phone or tablet.
  static bool get _little => kIsWeb || defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;

  /// The instances that hold something of notes: weakly, so that one made for a single look goes with it.
  static final List<WeakReference<NoteKnowledge>> _all = [];
  // (one for the whole app, for as long as it runs)
  // ignore: cancel_subscriptions
  static StreamSubscription<String>? _locks;

  /// Has [one] let go of what it holds of a note as soon as its lock changes (see [_forget]).
  static void _listen(NoteKnowledge one) {
    _all.removeWhere((r) => r.target == null);
    _all.add(WeakReference(one));
    _locks ??= noteLockChangedStream.listen((id) {
      for (final r in _all) {
        r.target?._forget(id);
      }
    });
  }

  /// Counts for each note how often it was let go, so that one being loaded meanwhile is not kept.
  final Map<String, int> _letGo = {};

  void _forget(String id) {
    _letGo[id] = (_letGo[id] ?? 0) + 1;
    _drop(id);
    _checked.remove(id);
    _wanted.remove(id);
    _noteVectors?.remove(id);
    _passageVectors?.remove(id);
  }

  /// The notes that cite a source the question names, each with those sources. A source is named by its key, by the family name of
  /// one of its authors, or by two of the telling words of its title.
  Future<Map<String, List<CitationSource>>> _citingNotes(String question) async {
    final library = citations;
    if (library == null || !library.enabled() || library.sources.isEmpty) return const {};
    final asked = question.toLowerCase();
    final tokens = {for (final m in RegExp(r'[\p{L}\p{N}_:.\-/]+', unicode: true).allMatches(asked)) m[0]!.replaceFirst(RegExp(r'[.:\-/]+$'), '')};
    final words = {for (final m in RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(asked)) m[0]!};
    final named = <CitationSource>[
      for (final s in library.sources)
        if (tokens.contains(s.id.toLowerCase()) ||
            [...s.authors, ...s.editors].any((p) => p.family.length >= 3 && p.family.toLowerCase().split(RegExp(r'\s+')).every(words.contains)) ||
            telltaleWords(s.title).where((w) => w.length >= 4 && words.contains(w)).toSet().length >= 2)
          s,
    ];
    if (named.isEmpty) return const {};
    final byKey = {for (final s in named) s.id: s};
    final out = <String, List<CitationSource>>{};
    for (final e in (await _notes.knowledge.noteCitations(isSource: library.has)).entries) {
      final hits = [for (final k in e.value) ?byKey[k]];
      if (hits.isNotEmpty) out[e.key] = hits;
    }
    return out;
  }

  /// What the kept passages are marked as read by: the sentence model and the form of what it was given (see [textsToEmbed]; counted up
  /// when that or the cut of the passages changes, so that they are all made again). Empty without a model.
  String get _readBy => ready() ? '${_embedder.modelId}#2' : '';

  static List<String> _toEmbed(List<StoredChunk> rows) => textsToEmbed([for (final r in rows) (page: r.page, said: r.label.startsWith(spokenMark), text: r.text)]);

  /// The vectors of [rows] by what the model was given.
  static Map<String, Float32List> _vectorsOf(List<StoredChunk> rows) {
    final texts = _toEmbed(rows);
    return {for (final (i, r) in rows.indexed) vectorKey(texts[i]): ?r.vector};
  }

  /// The passages of note [id], made now if there are none or the note has changed since. Returns how many there are.
  Future<int> analyse(String id) async => (await _analyse(id)).passages;

  final Map<String, Future<void>> _analysing = {};

  /// [analyse], how many passages were written and how many of them the sentence model read. One at a time for a note.
  Future<({int passages, int written, int embedded})> _analyse(String id) {
    final before = _analysing[id] ?? Future<void>.value();
    final made = before.then((_) => _make(id));
    _analysing[id] = made.then((_) {}, onError: (Object _) {});
    return made;
  }

  Future<({int passages, int written, int embedded})> _make(String id) async {
    // (from here on a change marks the kept passages as behind again)
    await _notes.knowledge.beginChunks(id);
    final pieces = [for (final c in await passagesForSearch(_notes, id)) StoredChunk(c.page, c.where, c.text, null, audioId: c.audioId, at: c.at)];
    final model = _readBy;
    final hash = NoteSorter.hashOf(pieces.map((p) => '${p.label}|${p.text}').join('\n'));
    final state = await _notes.knowledge.chunkState(id);
    if (state != null && state.textHash == hash && (state.model == model || model.isEmpty) && await _notes.knowledge.chunksHaveTerms(id, passageTermsVersion)) {
      await _notes.knowledge.settleChunks(id);
      return (passages: pieces.length, written: 0, embedded: 0);
    }

    // (what the model has read before is not read again: a change of one line costs one passage, not the whole note; without a model
    // the vectors there are stay)
    final read = model.isNotEmpty ? model : state?.model ?? '';
    final kept = {if (read.isNotEmpty && state?.model == read) ..._vectorsOf(await _notes.knowledge.chunksOf(id))};
    final texts = _toEmbed(pieces);
    final chunks = <StoredChunk>[];
    var embedded = 0;
    for (final (i, p) in pieces.indexed) {
      var vector = kept[vectorKey(texts[i])];
      if (vector == null && model.isNotEmpty) {
        vector = kept[vectorKey(texts[i])] = await _embedder.embed(texts[i]);
        embedded++;
      }
      chunks.add(StoredChunk(p.page, p.label, p.text, vector, terms: PassageTerms(rankTerms(p.text)).toBytes(), audioId: p.audioId, at: p.at));
    }
    // (kept vectors of a model that is not there stay under its name when every passage still has one)
    final under = model.isNotEmpty || chunks.any((c) => c.vector == null) ? model : read;
    await _notes.knowledge.saveChunks(id, under, hash, chunks);
    return (passages: chunks.length, written: chunks.length, embedded: embedded);
  }

  /// [text] read by the sentence model; null when there is none (the words alone decide then).
  Future<Float32List?> embed(String text) async {
    if (!ready()) return null;
    try {
      return await _embedder.embed(text);
    } catch (e) {
      return null;
    }
  }

  Map<String, Float32List>? _noteVectors;
  DateTime? _noteVectorsAt;
  String? _noteVectorsModel;

  /// Reads the kept vectors again at the next [similarNotes] (a test, or after many notes were read).
  void forgetVectors() {
    _noteVectors = null;
    _passageVectors = null;
  }

  /// The standard for how close (cosine) a note has to be to what is being written to be named as saying something similar (the
  /// person can choose another, see `EchoPrefs`).
  static const similarFrom = 0.5;

  /// The notes (other than [exceptNote]) that say something like [text], the closest first: by the vectors kept for whole notes (the
  /// sorting of notes and the assistant make them). Nothing is read here except [text] itself and, to fill the gaps over time, up to
  /// [learn] notes that have no vector yet (the newest first) - a pause in writing is not the time to read a whole library. Empty
  /// when there is no sentence model.
  Future<List<({String noteId, double score})>> similarNotes(String text, {required String exceptNote, int max = 3, int learn = 2, double from = similarFrom}) async {
    if (!ready()) return const [];
    if (max <= 0) return const [];
    final clean = text.trim();
    if (clean.length < 40) return const [];
    final Float32List qv;
    try {
      qv = await _embedder.embed(clean.length > 2000 ? clean.substring(0, 2000) : clean);
    } catch (_) {
      return const [];
    }
    final now = DateTime.now();
    final model = _embedder.modelId;
    if (_noteVectors == null || _noteVectorsModel != model || _noteVectorsAt == null || now.difference(_noteVectorsAt!) > const Duration(minutes: 2)) {
      _noteVectors = Map.of(await _notes.knowledge.noteEmbeddings(model));
      _noteVectorsAt = now;
      _noteVectorsModel = model;
    }
    final vectors = _noteVectors!;
    final open = <String>{};
    final missing = <String>[];
    for (final n in await _notes.listNotes()) {
      if (n.locked) continue;
      open.add(n.id);
      if (n.id != exceptNote && !vectors.containsKey(n.id)) missing.add(n.id);
    }
    for (final id in missing.take(learn)) {
      try {
        final v = await _sorter.vectorOf(id);
        if (v != null) vectors[id] = v;
      } catch (_) {
        break; // (the model went away)
      }
    }
    final scored = [
      for (final e in vectors.entries)
        if (e.key != exceptNote && open.contains(e.key)) (noteId: e.key, score: cosine(qv, e.value)),
    ].where((e) => e.score >= from).toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return scored.take(max).toList();
  }

  /// Clears all cached note vectors, passage vectors, and in-memory passage indexes.
  void clearCache() {
    forgetVectors();
    forgetIndex();
  }

  Map<String, List<_Echo>>? _passageVectors;
  DateTime? _passageVectorsAt;
  String? _passageVectorsModel;

  /// The vectors (in eight bits, of the model in use) of the written passages of the notes [ids], newest first and as many as
  /// [maxVectors], held for a couple of minutes.
  Future<Map<String, List<_Echo>>> _passagesOfAll(List<String> ids, String model) async {
    final now = DateTime.now();
    final held = _passageVectors;
    if (held != null && _passageVectorsModel == model && _passageVectorsAt != null && now.difference(_passageVectorsAt!) < const Duration(minutes: 2)) return held;
    final all = <String, List<_Echo>>{};
    final read = (await _notes.knowledge.chunkStatesOfAll(ids, model)).keys.toSet();
    final wanted = [for (final id in ids) if (read.contains(id)) id];
    var count = 0;
    for (var from = 0; from < wanted.length && count < maxVectors; from += 100) {
      final part = wanted.sublist(from, math.min(from + 100, wanted.length));
      for (final r in await _notes.knowledge.chunkIndexRows(part)) {
        final bytes = r['vector'] as Uint8List?;
        // (the echoes are of what was written)
        if (bytes == null || (r['label'] as String).startsWith(spokenMark)) continue;
        (all[r['note_id'] as String] ??= []).add((idx: r['idx'] as int, page: r['page'] as int?, small: SmallVector(_floats(bytes))));
        count++;
      }
    }
    _passageVectors = all;
    _passageVectorsAt = now;
    _passageVectorsModel = model;
    return all;
  }

  static Float32List _floats(Uint8List bytes) => Float32List.fromList(Float32List.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes ~/ 4));

  /// The passages (other than those of [exceptNote]) that say something like [text], the best passage of each note, the closest first:
  /// [page] is the page the passage is on (null for a title or a note that is only known as a whole) and [snippet] its first words. A
  /// note that has no kept passage vectors yet is matched by its whole-note vector (no page, no snippet). Nothing is read by the
  /// sentence model here but [text]. Empty when there is no sentence model.
  Future<List<({String noteId, int? page, String snippet, double score})>> similarPassages(String text, {required String exceptNote, int max = 3, double from = similarFrom}) async {
    if (!ready() || max <= 0) return const [];
    final clean = text.trim();
    if (clean.length < 40) return const [];
    final Float32List qv;
    try {
      qv = await _embedder.embed(clean.length > 2000 ? clean.substring(0, 2000) : clean);
    } catch (_) {
      return const [];
    }
    final model = _embedder.modelId, by = _readBy;
    final notes = [for (final n in await _notes.listNotes()) if (!n.locked && n.id != exceptNote) n]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final open = [for (final n in notes) n.id];
    final passages = await _passagesOfAll(open, by);
    // which notes come close by the eight bits, and the passages of each that may be its best
    const slack = 0.03;
    final smalls = [for (final id in open) for (final e in passages[id] ?? const <_Echo>[]) e.small];
    final rough = smalls.length > _isolateThreshold ? await _roughlyApart(qv, smalls) : _roughly(qv, smalls);
    final close = <({String id, double best, List<_Echo> near, List<double> scores})>[];
    var at = 0;
    for (final id in open) {
      final of = passages[id] ?? const <_Echo>[];
      if (of.isEmpty) continue;
      final scores = rough.sublist(at, at += of.length);
      final best = scores.reduce(math.max);
      if (best >= from - slack) close.add((id: id, best: best, near: [for (final (i, e) in of.indexed) if (scores[i] >= best - slack) e], scores: scores));
    }
    close.sort((a, b) => b.best.compareTo(a.best));
    final wanted = close.take(max * 3 + 5).toList();
    final rows = wanted.isEmpty ? const <String, Map<int, ({String text, Uint8List? terms, Float32List? vector})>>{} : await _notes.knowledge.chunkTexts({for (final c in wanted) c.id: [for (final e in c.near) e.idx]});
    final candidates = <({String noteId, int? page, String text, Float32List vector})>[
      for (final c in wanted)
        for (final e in c.near)
          if (rows[c.id]?[e.idx] case final r? when r.vector != null) (noteId: c.id, page: e.page, text: r.text, vector: r.vector!),
    ];
    // notes without passage vectors: the vector of the whole note
    final fallback = <String, Float32List>{};
    if (open.any((id) => !passages.containsKey(id))) {
      if (_noteVectors == null || _noteVectorsModel != model) {
        _noteVectors = Map.of(await _notes.knowledge.noteEmbeddings(model));
        _noteVectorsAt = DateTime.now();
        _noteVectorsModel = model;
      }
      for (final id in open) {
        if (passages.containsKey(id)) continue;
        final v = _noteVectors![id];
        if (v != null) fallback[id] = v;
      }
    }
    return _scoreSimilarPassages(qv, candidates, fallback, from, max);
  }

  static String _snippetOf(String text) {
    var t = text.replaceFirst(handwritingMark, '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.length > 120) t = '${t.substring(0, 120).trimRight()}...';
    return t;
  }

  final ValueNotifier<({int done, int total})> _indexProgress = ValueNotifier((done: 0, total: 0));

  /// How far [indexMissing] has come: notes read of those that had no vectors when it started.
  ValueListenable<({int done, int total})> get indexProgress => _indexProgress;
  bool _indexingMissing = false;

  /// Reads the notes that have no passage vectors (or none of the model in use) one at a time, a short rest between them so that the
  /// screen does not stall, and also the whole-note vector of those that lack it. Stops when the model is not ready or [stop] says so.
  /// A second call while one is running does nothing. Returns how many notes were read.
  Future<int> indexMissing({bool Function()? stop, Duration rest = const Duration(milliseconds: 50)}) async {
    if (_indexingMissing || !ready()) return 0;
    _indexingMissing = true;
    var done = 0;
    try {
      final model = _embedder.modelId, by = _readBy;
      final wholes = await _notes.knowledge.noteEmbeddings(model);
      final open = [for (final n in await _notes.listNotes()) if (!n.locked) n.id];
      final states = await _notes.knowledge.chunkStatesOfAll(open, by);
      final todo = <String>[
        for (final id in open)
          if (!states.containsKey(id) || !wholes.containsKey(id)) id,
      ];
      _indexProgress.value = (done: 0, total: todo.length);
      for (final id in todo) {
        if (!ready() || (stop?.call() ?? false)) break;
        try {
          if (!states.containsKey(id)) await analyse(id);
          if (!wholes.containsKey(id)) await _sorter.vectorOf(id);
        } catch (_) {
          break; // (the model went away: the next start tries again)
        }
        done++;
        _indexProgress.value = (done: done, total: todo.length);
        await Future<void>.delayed(rest);
      }
      if (done > 0) {
        _passageVectors = null;
        _noteVectors = null;
      }
    } finally {
      _indexingMissing = false;
    }
    return done;
  }

  /// The vectors that were kept for the passages of note [id] the last time it was read (by what was read of each, see [textsToEmbed]), with the model
  /// that is in use now. Nothing is read here: a passage that changed since has none, and is read by the one who asks (see
  /// `AssistantChat`), which is far less than reading the whole note again for each change.
  Future<Map<String, Float32List>> keptVectors(String id) async {
    if (!ready()) return const {};
    final state = await _notes.knowledge.chunkState(id);
    if (state == null || state.model != _readBy) return const {};
    return _vectorsOf(await _notes.knowledge.chunksOf(id));
  }

  static const _rrfK = 60;

  /// What is held in memory of the passages of each note (the words and the vectors), made again for a note that changed.
  final Map<String, _NoteIndex> _index = {};

  /// The passages held, one built from text (with its text and exact vector) counting for [_textWeight] kept ones.
  int _weight = 0;
  static const _textWeight = 5;

  /// Number of notes currently held in the in-memory LRU passage index.
  @visibleForTesting
  int get cachedNoteCount => _index.length;

  /// Ids currently held in the in-memory LRU passage index, ordered least-recently-used first.
  @visibleForTesting
  List<String> get cachedNoteIds => _index.keys.toList();

  /// How many passages of the notes held still have their text in memory.
  @visibleForTesting
  int get cachedTextCount => _index.values.fold(0, (sum, n) => sum + n.entries.where((e) => e.text != null).length);

  _NoteIndex? _touchIndex(String id) {
    final entry = _index.remove(id);
    if (entry != null) _index[id] = entry;
    return entry;
  }

  void _drop(String id) {
    final gone = _index.remove(id);
    if (gone != null) _weight -= gone.weight;
  }

  void _putIndex(String id, _NoteIndex entry) {
    _drop(id);
    // (one that no longer fits is not kept, rather than pushing out one that the same question needs again)
    if (maxCachedNotes <= 0 || _weight + entry.weight > maxPassages) return;
    _index[id] = entry;
    _weight += entry.weight;
    while (_index.length > maxCachedNotes) {
      _drop(_index.keys.first);
    }
  }

  /// Bumped to make everything held out of date at once ([forgetIndex]).
  int _epoch = 0;

  /// Forgets what is held in memory for the passages (a test, or after the notes were changed behind its back).
  void forgetIndex() {
    _index.clear();
    _weight = 0;
    _checked.clear();
    _warmed = false;
    _epoch++;
  }

  /// Forgets what is held for note [id] (it is made again at the next question or the next round of the background).
  void invalidate(String id) => _drop(id);

  bool _valid(_NoteIndex? i, NoteSummary n, String model) => i != null && i.epoch == _epoch && i.textVersion == _textVersionOf(n.id) && i.stamp == n.updatedAt && (model.isEmpty || i.model == model);

  /// Both count up only: text read from the PDF or the handwriting, and what was said.
  int _textVersionOf(String id) => _notes.text.textVersionOf(id) + (AudioRepository.of(_notes.database)?.saidVersionOf(id) ?? 0);

  /// The recording and moment of the passage of note [id] marked [label], when it is something that was said (as far as it is held).
  ({String audioId, int at})? momentOf(String id, String label) {
    for (final e in _touchIndex(id)?.entries ?? const <_Entry>[]) {
      if (e.label == label && e.at != null) return (audioId: e.audioId, at: e.at!);
    }
    return null;
  }

  /// Notes whose kept passages did not fit what was held of them: cut up from their text the next time.
  final Set<String> _fromText = {};

  /// Holds the passages of those of [notes] that are not held as they are now: what was kept of them when that is up to date, else from
  /// their text and the vectors kept before. Nothing is read by the sentence model here (a passage without a vector is found by its
  /// words, until the background has read it). [again]: also what is held already. [notes] come the newest first: past [maxPassages]
  /// the rest is left out, and past [maxVectors] the rest is held by its words alone.
  ///
  /// Returns the index entries for all requested [notes] so callers stay accurate also for those not kept.
  Future<Map<String, _NoteIndex>> _hold(List<NoteSummary> notes, String model, {bool again = false}) async {
    final result = <String, _NoteIndex>{};
    final missing = <NoteSummary>[];
    var passages = 0, vectors = 0;
    for (final n in notes) {
      final cached = _touchIndex(n.id);
      if (!again && _valid(cached, n, model)) {
        result[n.id] = cached!;
        passages += cached.entries.length;
        vectors += cached.entries.where((e) => e.hasVector).length;
      } else {
        missing.add(n);
      }
    }
    if (missing.isEmpty) return result;
    final epoch = _epoch;
    final versions = {for (final n in missing) n.id: _textVersionOf(n.id)};
    final letGo = {for (final n in missing) n.id: _letGo[n.id] ?? 0};
    final pause = Stopwatch()..start();
    Future<void> breathe() async {
      // (a big library is a lot of text: the screen gets its turn in between)
      if (missing.length > 8 && pause.elapsedMilliseconds > 12) {
        await Future<void>.delayed(Duration.zero);
        pause.reset();
      }
    }

    void keep(NoteSummary n, List<_Entry> entries, {required bool read, required bool kept}) {
      final built = _NoteIndex(n.updatedAt, model, epoch, versions[n.id]!, entries, read: read, weight: entries.length * (kept ? 1 : _textWeight));
      if ((_letGo[n.id] ?? 0) == letGo[n.id]) _putIndex(n.id, built);
      result[n.id] = built;
      passages += entries.length;
      vectors += entries.where((e) => e.hasVector).length;
    }

    // first what was kept and is up to date
    final rest = <NoteSummary>[];
    for (var from = 0; from < missing.length; from += 100) {
      final part = missing.sublist(from, math.min(from + 100, missing.length));
      final fresh = await _notes.knowledge.freshChunks([for (final n in part) if (!_fromText.contains(n.id)) n.id], model);
      final rows = <String, List<Map<String, Object?>>>{};
      if (fresh.isNotEmpty) {
        for (final r in await _notes.knowledge.chunkIndexRows([...fresh])) {
          (rows[r['note_id'] as String] ??= []).add(r);
        }
      }
      final labels = <int?, String>{};
      for (final n in part) {
        if (!fresh.contains(n.id)) {
          rest.add(n);
          continue;
        }
        if (passages >= maxPassages) break;
        final entries = <_Entry>[];
        var complete = true, read = true;
        for (final r in rows[n.id] ?? const <Map<String, Object?>>[]) {
          final terms = PassageTerms.fromBytes(r['terms'] as Uint8List?);
          if (terms == null) {
            complete = false;
            break;
          }
          final page = r['page'] as int?, at = r['at_ms'] as int?;
          final bytes = r['vector'] as Uint8List?;
          final small = model.isNotEmpty && bytes != null && vectors + entries.length < maxVectors ? SmallVector(_floats(bytes)) : null;
          if (model.isNotEmpty && small == null) read = false;
          // (the labels in the language of the app as it is now)
          final label = at != null ? r['label'] as String : labels[page] ??= page == null ? tr('Title') : tr('Page {n}', {'n': page + 1});
          entries.add(_Entry(n.id, r['idx'] as int, page, label, terms, small: small, audioId: r['audio_id'] as String, at: at));
        }
        if (complete) {
          keep(n, entries, read: read, kept: true);
        } else {
          rest.add(n);
        }
      }
      await breathe();
    }
    if (rest.isEmpty) return result;

    // then from the text, the notes that changed or were never cut up
    // (many notes, as before the background was through them: their text in a few queries, not in a few for each of them)
    final many = rest.length > 8;
    final ids = {for (final n in rest) n.id};
    final sources = <String, List<SearchSource>>{};
    if (many) {
      for (final s in await _notes.text.searchSources()) {
        if (ids.contains(s.noteId)) (sources[s.noteId] ??= []).add(s);
      }
    }
    final extra = many ? await _notes.text.notesWithFormulasOrSound() : null;
    final documents = many ? await _notes.text.documentPages() : const <String, int>{};
    for (var from = 0; from < rest.length; from += 100) {
      final part = rest.sublist(from, math.min(from + 100, rest.length));
      final kept = model.isEmpty ? const <String, List<StoredChunk>>{} : await _notes.knowledge.chunksOfAll([for (final n in part) n.id], model);
      for (final n in part) {
        if (passages >= maxPassages) return result;
        final chunks = await passagesForSearch(_notes, n.id,
            sources: many ? sources[n.id] ?? const [] : null, documentPage: documents[n.id], formulas: extra?.formulas.contains(n.id) ?? true, spoken: extra?.sound.contains(n.id) ?? true);
        final rows = kept[n.id] ?? const <StoredChunk>[];
        final byText = _vectorsOf(rows);
        final texts = byText.isEmpty ? null : textsToEmbed([for (final c in chunks) (page: c.page, said: c.at != null, text: c.text)]);
        final entries = <_Entry>[];
        for (final (i, c) in chunks.indexed) {
          final vector = texts == null || vectors + i >= maxVectors ? null : byText[vectorKey(texts[i])];
          entries.add(_Entry(n.id, i, c.page, c.where, PassageTerms(rankTerms(c.text)), text: c.text, vector: vector, audioId: c.audioId, at: c.at));
        }
        // (what is kept has to be the same passages in the same places: the echoes go by it)
        final read = model.isEmpty ||
            (rows.length == entries.length && entries.indexed.every((e) => e.$2.vector != null && rows[e.$1].text == e.$2.text && rows[e.$1].label == e.$2.label && rows[e.$1].page == e.$2.page));
        keep(n, entries, read: read, kept: false);
        await breathe();
      }
    }
    return result;
  }

  /// Reads from the database the text and exact vector of those of [all] at [at] that are held without, in place.
  Future<void> _read(List<_Entry> all, Iterable<int> at) async {
    final wanted = <String, List<int>>{};
    final open = [for (final i in at) if (all[i].text == null) i];
    for (final i in open) {
      (wanted[all[i].noteId] ??= []).add(all[i].idx);
    }
    if (wanted.isEmpty) return;
    final rows = await _notes.knowledge.chunkTexts(wanted);
    for (final i in open) {
      final e = all[i];
      final r = rows[e.noteId]?[e.idx];
      if (r == null || !listEquals(r.terms, e.terms.toBytes())) throw _Changed(e.noteId);
      all[i] = e.filled(r.text, e.small == null ? null : r.vector);
    }
  }

  /// Notes that a question looked in before the sentence model had read them: the background reads them first.
  final Set<String> _wanted = {};

  bool _indexing = false;
  int _left = 0;

  /// The notes the background has found read as they are (or has read), each as it was then: it looks at one again when it changed.
  final Map<String, (DateTime, int, String)> _checked = {};

  /// Whether the newest notes were taken into memory since the start (or since [forgetIndex]).
  bool _warmed = false;

  /// How many notes a round of the background looks at, at most, when there is nothing to make of them.
  static const _checksPerRound = 50;

  /// Has the sentence model read up to [batch] notes it has not read as they are; with [pdf] it first reads the text of the PDFs not
  /// read yet, so that it is part of what the notes say. Notes that did not change are only looked at, and none is held in memory for
  /// that; once, when all are done, the newest ones are taken into memory. Returns how many notes are left to look at.
  /// Meant to be called again and again while the app is idle (see [startIndexing]); it does nothing while another call is running.
  Future<int> indexInBackground({int batch = 5, bool pdf = true, bool Function()? stop}) async {
    if (_indexing) return _left;
    _indexing = true;
    try {
      if (pdf) {
        final indexer = PdfIndexer(_notes);
        if (await indexer.pending() > 0) {
          await indexer.run(stop: stop);
        }
      }
      final model = _readBy;
      final open = [for (final n in await _notes.listNotes()) if (!n.locked) n]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      (DateTime, int, String) asItIs(NoteSummary n) => (n.updatedAt, _textVersionOf(n.id), model);
      final unchecked = [for (final n in open) if (_checked[n.id] != asItIs(n)) n];
      final todo = [for (final n in unchecked) if (_wanted.contains(n.id)) n, for (final n in unchecked) if (!_wanted.contains(n.id)) n];
      _left = todo.length;
      var made = 0, seen = 0, written = 0;
      for (final n in todo) {
        if (made >= batch || seen >= math.max(batch, _checksPerRound) || written >= math.max(batch * 100, 2000) || (stop?.call() ?? false)) break;
        final now = asItIs(n);
        try {
          final done = await _analyse(n.id);
          if (done.written > 0) {
            _drop(n.id);
            _fromText.remove(n.id);
          }
          if (done.embedded > 0) made++;
          written += done.written;
        } catch (_) {
          break; // (the model went away: the next round tries again)
        }
        _checked[n.id] = now;
        _wanted.remove(n.id);
        _left--;
        seen++;
      }
      if (_left == 0 && !_warmed && !(stop?.call() ?? false)) {
        _warmed = true;
        await _hold(open.take(maxCachedNotes).toList(), model);
      }
      return _left;
    } finally {
      _indexing = false;
    }
  }

  Timer? _indexTimer;
  bool _indexStopped = true;

  /// Keeps the passages of all notes up to date while the app is idle: a first look [first] after the start, then a few notes at a
  /// time, [gap] apart while there are notes to do and [rest] apart after (to see what changed). Nothing is done while [active] says no.
  void startIndexing({bool Function()? active, Duration first = const Duration(seconds: 20), Duration gap = const Duration(seconds: 3), Duration rest = const Duration(minutes: 5)}) {
    stopIndexing();
    _indexStopped = false;
    void next(Duration after) {
      _indexTimer = Timer(after, () async {
        if (_indexStopped) return;
        var left = 0;
        try {
          if (active?.call() ?? true) left = await indexInBackground(stop: () => _indexStopped);
        } catch (_) {
          // (it tries again at the next round)
        }
        if (!_indexStopped) next(left > 0 ? gap : rest);
      });
    }

    next(first);
  }

  void stopIndexing() {
    _indexStopped = true;
    _indexTimer?.cancel();
    _indexTimer = null;
  }

  /// How much of the question a text has whose words are told by [has], 0 to 1: a word few passages have counts for more ([weights]).
  static double _overlap(Map<String, double> weights, bool Function(String term) has) {
    var sum = 0.0, all = 0.0;
    for (final e in weights.entries) {
      all += e.value;
      if (has(e.key)) sum += e.value;
    }
    return all == 0 ? 0 : sum / all;
  }

  /// The names a note is known by besides what is in it: its title, the folders it is in and its tags.
  Future<Map<String, Set<String>>> _namesOf(List<NoteSummary> notes) async {
    final folders = {for (final f in await _notes.listFolders()) f.id: f};
    final tags = await TagRepository(_notes.database).all();
    final paths = <String, String>{};
    String path(String? id) {
      if (id == null) return '';
      return paths[id] ??= () {
        final names = <String>[], seen = <String>{};
        for (var f = folders[id]; f != null && seen.add(f.id); f = f.parentId == null ? null : folders[f.parentId]) {
          names.add(f.name);
        }
        return names.join(' ');
      }();
    }

    return {for (final n in notes) n.id: rankTerms('${n.title} ${path(n.folderId)} ${(tags[n.id] ?? const <String>{}).join(' ')}').toSet()};
  }

  /// The [notes] closest notes to [question] and from them the best [passages] passages. [status] tells what is going on.
  ///
  /// The passages of all notes are searched at once, by their words (BM25) and by their vectors, and the two orders are fused
  /// (reciprocal rank fusion); a title that fits the question and a note that cites a source it names weigh in. Near-copies are left
  /// out, and with [relevant] a note gives at most three passages (unless the question names it, or only one note is asked for); the
  /// best three get the passage before and after them besides (with [relevant], unless [neighbours] is false: a list of hits has no use for them).
  ///
  /// With [relevant] a note or passage has to be worth reading: a note scores at least [minNote] and half of the best, a passage at
  /// least [minPassage] and [passageShare] of the best, so a question that the notes say nothing about finds nothing, and a narrow one
  /// finds few notes (a question about time is ranked by recency instead, with no such cut). The best matches of a rare word of the
  /// question are kept whatever they score. Without a sentence model the share of the question's words that a passage has is what is cut by.
  ///
  /// With [connect] a question about how things are connected also follows the relations between the concepts (see [conceptBoostSetting]).
  Future<Retrieval> retrieve(String question,
      {int notes = 4, int passages = 8, bool relevant = false, double minNote = 0.2, double minPassage = 0.15, double passageShare = 0.5, double noteShare = 0.5, int perNote = 3, Set<String> prefer = const {}, Set<String>? only, bool neighbours = true, bool connect = true, void Function(String status)? status}) async =>
      (await _retrieveWithHeld(
        question,
        notes: notes,
        passages: passages,
        relevant: relevant,
        minNote: minNote,
        minPassage: minPassage,
        passageShare: passageShare,
        noteShare: noteShare,
        perNote: perNote,
        prefer: prefer,
        only: only,
        neighbours: neighbours,
        connect: connect,
        status: status,
      )).$1;

  /// [_retrieveOnce], again when a note it looked at was changed while it did.
  Future<(Retrieval, Map<String, _NoteIndex>)> _retrieveWithHeld(String question,
      {int notes = 4, int passages = 8, bool relevant = false, double minNote = 0.2, double minPassage = 0.15, double passageShare = 0.5, double noteShare = 0.5, int perNote = 3, Set<String> prefer = const {}, Set<String>? only, bool neighbours = true, bool connect = true, void Function(String status)? status}) async {
    for (var attempt = 0;; attempt++) {
      try {
        return await _retrieveOnce(question,
            notes: notes, passages: passages, relevant: relevant, minNote: minNote, minPassage: minPassage, passageShare: passageShare, noteShare: noteShare, perNote: perNote, prefer: prefer, only: only, neighbours: neighbours, connect: connect, status: status);
      } on _Changed catch (e) {
        if (attempt >= 8) rethrow;
        _fromText.add(e.noteId);
        _drop(e.noteId);
      }
    }
  }

  Future<(Retrieval, Map<String, _NoteIndex>)> _retrieveOnce(String question,
      {int notes = 4, int passages = 8, bool relevant = false, double minNote = 0.2, double minPassage = 0.15, double passageShare = 0.5, double noteShare = 0.5, int perNote = 3, Set<String> prefer = const {}, Set<String>? only, bool neighbours = true, bool connect = true, void Function(String status)? status}) async {
    final perNoteMost = math.max(relevant ? perNote : 4, (passages / notes).ceil() + 1);
    final recent = asksAboutRecent(question);
    // (in a question about time, its words of time and "notes" say nothing about what is in them)
    final terms = questionTerms(recent ? question.replaceAll(_recent, ' ').replaceAll(RegExp(r'\b(?:notes?|notizen?|summar\w*|zusammenfass\w*)\b', caseSensitive: false), ' ') : question);
    final model = _readBy;
    final qv = await embed(question);

    status?.call(tr('Looking for the notes that fit...'));
    final citing = await _citingNotes(question);
    // ([only]: the sources the person chose; nothing outside them is read or given)
    final open = [for (final n in await _notes.listNotes()) if (!n.locked && (only == null || only.contains(n.id))) n]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    // every note takes part, one the sentence model has not read (as it is now) by its words
    final held = await _hold(open, model);
    final unread = {for (final n in open) if (!(held[n.id]?.read ?? true)) n.id};
    final names = await _namesOf(open);
    // how much each word of the question tells: one that few passages have tells more; one that none has, as much as the others on average
    final total = open.fold<int>(0, (n, o) => n + (held[o.id]?.entries.length ?? 0));
    final hashes = {for (final t in terms) t: termHash(t)};
    final found = <String, int>{
      for (final t in terms) t: open.fold<int>(0, (n, o) => n + (held[o.id]?.entries.where((e) => e.terms.has(hashes[t]!)).length ?? 0) + (names[o.id]!.contains(t) ? 1 : 0)),
    };
    final known = [for (final t in terms) if (found[t]! > 0) math.log(1 + total / (1 + found[t]!))];
    final average = known.isEmpty ? 1.0 : known.reduce((a, b) => a + b) / known.length;
    final weights = {for (final t in terms) t: found[t]! > 0 ? math.log(1 + total / (1 + found[t]!)) : average};
    final rare = {for (final t in terms) if (found[t]! > 0 && found[t]! <= math.max(3, total ~/ 100)) t};
    final byNote = <String, ({NoteSummary note, _NoteIndex index, double titleOv})>{
      for (final n in open)
        if (held[n.id] case final i? when i.entries.isNotEmpty) n.id: (note: n, index: i, titleOv: _overlap(weights, names[n.id]!.contains)),
    };
    final all = [for (final h in byNote.values) ...h.index.entries];
    final noteIds = [for (final e in all) e.noteId];
    final idxs = [for (final e in all) e.idx];
    final tfs = [for (final e in all) e.terms];
    // where the passages of each note begin in [all]
    final start = <String, int>{};
    for (var i = 0; i < all.length; i++) {
      start.putIfAbsent(all[i].noteId, () => i);
    }
    final big = all.length > _isolateThreshold;
    final hashed = [for (final t in terms) hashes[t]!];
    final bm = big ? await _byWordsApart(tfs, hashed) : _byWords(tfs, hashed);
    final hasVector = [for (final e in all) qv != null && e.hasVector];
    final cos = List<double>.filled(all.length, 0);
    if (qv != null) {
      // how close each passage is: exactly where the vector is held, else by its eight bits...
      final exactly = [for (final e in all) e.vector], smalls = [for (final e in all) e.small];
      final rough = big ? await _closenessApart(qv, exactly, smalls) : _closeness(qv, exactly, smalls);
      cos.setAll(0, rough);
      // ...and for those that may come to matter, by the vector itself
      final held = [for (var i = 0; i < all.length; i++) if (all[i].text == null) i];
      List<int> best(List<double> by, int most) => (held.where((i) => by[i] > 0).toList()..sort((a, b) => by[b].compareTo(by[a]))).take(most).toList();
      final again = {...best(rough, rescoredByVector), ...best(bm, rescoredByWords)};
      await _read(all, again);
      for (final i in again) {
        final v = all[i].vector;
        if (v != null) cos[i] = math.max(0, cosine(qv, v));
      }
    }
    final titleOvs = {for (final e in byNote.entries) e.key: e.value.titleOv};
    final citingIds = citing.keys.toSet();
    final checkWeak = relevant && !recent && citing.isEmpty && !byNote.values.any((h) => h.titleOv >= 0.5);
    final limits = qv == null ? null : _fits[_embedder.modelId];
    // (a third order beside words and meaning, for a question about how things are connected)
    final linked = connect && !recent && await _followsConcepts() ? await _connected(question, only) : null;
    final graphRank = <int, int>{};
    final graphBest = <int>[]; // the passage that stands for each of the first pages
    for (final (r, page) in (linked?.pages ?? const <_GraphPage>[]).indexed) {
      // (the passages of a note stand together)
      final from = start[page.noteId] ?? 0, to = from + (byNote[page.noteId]?.index.entries.length ?? 0);
      final on = [for (var i = from; i < to; i++) if (all[i].page == page.page && !all[i].isTitle) i];
      if (on.isEmpty) continue;
      for (final i in on) {
        graphRank[i] = r;
      }
      if (graphBest.length < _graphPassages) {
        await _read(all, on);
        graphBest.add(_quoting(on, all, page.quotes));
      }
    }

    final _ScoreInput input = (
      noteIds: noteIds,
      idxs: idxs,
      cos: cos,
      hasVector: hasVector,
      bm: bm,
      tfs: tfs,
      hashes: hashes,
      qv: qv != null,
      weights: weights,
      rare: rare,
      titleOvs: titleOvs,
      citingIds: citingIds,
      recent: recent,
      checkWeak: checkWeak,
      minPassage: minPassage,
      limits: limits,
      graphRank: graphRank,
    );
    final sp = big ? await _scoresApart(input) : _scoresOf(input);
    // (the graph never brings something in where the notes say nothing that fits)
    if (sp.tooWeak) return (Retrieval(const [], const [], byWords: unread.length), held);
    final weak = sp.weak;
    // (a few, for the case that the answer is among them after all)
    if (weak) passages = math.min(passages, _weakPassages);
    final exact = sp.exactIdx.toSet();
    // (what the relations lead to need not share a word with the question: it is not cut for fitting badly)
    final led = graphBest.toSet();
    exact.addAll(led);
    final ledNotes = {for (final i in led) noteIds[i]};
    final exactNotes = sp.exactNotes;
    final abs = sp.abs;
    final rank = sp.rank;
    final noteAbs = sp.noteAbs;
    final noteRank = sp.noteRank;

    final now = DateTime.now();
    final scored = <({NoteSummary note, double score, double rank})>[];
    for (final h in byNote.values) {
      final id = h.note.id;
      var score = (noteAbs[id] ?? 0) + 0.3 * h.titleOv;
      final ranks = noteRank[id] ?? const <double>[];
      var order = (ranks.toList()..sort((a, b) => b.compareTo(a))).take(2).fold<double>(0, (s, x) => s + x) + 0.3 * h.titleOv;
      if (citing.containsKey(id)) {
        score += 1.0; // it cites what the question is about
        order += 2.0; // (more than a rare word does)
      }
      // (a note that has the one telling word, or whose names are all the question has, is not outdone by several half matches in others)
      if (exactNotes.contains(id) || h.titleOv > 0.99) order += 1.0;
      if (recent) {
        // asked about what is new: with nothing else asked, the newest notes; with a subject, the newest of those that fit it
        final fresh = math.exp(-now.difference(h.note.updatedAt).inHours / (24 * 7));
        score = terms.isEmpty ? score * 0.2 + 1.5 * fresh : score * (0.5 + fresh);
        order = score;
      }
      if (score > 0 && prefer.contains(id)) {
        // (the notes the last answer drew on: a small push for a follow-up, never enough to make a note fit that does not)
        score += 0.05;
        order += 0.1;
      }
      if (score > 0 || ledNotes.contains(id)) scored.add((note: h.note, score: score, rank: order));
    }
    if (relevant && !recent && scored.isNotEmpty) {
      final top = scored.map((c) => c.score).reduce(math.max);
      scored.removeWhere((c) => !citing.containsKey(c.note.id) && !exactNotes.contains(c.note.id) && !ledNotes.contains(c.note.id) && (c.score < minNote || c.score < top * noteShare));
    }
    scored.sort((a, b) => b.rank.compareTo(a.rank));
    final chosen = scored.take(notes).toList();
    // the notes that cite what was asked about are all read, however many (up to a few more)
    for (final c in scored.skip(notes)) {
      if (citing.containsKey(c.note.id) && chosen.length < notes + 4) chosen.add(c);
    }
    for (final c in scored.skip(notes)) {
      if (ledNotes.contains(c.note.id) && !chosen.contains(c) && chosen.length < notes + 2) chosen.add(c);
    }

    status?.call(tr('Reading the closest notes...'));
    final style = citations?.style;
    final chosenIds = {for (final c in chosen) c.note.id};
    // (the background reads first what questions are about: the notes found, or all of the sources the person chose)
    _wanted.addAll(only == null ? chosenIds.where(unread.contains) : unread);
    final folderNames = {for (final f in await _notes.listFolders()) f.id: f.name};
    final folderOf = {for (final c in chosen) c.note.id: folderNames[c.note.folderId] ?? ''};
    final cites = <Passage>[];
    for (final c in chosen) {
      final cs = citing[c.note.id];
      if (cs != null && style != null) {
        // what the note cites is not always in its words (a key, a list at the end): it is told to the assistant as a passage
        final entries = [for (final s in cs) style.entry(s).replaceAll('*', '')];
        cites.add(Passage(c.note.id, c.note.title.isEmpty ? tr('Untitled') : c.note.title, tr('Citations'), null, '${tr('This note cites')}: ${entries.join(' | ')}', 3, rank: 3, folder: folderOf[c.note.id]!));
      }
    }
    final titleOf = {for (final c in chosen) c.note.id: c.note.title.isEmpty ? tr('Untitled') : c.note.title};
    final updated = {for (final c in chosen) c.note.id: c.note.updatedAt};
    // (a title says which note it is, not what is in it: it is given only when nothing else of the note is)
    var hits = <_Hit>[];
    final titles = <_Hit>[];
    for (var i = 0; i < all.length; i++) {
      final e = all[i];
      if (!chosenIds.contains(e.noteId) || (abs[i] <= 0 && !led.contains(i))) continue;
      (e.isTitle ? titles : hits).add(_Hit(i, abs[i], rank[i]));
    }
    if (relevant && !recent) {
      final top = hits.fold<double>(0, (m, h) => math.max(m, h.score));
      hits.removeWhere((h) => !exact.contains(h.at) && (h.score < minPassage || h.score < top * passageShare));
    }
    hits.sort((a, b) => b.rank.compareTo(a.rank));

    // the question names a note when only one was asked for, or when exactly one title is all in the question
    final titled = chosen.where((c) {
      final t = rankTerms(c.note.title).toSet();
      return t.isNotEmpty && terms.containsAll(t);
    }).length;
    final named = notes == 1 || titled == 1;
    final cap = relevant && !named ? math.min(perNoteMost, perNote) : (named ? passages : perNoteMost);
    final picked = <_Hit>[];
    final given = <String, int>{};
    // (places are held free for what the relations lead to)
    var waiting = led.isEmpty ? 0 : hits.where((h) => led.contains(h.at)).length;
    for (final (k, h) in hits.indexed) {
      if (picked.length >= passages) break;
      final noteId = noteIds[h.at];
      if (led.contains(h.at)) {
        waiting--;
      } else if (picked.length >= passages - waiting) {
        continue;
      }
      if ((given[noteId] ?? 0) >= cap) continue;
      if (all[h.at].text == null) await _read(all, [for (final x in hits.skip(k).take(64)) x.at]);
      if (picked.any((p) => _similar(all[p.at], all[h.at]))) continue;
      picked.add(h);
      given[noteId] = (given[noteId] ?? 0) + 1;
    }
    final said = {for (final h in hits) noteIds[h.at]}; // (one left out as a near-copy has been said)
    for (final h in titles) {
      if (picked.length < passages && !said.contains(noteIds[h.at])) picked.add(h);
    }
    await _read(all, [for (final h in picked) h.at]);
    Passage passageOf(_Hit h) {
      final e = all[h.at];
      return Passage(e.noteId, titleOf[e.noteId]!, e.label, e.page, e.text!, h.score, edited: recent ? updated[e.noteId] : null, audioId: e.audioId, at: e.at, rank: h.rank, folder: folderOf[e.noteId]!);
    }

    // the best three with what is just before and after them (a heading, the end of a thought), as far as there is room
    final around = <_Hit>[];
    for (final h in relevant && neighbours ? picked.where((h) => !all[h.at].isTitle).take(3) : const <_Hit>[]) {
      final e = all[h.at];
      final from = start[e.noteId]!, count = byNote[e.noteId]!.index.entries.length;
      for (final j in [e.idx - 1, e.idx + 1]) {
        if (j < 0 || j >= count || all[from + j].isTitle || all[from + j].page != e.page) continue;
        if ([...picked, ...around].any((p) => p.at == from + j)) continue;
        around.add(_Hit(from + j, h.score * 0.5, h.rank * 0.5));
      }
    }
    await _read(all, [for (final h in around) h.at]);
    final best = <({Passage passage, int idx})>[
      for (final c in cites) (passage: c, idx: -1),
      for (final h in [...picked, ...around]) (passage: passageOf(h), idx: all[h.at].idx),
    ];
    // back in the order of the notes, then of the pages, so that what belongs together is read together
    final order = {for (var i = 0; i < chosen.length; i++) chosen[i].note.id: i};
    best.sort((a, b) {
      final byNote = (order[a.passage.noteId] ?? chosen.length).compareTo(order[b.passage.noteId] ?? chosen.length);
      if (byNote != 0) return byNote;
      final byPage = (a.passage.page ?? -1).compareTo(b.passage.page ?? -1);
      return byPage != 0 ? byPage : a.idx.compareTo(b.idx);
    });
    return (Retrieval([for (final c in chosen) (id: c.note.id, title: c.note.title, score: c.score)], [for (final h in best) h.passage], byWords: unread.length, weak: weak, connections: linked?.lines ?? const []), held);
  }

  /// How many pages the relations may lead to, and how many of them are sure of a passage.
  static const _graphPages = 20, _graphPassages = 4;

  /// The most connections told beside the passages.
  static const _mostLines = 12;

  /// For a question about how things are connected (see [asksHowConnected], or one that names two concepts): the pages the relations
  /// lead to from the concepts it names, and the relations between them. Null for any other question, and when nothing was read from
  /// the notes [only] allows.
  Future<({List<_GraphPage> pages, List<ConnectionLine> lines})?> _connected(String question, Set<String>? only) async {
    final ConceptData? data = await ConceptIndex.of(_notes).data(only: only);
    if (data == null) return null;
    final named = data.named(question);
    if (named.isEmpty || (named.length < 2 && !asksHowConnected(question))) return null;
    final at = data.graph.rank([for (final names in named) ...names]);
    final first = data.concepts.length;
    final order = [for (var i = 0; i < data.pages.length; i++) if (at[first + i] > 0) i]
      ..sort((a, b) => at[first + a] != at[first + b] ? at[first + b].compareTo(at[first + a]) : a.compareTo(b));
    final pages = <_GraphPage>[];
    for (final i in order.take(_graphPages)) {
      final (:noteId, :page) = data.pages[i];
      // (the concepts mentioned on the page, those nearest the question first: their words tell which passage of it is meant)
      final here = [for (var e = data.graph.start[first + i]; e < data.graph.start[first + i + 1]; e++) data.graph.neighbour[e]]..sort((a, b) => at[b].compareTo(at[a]));
      pages.add((
        noteId: noteId,
        page: page,
        quotes: [for (final c in here) for (final p in data.concepts[c].places) if (p.noteId == noteId && p.page == page && p.quote.isNotEmpty) p.quote],
      ));
    }
    // between two things that were named, the chains from one to the other; of one, what it needs first and then the rest
    final edges = <int>{};
    if (named.length > 1) {
      for (final chain in data.chains(named[0], named[1])) {
        edges.addAll(chain);
      }
    }
    if (edges.isEmpty) {
      for (final names in named) {
        for (final c in names) {
          edges.addAll(data.edgesOf[c].toList()..sort((a, b) => data.edges[a].kind.index == data.edges[b].kind.index ? a - b : data.edges[a].kind.index - data.edges[b].kind.index));
        }
      }
    }
    return (
      pages: pages,
      lines: [
        for (final e in edges.take(_mostLines))
          for (final p in data.edges[e].evidence.take(1)) (noteId: p.noteId, page: p.page, text: relationLine(data, data.edges[e])),
      ],
    );
  }

  /// Of the passages [on] one page, the one that has the words of one of [quotes]; the first when none does.
  static int _quoting(List<int> on, List<_Entry> all, List<String> quotes) {
    if (on.length == 1) return on.single;
    final texts = {for (final i in on) i: conceptWords(all[i].text!).join(' ')};
    for (final q in quotes) {
      final words = conceptWords(q).join(' ');
      for (final i in on) {
        if (texts[i]!.contains(words)) return i;
      }
    }
    return on.first;
  }

  /// How well the best passage has to fit (its cosine and 0.6 of the share of the question's words it has) to be given at all ([none]), and
  /// to be given without a word of doubt ([sure]). Each model has its own range; measured with tool/retrieval_bench: under `none` are 1 in
  /// 100 of the questions the notes answer. A model that was not measured is judged by the words alone, and nothing is held back.
  static const _fits = {'multilingual-minilm': (none: 0.5, sure: 0.62), 'minilm-l6': (none: 0.4, sure: 0.6)};

  /// The same for the share of the words alone.
  static const _wordsFit = 0.35;
  static const _weakPassages = 4;

  /// The least a note is given in an overview (characters): with less it says nothing.
  static const _overviewLeast = 350;

  /// An overview for a broad question about [subject] (empty: about all of the notes looked in): every note that fits gets a share of
  /// [budget] characters and fills it with its telling sentences, page by page. When there are more notes than there is room for, those
  /// that fit best (or, with no subject, the ones changed last) are given and the titles of others are told ([Retrieval.left]).
  Future<Retrieval> overview(String subject, {required int budget, Set<String>? only, void Function(String status)? status}) async {
    for (var attempt = 0;; attempt++) {
      try {
        return await _overview(subject, budget: budget, only: only, status: status);
      } on _Changed catch (e) {
        if (attempt >= 8) rethrow;
        _fromText.add(e.noteId);
        _drop(e.noteId);
      }
    }
  }

  Future<Retrieval> _overview(String subject, {required int budget, Set<String>? only, void Function(String status)? status}) async {
    final model = _readBy;
    final open = [for (final n in await _notes.listNotes()) if (!n.locked && (only == null || only.contains(n.id))) n]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final terms = questionTerms(subject);
    var byWords = 0;
    final chosen = <({NoteSummary note, List<_Entry> entries})>[];
    if (terms.isEmpty) {
      status?.call(tr('Reading the closest notes...'));
      final held = await _hold(open, model);
      for (final n in open) {
        final entries = [for (final e in held[n.id]?.entries ?? const <_Entry>[]) if (!e.isTitle) e];
        if (entries.isNotEmpty) chosen.add((note: n, entries: entries));
      }
    } else {
      final (found, held) = await _retrieveWithHeld(subject, notes: 200, passages: 600, perNote: 12, relevant: true, neighbours: false, connect: false, noteShare: 0.35, passageShare: 0.35, only: only, status: status);
      byWords = found.byWords;
      final names = await _namesOf(open);
      final notes = {for (final n in open) n.id: n};
      for (final f in found.notes) {
        final n = notes[f.id];
        var entries = [for (final e in held[f.id]?.entries ?? const <_Entry>[]) if (!e.isTitle) e];
        if (n == null || entries.isEmpty) continue;
        // (a note called after the subject is about it as a whole; of another one it is the passages about it)
        final whole = names[f.id]!.containsAll(terms);
        if (!whole) entries = await _withText(entries);
        final fit = {for (final p in found.passages) if (p.noteId == f.id) (p.label, p.text)};
        final about = whole ? entries : [for (final e in entries) if (fit.contains((e.label, e.text))) e];
        if (about.isNotEmpty) chosen.add((note: n, entries: about));
      }
    }
    if (chosen.isEmpty) return Retrieval(const [], const [], byWords: byWords);

    final given = [for (final c in chosen.take(math.max(1, budget ~/ _overviewLeast))) (note: c.note, entries: await _withText(c.entries))];
    String titleOf(NoteSummary n) => n.title.trim().isEmpty ? tr('Untitled') : n.title;
    // the room, evenly; what a short note does not need goes to the others
    int cost(int i) => given[i].entries.fold(0, (sum, e) => sum + e.text!.length + titleOf(given[i].note).length + e.label.length + 8);
    final share = <int, int>{};
    var room = budget;
    final bySize = [for (var i = 0; i < given.length; i++) i]..sort((a, b) => cost(a).compareTo(cost(b)));
    for (final (k, i) in bySize.indexed) {
      share[i] = math.min(cost(i), room ~/ (given.length - k));
      room -= share[i]!;
    }
    final folderNames = {for (final f in await _notes.listFolders()) f.id: f.name};
    final passages = <Passage>[];
    for (final (i, g) in given.indexed) {
      final doc = DocumentIndex([for (final e in g.entries) DocChunk(e.label, e.page, e.text!, audioId: e.audioId, at: e.at)]);
      // (each page has the title of the note in its mark)
      final title = titleOf(g.note);
      final pages = {for (final e in g.entries) e.label}.length;
      final parts = share[i]! >= cost(i) ? doc.chunks : doc.skimmed(math.max(120, share[i]! - math.min(pages, share[i]! ~/ 150) * (title.length + 6)));
      for (final (k, c) in parts.indexed) {
        passages.add(Passage(g.note.id, title, c.where, c.page, c.text, 1, audioId: c.audioId, at: c.at, rank: (k == 0 ? 2000.0 : 1000.0) - i - k / 1000, folder: folderNames[g.note.folderId] ?? ''));
      }
    }
    return Retrieval([for (final g in given) (id: g.note.id, title: g.note.title, score: 1.0)], passages,
        byWords: byWords, total: chosen.length, left: [for (final c in chosen.skip(given.length).take(40)) titleOf(c.note)]);
  }

  /// [entries] with their text.
  Future<List<_Entry>> _withText(List<_Entry> entries) async {
    final out = List.of(entries);
    await _read(out, Iterable<int>.generate(out.length));
    return out;
  }

  /// Whether [a] and [b] say (nearly) the same: their vectors are closer than 0.92, or, with no vectors, nearly all their words are alike.
  static bool _similar(_Entry a, _Entry b) {
    final va = a.vector, vb = b.vector;
    if (va != null && vb != null) return cosine(va, vb) > 0.92;
    return a.terms.alike(b.terms) > 0.9;
  }
}

/// What is held in memory of the passages of one note: valid while the note was not changed since [stamp] (and the text of PDFs was not read again).
class _NoteIndex {
  final DateTime stamp;
  final String model;
  final int epoch;
  final int textVersion;
  final List<_Entry> entries;

  /// Whether the sentence model has read all of it as it is now, and what it read is kept.
  final bool read;

  /// What it counts for against [NoteKnowledge.maxPassages].
  final int weight;
  _NoteIndex(this.stamp, this.model, this.epoch, this.textVersion, this.entries, {required this.read, required this.weight});
}

/// One passage as it is held: the text and exact vector are there for one cut from the text of its note, and are read for a question
/// for a kept one (see [NoteKnowledge._read]).
class _Entry {
  final String noteId;
  final int idx;
  final int? page;
  final String label;
  final PassageTerms terms;
  final SmallVector? small;
  final String? text;
  final Float32List? vector;
  final String audioId;
  final int? at;

  bool get isTitle => page == null && at == null;
  bool get hasVector => small != null || vector != null;
  _Entry(this.noteId, this.idx, this.page, this.label, this.terms, {this.small, this.text, this.vector, this.audioId = '', this.at});

  _Entry filled(String text, Float32List? vector) => _Entry(noteId, idx, page, label, terms, small: small, text: text, vector: vector, audioId: audioId, at: at);
}

/// The kept passages of a note changed while a question read them.
class _Changed implements Exception {
  final String noteId;
  const _Changed(this.noteId);
}

/// A written passage as the echoes hold it.
typedef _Echo = ({int idx, int? page, SmallVector small});

/// A page the relations between concepts lead to, with the words that speak of them there.
typedef _GraphPage = ({String noteId, int page, List<String> quotes});

class _Hit {
  /// The passage, by its place among all that are looked in.
  final int at;
  final double score, rank;
  _Hit(this.at, this.score, this.rank);
}

// (each of these starts its isolate from a function of its own: a closure made inside a method may take along what the method holds)
Future<List<double>> _byWordsApart(List<PassageTerms> tfs, List<int> hashes) => runApart(() => _byWords(tfs, hashes));
Future<List<double>> _closenessApart(Float32List query, List<Float32List?> exact, List<SmallVector?> small) => runApart(() => _closeness(query, exact, small));
Future<List<double>> _roughlyApart(Float32List query, List<SmallVector> small) => runApart(() => _roughly(query, small));
Future<_Scores> _scoresApart(_ScoreInput input) => runApart(() => _scoresOf(input));

/// What [_scorePassages] is given.
typedef _ScoreInput = ({
  List<String> noteIds,
  List<int> idxs,
  List<double> cos,
  List<bool> hasVector,
  List<double> bm,
  List<PassageTerms> tfs,
  Map<String, int> hashes,
  bool qv,
  Map<String, double> weights,
  Set<String> rare,
  Map<String, double> titleOvs,
  Set<String> citingIds,
  bool recent,
  bool checkWeak,
  double minPassage,
  ({double none, double sure})? limits,
  Map<int, int> graphRank,
});

_Scores _scoresOf(_ScoreInput i) => _scorePassages(
      noteIds: i.noteIds,
      idxs: i.idxs,
      cos: i.cos,
      hasVector: i.hasVector,
      bm: i.bm,
      tfs: i.tfs,
      hashes: i.hashes,
      qv: i.qv,
      weights: i.weights,
      rare: i.rare,
      titleOvs: i.titleOvs,
      citingIds: i.citingIds,
      recent: i.recent,
      checkWeak: i.checkWeak,
      minPassage: i.minPassage,
      limits: i.limits,
      wordsFit: NoteKnowledge._wordsFit,
      rrfK: NoteKnowledge._rrfK,
      graphRank: i.graphRank,
    );

/// The products of [query] with the vectors of small ones, roughly.
List<double> _roughly(Float32List query, List<SmallVector> small) => [for (final v in small) v.dot(query)];

/// How close each passage is to [query] (0 without a vector): exactly where its vector is held.
List<double> _closeness(Float32List query, List<Float32List?> exact, List<SmallVector?> small) => [
      for (var i = 0; i < exact.length; i++) math.max(0.0, exact[i] != null ? cosine(query, exact[i]!) : small[i]?.dot(query) ?? 0),
    ];

/// How well the words of each passage fit those of a question ([hashes]): BM25 over all of them.
List<double> _byWords(List<PassageTerms> tfs, List<int> hashes) {
  final n = tfs.length;
  final bm = List<double>.filled(n, 0);
  for (final hash in hashes) {
    final counts = [for (final t in tfs) t.count(hash)];
    final df = counts.where((c) => c > 0).length;
    if (df == 0) continue;
    final idf = math.log(1 + n / (1 + df));
    for (var i = 0; i < n; i++) {
      final tf = counts[i];
      if (tf > 0) bm[i] += idf * tf / (tf + 1.2);
    }
  }
  return bm;
}

/// Passage count above which heavy cosine + BM25 scoring moves off the main isolate (no-op on web via [runApart]).
const _isolateThreshold = 500;

/// Pure scoring helper for [NoteKnowledge.similarPassages] so it can run inside [runApart].
List<({String noteId, int? page, String snippet, double score})> _scoreSimilarPassages(
  Float32List qv,
  List<({String noteId, int? page, String text, Float32List vector})> chunks,
  Map<String, Float32List> fallbackNoteVectors,
  double from,
  int max,
) {
  final best = <String, ({int? page, String text, double score})>{};
  for (final c in chunks) {
    final score = cosineOf(qv, c.vector);
    if (score < from) continue;
    final b = best[c.noteId];
    if (b == null || score > b.score) best[c.noteId] = (page: c.page, text: c.text, score: score);
  }
  for (final e in fallbackNoteVectors.entries) {
    final score = cosineOf(qv, e.value);
    if (score >= from) best[e.key] = (page: null, text: '', score: score);
  }
  final out = [
    for (final e in best.entries)
      (noteId: e.key, page: e.value.page, snippet: e.value.text.isEmpty ? '' : NoteKnowledge._snippetOf(e.value.text), score: e.value.score),
  ]..sort((a, b) => b.score.compareTo(a.score));
  return out.take(max).toList();
}

typedef _Scores = ({
  List<double> abs,
  List<double> rank,
  Set<int> exactIdx,
  Set<String> exactNotes,
  Map<String, double> noteAbs,
  Map<String, List<double>> noteRank,
  bool tooWeak,
  bool weak,
});

/// Pure BM25 + cosine + RRF scoring helper for [NoteKnowledge.retrieve] so it can run inside [runApart].
_Scores _scorePassages({
  required List<String> noteIds,
  required List<int> idxs,
  required List<double> cos,
  required List<bool> hasVector,
  required List<double> bm,
  required List<PassageTerms> tfs,
  required Map<String, int> hashes,
  required bool qv,
  required Map<String, double> weights,
  required Set<String> rare,
  required Map<String, double> titleOvs,
  required Set<String> citingIds,
  required bool recent,
  required bool checkWeak,
  required double minPassage,
  required ({double none, double sure})? limits,
  required double wordsFit,
  required int rrfK,
  Map<int, int> graphRank = const {},
}) {
  final n = noteIds.length;
  bool Function(String) has(int i) => (t) => tfs[i].has(hashes[t]!);
  // the best matches by a word that few passages have (a name, a term) are not to be cut for being far off in meaning
  final exactIdx = {
    for (final i in ([for (var i = 0; i < n; i++) if (bm[i] > 0) i]..sort((a, b) => bm[b].compareTo(bm[a]))).take(3))
      if (rare.any(has(i)) && NoteKnowledge._overlap(weights, has(i)) >= 0.3) i,
  };
  final exactNotes = {for (final i in exactIdx) noteIds[i]};
  // reciprocal rank fusion of the two orders
  final fusedBy = List<double>.filled(n, 0);
  void fuse(List<double> by) {
    final order = [for (var i = 0; i < n; i++) if (by[i] > 0) i]..sort((a, b) => by[b].compareTo(by[a]));
    for (var r = 0; r < order.length && r < 100; r++) {
      fusedBy[order[r]] += 1 / (rrfK + r + 1);
    }
  }

  fuse(bm);
  // (a passage with no vector yet is not to lose to every other for that: its words count for both)
  if (qv) {
    for (var i = 0; i < n; i++) {
      if (!hasVector[i]) fusedBy[i] *= 2;
    }
  }
  fuse(cos);
  // (the passages of the pages the relations lead to, by the place of their page)
  for (final e in graphRank.entries) {
    fusedBy[e.key] += 1 / (rrfK + e.value + 1);
  }
  final rrfMax = (qv ? 2 : 1) / (rrfK + 1);

  // each passage: what it fits (for the cut) and how it ranks
  final abs = List<double>.filled(n, 0);
  final rank = List<double>.filled(n, 0);
  final noteAbs = <String, double>{};
  final noteRank = <String, List<double>>{};
  for (var i = 0; i < n; i++) {
    final noteId = noteIds[i];
    final titleOv = titleOvs[noteId]!;
    final ov = NoteKnowledge._overlap(weights, has(i));
    var a = !qv || !hasVector[i] ? ov : cos[i] + 0.3 * ov;
    // (asked about what is new, a note is given from its start when nothing in it fits the words better)
    if (recent) a += 0.05 / (1 + idxs[i]);
    // (what is in a note the question names, by its title, folder or tags, is about it also when it does not say so; one word of many
    // that is the name of a folder too names nothing)
    if (titleOv >= 0.5) a = math.max(a, 0.6 * titleOv);
    abs[i] = a;
    rank[i] = recent ? a : fusedBy[i] / rrfMax + 0.3 * titleOv + (citingIds.contains(noteId) ? 0.5 : 0);
    if (a > (noteAbs[noteId] ?? 0)) noteAbs[noteId] = a;
    // (a note that cites what is asked about counts as such also before the sentence model has read it, with no word in common)
    if (a > 0 || citingIds.contains(noteId)) (noteRank[noteId] ??= []).add(rank[i]);
  }

  // does any passage fit at all: the closest one is always some passage, however far off
  var tooWeak = false;
  var weak = false;
  if (checkWeak) {
    var best = 0.0;
    for (var i = 0; i < n; i++) {
      final ov = NoteKnowledge._overlap(weights, has(i));
      // (of a passage the model has not read yet only the words are known: it is never a reason to say that there is nothing)
      final fit = limits == null ? ov : hasVector[i] ? cos[i] + 0.6 * ov : ov >= wordsFit ? limits.sure : ov >= minPassage ? limits.none : 0.0;
      best = math.max(best, fit);
    }
    if (limits != null && best < limits.none) {
      tooWeak = true;
    } else {
      weak = best < (limits?.sure ?? wordsFit);
    }
  }
  return (abs: abs, rank: rank, exactIdx: exactIdx, exactNotes: exactNotes, noteAbs: noteAbs, noteRank: noteRank, tooWeak: tooWeak, weak: weak);
}
