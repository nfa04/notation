import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import '../data/audio_repository.dart';
import '../data/learning_repository.dart';
import '../data/note_data.dart';
import '../data/note_repository.dart';
import '../editor/origin_spans.dart';
import '../editor/rich_text_controller.dart';
import '../export/export_scene.dart' show documentPageOf;
import '../ink/ink_clusters.dart';
import '../l10n/language.dart';
import '../models/rich_text.dart';
import '../transcript/spoken.dart';
import 'ai_prompt.dart';
import 'cite_places.dart';
import 'citations.dart';

/// Where a text of a note that the assistant made came from: the record its span names (see [AttributeType.origin]). It is a row of the
/// note's AI store ([NoteAiRow.originKind], its key is the record's id), so that it travels with the note file, is sealed with a locked
/// note and goes with the note. It holds no words of the notes it drew on and no titles: only ids, places and fingerprints.

/// One passage a text was made from.
class OriginSource {
  /// The number the text cites it by ([n] from 1).
  final int n;

  /// The note ('' for the note the text is in). Null: a note that was locked when the text was made; nothing of it is kept.
  final String? note;
  final int? page;

  /// The strokes of cited handwriting, joined by commas (empty: not handwriting).
  final String anchor;

  /// A few words to light up there; only ever kept for the note the text is in.
  final String quote;

  /// A fingerprint of what stood there when the text was made (empty: not watched).
  final String digest;

  const OriginSource(this.n, this.note, {this.page, this.anchor = '', this.quote = '', this.digest = ''});

  Map<String, Object?> toJson() => {'i': n, if (note != null) 'n': note, if (page != null) 'p': page, if (anchor.isNotEmpty) 'a': anchor, if (quote.isNotEmpty) 'q': quote, if (digest.isNotEmpty) 'h': digest};

  static OriginSource? fromJson(Object? j) => j is! Map || j['i'] is! int
      ? null
      : OriginSource(j['i'] as int, j['n'] is String ? j['n'] as String : null,
          page: j['p'] is int && (j['p'] as int) >= 0 ? j['p'] as int : null, anchor: j['a'] is String ? j['a'] as String : '', quote: j['q'] is String ? j['q'] as String : '', digest: j['h'] is String ? j['h'] as String : '');
}

/// The record of one placed text.
class OriginRecord {
  final String id;
  final DateTime at;
  final String model;

  /// 'answer', 'made' (a summary, a study guide, ...), 'agent' or 'mcp'.
  final String from;

  /// What was asked, for making it again; only kept when the text drew on no other note.
  final String ask;

  /// A fingerprint of the text as it was placed, and its words as [length, hash, ...], to tell how much of it the person changed.
  final String textHash;
  final List<int> words;
  final List<OriginSource> sources;

  const OriginRecord({required this.id, required this.at, this.model = '', this.from = 'answer', this.ask = '', this.textHash = '', this.words = const [], this.sources = const []});

  String get content => jsonEncode({
        'v': 1,
        'from': from,
        if (ask.isNotEmpty) 'ask': ask,
        if (textHash.isNotEmpty) 'th': textHash,
        if (words.isNotEmpty) 'w': words,
        if (sources.isNotEmpty) 'src': [for (final s in sources) s.toJson()],
      });

  static OriginRecord? fromRow(NoteAiRow row) {
    if (row.kind != NoteAiRow.originKind) return null;
    try {
      final m = jsonDecode(row.content);
      if (m is! Map) return null;
      return OriginRecord(
        id: row.key,
        at: row.createdAt,
        model: row.model,
        from: m['from'] is String ? m['from'] as String : 'answer',
        ask: m['ask'] is String ? m['ask'] as String : '',
        textHash: m['th'] is String ? m['th'] as String : '',
        words: m['w'] is List ? [for (final v in m['w'] as List) if (v is int) v] : const [],
        sources: m['src'] is List ? [for (final s in m['src'] as List) ?OriginSource.fromJson(s)] : const [],
      );
    } on FormatException {
      return null;
    }
  }
}

// ---- the citations in the text ----------------------------------------------------------

const originScheme = 'ai:';

String _small(int n) => '$n'.split('').map((d) => '⁰¹²³⁴⁵⁶⁷⁸⁹'[int.parse(d)]).join();

/// [text] with each citation `[1]` or `[1, 2]` of one of [count] sources written as a small number that leads there (`ai:<id>/1`).
String linkCitations(String text, int count, String id) => text.replaceAllMapped(RegExp(r'\[(\d+(?:, ?\d+)*)\](?![(:])'), (m) {
      final numbers = m[1]!.split(RegExp(', ?')).map(int.parse).toList();
      if (numbers.any((n) => n < 1 || n > count)) return m[0]!;
      return numbers.map((n) => '[${_small(n)}]($originScheme$id/$n)').join('\u2009');
    });

final _citationLink = RegExp(r'\[([⁰¹²³⁴⁵⁶⁷⁸⁹]+)\]\(ai:[^)\s]*\)');

int _fromSmall(String s) => int.parse(s.split('').map((d) => '⁰¹²³⁴⁵⁶⁷⁸⁹'.indexOf(d)).join());

/// [text] with the citation links written as `[1]` again, as a model reads and writes them.
String plainCitations(String text) => text.replaceAllMapped(_citationLink, (m) => '[${_fromSmall(m[1]!)}]');

/// The record id and the number of the source a link of the text leads to; null: it is not such a link.
({String id, int n})? originLink(String target) {
  final m = RegExp(r'^ai:([^/]+)/(\d+)$').firstMatch(target);
  return m == null ? null : (id: m[1]!, n: int.parse(m[2]!));
}

// ---- fingerprints -----------------------------------------------------------------------

List<String> _wordsOf(String text) => [
      for (final m in RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(text.replaceAll(RegExp(r'\]\(ai:[^)\s]*\)'), ']').replaceAll(r'\pagebreak', ' '))) m[0]!.toLowerCase(),
    ];

String _digest(String s) => md5.convert(utf8.encode(s)).toString().substring(0, 16);

int _wordHash(String word) {
  final b = md5.convert(utf8.encode(word)).bytes;
  return b[0] | b[1] << 8 | b[2] << 16;
}

/// The fingerprint of a text as it was placed.
String originTextHash(String text) => _digest(_wordsOf(text).join(' '));

/// The words of [text] as [length, hash, ...].
List<int> originWords(String text) => [for (final w in _wordsOf(text)) ...[w.length, _wordHash(w)]];

Map<int, int> _count(List<int> words) {
  final out = <int, int>{};
  for (var i = 0; i + 1 < words.length; i += 2) {
    out[words[i + 1]] = (out[words[i + 1]] ?? 0) + 1;
  }
  return out;
}

/// How much of what [record] placed the person changed, from 0 to 1: of the characters of [run] (one stretch of its text now), those
/// that were not placed; or of the characters placed, those that are in none of its stretches ([all]) any more. The larger of the two.
double originEdited(OriginRecord record, String run, String all) {
  if (record.words.isEmpty) return 0;
  double share(List<int> of, List<int> within) {
    final pool = _count(within);
    var total = 0, missing = 0;
    for (var i = 0; i + 1 < of.length; i += 2) {
      total += of[i];
      final left = pool[of[i + 1]] ?? 0;
      if (left > 0) {
        pool[of[i + 1]] = left - 1;
      } else {
        missing += of[i];
      }
    }
    return total == 0 ? 0 : missing / total;
  }

  return math.max(share(originWords(run), record.words), share(record.words, originWords(all)));
}

/// [text] without what the assistant made of it.
String _withoutOrigin(String text, List<TextSpanAttribute> spans) {
  final out = StringBuffer();
  var at = 0;
  for (final r in originRuns(text, spans)) {
    out.write(text.substring(at, r.start));
    out.write(' ');
    at = r.end;
  }
  out.write(text.substring(at));
  return out.toString();
}

/// What one pass over records reads of the notes: each note once, the PDF's text once, the clusters of a page once. [dispose] it at
/// the end of the pass. It may be given what an open editor has in memory ([open]), which is taken for the typed text and for the
/// strokes of a whole page: those give what the saved note would. The clusters of cited handwriting are worked out from the saved
/// note, as that was when the record was made: points are kept in less precise numbers than the editor holds, and a gap right at the
/// limit could group differently.
class OriginReader {
  final NoteRepository notes;

  /// The note as the editor holds it (never disposed here); null: it is not open.
  final NoteData? Function(String noteId)? open;

  /// How many notes were read whole from the database.
  int loads = 0;

  /// How many passes over the records of a note there were, for tests.
  static int passes = 0;

  final _loaded = <String, Future<NoteData?>>{};
  final _pdf = <String, Future<List<String>?>>{};
  final _spoken = <String, Future<List<SpokenPassage>>>{};
  final _clusters = <(String, int), List<InkCluster>>{};

  OriginReader(this.notes, {this.open});

  Future<NoteData?> _load(String noteId) => _loaded[noteId] ??= () {
        loads++;
        return notes.loadNote(noteId);
      }();

  /// What the person has at a place of note [noteId] now: the typed text of the page (null: of the whole note) without what the
  /// assistant made, and the handwriting there. A place cited as strokes ([anchor]) is the block of handwriting they are part of.
  /// Null: it cannot be told (the note is gone).
  Future<({String typed, String ink})?> content(String noteId, int? page, String anchor) async {
    // (a moment of a recording: what was said then, with the person's corrections; null when the recording is gone)
    if (CitedPlace(noteId, anchor: anchor).moment case final at?) {
      final said = await (_spoken[noteId] ??= AudioRepository.of(notes.database)?.spokenOf(noteId) ?? Future.value(const <SpokenPassage>[]));
      final heard = said.where((p) => p.audioId == at.audioId && p.startMs <= at.ms).lastOrNull;
      return heard == null ? null : (typed: heard.text, ink: '');
    }
    if (anchor.isNotEmpty) {
      final note = await _load(noteId);
      if (note == null) return null;
      final wanted = anchor.split(',').toSet();
      final found = _clusters[(noteId, page ?? 0)] ??= clusterStrokes(page ?? 0, note.strokes[page ?? 0] ?? const []);
      final ids = <String>{
        for (final c in found)
          if (c.ids.any(wanted.contains)) ...c.ids,
      }.toList()
        ..sort();
      return (typed: '', ink: ids.join(','));
    }
    final pdf = await (_pdf[noteId] ??= notes.text.pdfPages(noteId));
    final note = open?.call(noteId) ?? await _load(noteId);
    if (note == null) return null;
    final parts = <String>[];
    final blank = note.pdfPath == null;
    final documentPage = documentPageOf(isBlank: blank, infinite: blank && note.pageFormat.isInfinite, nativePages: note.nativePages, pageCount: note.pdfPageCount ?? 0, kept: note.documentPage);
    if (page == null || page == documentPage) parts.add(_withoutOrigin(note.documentText, note.documentSpans));
    for (final p in (note.textBoxes.keys.toList()..sort())) {
      if (page != null && p != page) continue;
      for (final b in note.textBoxes[p]!) {
        parts.add(_withoutOrigin(b.text, b.attributes));
      }
    }
    if (pdf != null) {
      if (page == null) {
        parts.addAll(pdf);
      } else if (page < pdf.length) {
        parts.add(pdf[page]);
      }
    }
    final strokes = [
      for (final e in note.strokes.entries)
        if (page == null || e.key == page)
          for (final s in e.value) s.id,
    ]..sort();
    return (typed: parts.where((t) => t.trim().isNotEmpty).join('\n'), ink: strokes.join(','));
  }

  Future<void> dispose() async {
    for (final load in _loaded.values) {
      final note = await load.catchError((Object _) => null);
      if (note == null) continue;
      for (final boxes in note.textBoxes.values) {
        for (final b in boxes) {
          b.dispose();
        }
      }
    }
    _loaded.clear();
  }
}

/// [run] with [given], or with a reader of its own that is let go afterwards.
Future<T> _reading<T>(NoteRepository notes, OriginReader? given, Future<T> Function(OriginReader reader) run) async {
  final reader = given ?? OriginReader(notes);
  try {
    return await run(reader);
  } finally {
    if (given == null) await reader.dispose();
  }
}

/// The fingerprint of a place: of its typed text where it has any (so that writing beside a slide is no change of the slide), else of
/// its handwriting. Empty: there is nothing to watch.
Future<String> placeDigest(NoteRepository notes, String noteId, int? page, String anchor, {bool? byInk, OriginReader? reader}) => _reading(notes, reader, (reader) async {
      final c = await reader.content(noteId, page, anchor);
      if (c == null) return '';
      final typed = _wordsOf(c.typed).join(' ');
      final ink = byInk ?? typed.isEmpty;
      final of = ink ? c.ink : typed;
      if (of.isEmpty && byInk == null) return '';
      return '${ink ? 'i' : 't'}:${_digest(of)}';
    });

/// Whether a passage [record] was made from has changed since (the record is kept with note [noteId]). A note that is locked or gone
/// says nothing.
Future<bool> originStale(NoteRepository notes, String noteId, OriginRecord record, {OriginReader? reader}) => _reading(notes, reader, (reader) async {
      for (final s in record.sources) {
        final note = s.note;
        if (note == null || s.digest.isEmpty) continue;
        final of = note.isEmpty ? noteId : note;
        if (of != noteId && await notes.locks.lockModeOf(of) != 0) continue;
        final now = await placeDigest(notes, of, s.page, s.anchor, byInk: s.digest.startsWith('i:'), reader: reader);
        if (now.isNotEmpty && now != s.digest) return true;
      }
      return false;
    });

/// One pass: the ids of those of [records] of note [noteId] that are out of date.
Future<Set<String>> originStaleOf(OriginReader reader, String noteId, Iterable<OriginRecord> records) async {
  OriginReader.passes++;
  return {
    for (final record in records)
      if (await originStale(reader.notes, noteId, record, reader: reader)) record.id,
  };
}

/// What the names of the sources of [records] go by: it changes when a record does, or a source's title or lock, or what is shared.
Future<String> originNamesKey(NoteRepository notes, Iterable<OriginRecord> records) async {
  final ids = {
    for (final r in records)
      for (final s in r.sources)
        if (s.note != null && s.note!.isNotEmpty) s.note!,
  }.toList()
    ..sort();
  final rows = ids.isEmpty ? const <Map<String, Object?>>[] : await notes.database.query('notes', columns: ['id', 'title', 'lock_mode', 'deleted_at'], where: 'id IN (${List.filled(ids.length, '?').join(',')})', whereArgs: ids, orderBy: 'id');
  return jsonEncode([
    [for (final r in records) r.id]..sort(),
    [for (final r in rows) [r['id'], r['title'], r['lock_mode'], r['deleted_at']]],
    await notes.settings.get('shared_with_me'),
  ]);
}

// ---- names ------------------------------------------------------------------------------

/// The titles of the notes that may be named as a source to the person and in what they hand out: theirs, and not locked. A note that
/// somebody else shared with them is not named.
Future<Map<String, String>> originNames(NoteRepository notes) async {
  var theirs = const <String>{};
  try {
    final kept = await notes.settings.get('shared_with_me');
    if (kept != null) theirs = (jsonDecode(kept) as Map).keys.cast<String>().toSet();
  } catch (_) {
    // (nothing is known to be somebody else's)
  }
  return {
    for (final n in await notes.listNotes())
      if (!n.locked && !theirs.contains(n.id)) n.id: n.title.trim().isEmpty ? tr('Untitled') : n.title.trim(),
  };
}

/// What [source] of a text in note [noteId] is called, with the [names] of the notes that may be named.
String originSourceName(OriginSource source, String noteId, Map<String, String> names) {
  final note = source.note;
  final said = CitedPlace('', anchor: source.anchor).moment;
  final page = said != null ? spokenLabel(said.ms) : (source.page == null ? '' : tr('page {n}', {'n': source.page! + 1}));
  if (note != null && (note.isEmpty || note == noteId)) return page.isEmpty ? tr('This note') : '${tr('This note')}, $page';
  final name = note == null ? null : names[note];
  if (name == null) return tr('A note that is not named here');
  return page.isEmpty ? name : '$name, $page';
}

// ---- making a record --------------------------------------------------------------------

/// The record [id] of [placed], which was put into note [noteId]. Its sources: those an answer names ([cited]), else the places of the
/// thing the text was taken from. [raw] is the text as the assistant gave it. Null: the person wrote the text themselves (it was kept
/// by hand), which is no text of the assistant.
///
/// Call it once the note is saved: the fingerprints are of the note as it is kept (what the assistant made is left out of them).
Future<NoteAiRow?> originRow(NoteRepository notes, String noteId, String id, String placed,
    {String raw = '', List<CitedSource>? cited, String ask = '', bool others = false, String from = 'answer', String model = '', OriginReader? reader}) async {
  final reading = reader ?? OriginReader(notes);
  final open = {for (final n in await notes.listNotes()) if (!n.locked) n.id, noteId};
  final sources = <OriginSource>[];
  final cites = <CitedPlace>[];
  Future<void> add(int n, CitedPlace? place, {String quote = ''}) async {
    if (place == null || !open.contains(place.noteId)) {
      sources.add(OriginSource(n, null));
      return;
    }
    final own = place.noteId == noteId;
    sources.add(OriginSource(n, own ? '' : place.noteId, page: place.page, anchor: place.anchor, quote: own ? quote : '', digest: await placeDigest(notes, place.noteId, place.page, place.anchor, reader: reading)));
    cites.add(place);
  }

  if (cited != null && cited.isNotEmpty) {
    for (var i = 0; i < cited.length; i++) {
      final s = cited[i];
      final note = s.mark.noteId.isEmpty ? noteId : s.mark.noteId;
      final place = open.contains(note) ? (await citedPlacesOf(notes, noteId, placed, sources: [s])).firstOrNull : null;
      await add(i + 1, place, quote: s.quote);
    }
  } else if (raw.isNotEmpty) {
    List<CitedPlace>? known;
    for (final r in await notes.ai.of(noteId)) {
      if (r.kind == NoteAiRow.originKind || r.content.trim() != raw) continue;
      if (r.model == NoteAiRow.handModel) return null;
      known = r.cites;
      break;
    }
    known ??= await _madeCites(notes, noteId, raw);
    known ??= await citedPlacesOf(notes, noteId, raw);
    var n = 0;
    for (final c in known) {
      await add(++n, c);
    }
  }
  if (reader == null) await reading.dispose();
  final drewElsewhere = others || sources.any((s) => s.note != '');
  return NoteAiRow(
    noteId: noteId,
    kind: NoteAiRow.originKind,
    key: id,
    content: OriginRecord(id: id, at: DateTime.now(), from: from, ask: drewElsewhere ? '' : ask, textHash: originTextHash(placed), words: originWords(placed), sources: sources).content,
    model: model,
    createdAt: DateTime.now(),
    cites: cites,
  );
}

Future<List<CitedPlace>?> _madeCites(NoteRepository notes, String noteId, String raw) async {
  for (final i in await LearningRepository(notes.database).list('${LearningRepository.noteMadePrefix}$noteId', kind: 'made')) {
    if ('${i.data['content'] ?? ''}'.trim() == raw) return CitedPlace.listFrom(i.data['cites']);
  }
  return null;
}

/// Marks [added] stretches of [texts] as made by the assistant, for the record [id]; what they say together (empty: nothing was).
String markOrigin(Iterable<(RichInlineTextController, List<({int start, int end})>)> added, String id) {
  final said = <String>[];
  for (final (c, ranges) in added) {
    for (final r in ranges) {
      c.attributes.add(TextSpanAttribute(start: r.start, end: r.end, type: AttributeType.origin, value: id));
      said.add(c.text.substring(r.start, r.end));
    }
    if (ranges.isNotEmpty) c.attributesChanged();
  }
  return said.join('\n');
}

/// Keeps the record of [text], which the agent or a tool of another program wrote into note [noteId].
Future<void> keepAgentOrigin(NoteRepository notes, String noteId, String id, String text, {String from = 'agent', String model = ''}) async {
  final row = await originRow(notes, noteId, id, text, from: from, model: model);
  if (row != null) await notes.keepAi(row);
}

// ---- making it again --------------------------------------------------------------------

/// The request for writing [old] anew from the passages of [record] as they are now; null: none of them can be read.
Future<AiPrompt?> originAgainPrompt(NoteRepository notes, String noteId, OriginRecord record, String old, {OriginReader? reader}) => _reading(notes, reader, (reader) async {
    final passages = StringBuffer();
    for (final s in record.sources) {
      final of = s.note == null ? null : (s.note!.isEmpty ? noteId : s.note!);
      if (of == null || (of != noteId && await notes.locks.lockModeOf(of) != 0)) continue;
      var text = '';
      final content = await reader.content(of, s.page, s.anchor);
      if (content == null) continue;
      final read = [
        for (final t in await notes.text.inkTexts(of))
          if (CitedPlace(of, anchor: s.anchor).moment == null && (s.page == null || t.page == s.page) && (s.anchor.isEmpty || t.ids.isEmpty || t.ids.split(',').any(s.anchor.split(',').contains))) t.text,
      ];
      text = [content.typed, ...read].where((t) => t.trim().isNotEmpty).join('\n');
      if (text.isEmpty) continue;
      passages.writeln('[${s.n}]\n${text.length > 6000 ? text.substring(0, 6000) : text}\n');
    }
    if (passages.isEmpty) return null;
    return AiPrompt(
      system: 'You write a text of a student\'s notes again, because the passages it was written from have changed. Keep its form, its language and about its length. Say only what the passages say. '
          'Cite a passage with its number in square brackets, like [1]. Write only the new text.',
      user: '${record.ask.isEmpty ? '' : 'What was asked for:\n${record.ask}\n\n'}The text as it was:\n\n${plainCitations(old)}\n\nThe passages as they are now:\n\n$passages',
    );
    });

// ---- exports ----------------------------------------------------------------------------

/// The setting that says whether exports name what the assistant made in footnotes (off unless '1').
const originFootnotesSetting = 'export_ai_footnotes';

/// The footnote of each record of note [noteId]; null when the person has not asked for them.
Future<Map<String, String>?> originFootnotes(NoteRepository notes, String noteId) async {
  if (await notes.settings.get(originFootnotesSetting) != '1') return null;
  final names = await originNames(notes);
  final out = <String, String>{};
  for (final row in await notes.ai.of(noteId, kind: NoteAiRow.originKind)) {
    final record = OriginRecord.fromRow(row);
    if (record == null) continue;
    final from = {
      for (final s in record.sources)
        if (s.note != null && (s.note!.isEmpty || s.note == noteId || names.containsKey(s.note))) originSourceName(s, noteId, names),
    };
    out[record.id] = from.isEmpty ? tr('Made with the assistant') : tr('Made with the assistant from {sources}', {'sources': from.join('; ')});
  }
  return out;
}

/// A text as it is exported: the citations of what the assistant made as plain raised numbers, and with [footnotes] (of
/// [originFootnotes]) a footnote after each stretch the assistant made. [from] is the number of the first footnote, so that several
/// texts of one export do not share names. The spans that name the records are left out.
({String text, List<TextSpanAttribute> attributes, int next}) originForExport(String text, List<TextSpanAttribute> attributes, {Map<String, String>? footnotes, int from = 1}) {
  final c = RichInlineTextController()
    ..text = text
    ..attributes.addAll([for (final a in attributes) a.copy()]);
  var n = from;
  final definitions = <String>[];
  if (footnotes != null) {
    final edits = <({int start, int end, String text})>[];
    for (final r in originRuns(text, attributes)) {
      var end = r.end;
      while (end > r.start && text[end - 1].trim().isEmpty) {
        end--;
      }
      // (a mark at the end of a table or a block of code would break it: it goes on a line of its own)
      final line = text.substring(text.lastIndexOf('\n', math.max(0, end - 1)) + 1, end).trimLeft();
      final apart = line.startsWith('|') || line.startsWith('```') || line.endsWith(r'$$') || line.startsWith(r'\');
      edits.add((start: end, end: end, text: apart ? '\n\n[^ai$n]' : '[^ai$n]'));
      definitions.add('[^ai$n]: ${footnotes[r.id] ?? tr('Made with the assistant')}');
      n++;
    }
    c.replaceRanges(edits);
  }
  c.replaceRanges([
    for (final m in _citationLink.allMatches(c.text)) (start: m.start, end: m.end, text: '^${_fromSmall(m[1]!)}^'),
  ]);
  final out = definitions.isEmpty ? c.text : '${c.text.trimRight()}\n\n${definitions.join('\n')}\n';
  final spans = [for (final a in c.attributes) if (a.type != AttributeType.origin) a];
  c.dispose();
  return (text: out, attributes: spans, next: n);
}

/// [c] as an export reads it ([originForExport]): [c] itself where there is nothing to change.
RichInlineTextController originCopy(RichInlineTextController c, Map<String, String>? footnotes) {
  if (!hasOrigin(c.attributes) && !c.text.contains('](ai:')) return c;
  final out = originForExport(c.text, c.attributes, footnotes: footnotes);
  return RichInlineTextController()
    ..text = out.text
    ..attributes.addAll(out.attributes);
}
