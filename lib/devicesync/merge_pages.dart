import 'dart:convert';

import 'package:notation_content/collab/note_delta.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notation_content/history/page_map.dart';
import 'package:notation_content/models/ink_link.dart';
import 'package:notation_content/search/search_query.dart';

/// Putting the pages of a notebook in step before two copies of it are merged. Strokes, boxes, pictures and highlights say the number
/// of their page, so a page put in, taken out or moved on one device changes the number of all after it: merged number by number, what
/// the other device wrote would land on a page it was not written on.
///
/// Null: no side moved pages, or the note is not a notebook (a PDF has pages of its own, a canvas has none); the merge goes by the
/// numbers as they are. Otherwise the three notes are renumbered in place to the pages of the merged note, and what is returned gives
/// the merged number of a page of each, for what names pages beside the notes (readings, recordings, what was made from a place).
/// Which of the two is "here" makes no difference to the numbers.
PageNumbers? alignPages(NoteData base, NoteData local, NoteData theirs) {
  if ([base, local, theirs].any((n) => n.pdfName != null || n.pageFormat.isInfinite)) return null;
  final eb = Replica.elementsOf(base), el = Replica.elementsOf(local), et = Replica.elementsOf(theirs);
  final pb = _pagesOf(eb), pl = _pagesOf(el), pt = _pagesOf(et);
  // (something that lies where it lay, on a page of another number: its page was moved. Dragged to another page, it lies elsewhere)
  bool moved(Map<String, _Element> side, ElementPages at) => at.entries.any((e) => eb[e.key] != null && pb[e.key] != e.value && _lies(eb[e.key]!) == _lies(side[e.key]!));
  if (!moved(el, pl) && !moved(et, pt)) return null;

  String print(Map<String, _Element> side) => ([for (final e in side.entries) '${e.key}=${NoteDelta.digestOf(e.value.data)}']..sort()).join();
  final swap = print(et).compareTo(print(el)) < 0;

  // what says which page of a side is which page of the base: only what lies where it lay (the others count as new things)
  ({ElementPages pages, Set<int> changed}) read(Map<String, _Element> side, ElementPages at) {
    final pages = <String, int>{}, votes = <int, Map<int, int>>{};
    for (final e in at.entries) {
      final was = eb[e.key];
      if (was != null && _lies(was) == _lies(side[e.key]!)) {
        pages[e.key] = e.value;
        final of = votes[e.value] ??= {};
        of[pb[e.key]!] = (of[pb[e.key]!] ?? 0) + 1;
      } else {
        pages[was == null ? e.key : 'moved ${e.key}'] = e.value;
      }
    }
    final changed = <int>{};
    for (final e in at.entries) {
      final was = eb[e.key];
      if (was != null && _bare(was) == _bare(side[e.key]!)) continue;
      final from = votes[e.value]?.entries.reduce((a, b) => b.value > a.value ? b : a).key;
      changed.add(was == null ? from ?? e.value : pb[e.key]!);
    }
    return (pages: pages, changed: changed);
  }

  final first = swap ? read(et, pt) : read(el, pl), second = swap ? read(el, pl) : read(et, pt);
  final map = PageMap.between(
    base: pb,
    ours: first.pages,
    theirs: second.pages,
    oursRects: rectsByPage(swap ? theirs : local),
    theirsRects: rectsByPage(swap ? local : theirs),
    oursChanged: first.changed,
    theirsChanged: second.changed,
  );
  final numbers = PageNumbers._(map.base, swap ? map.theirs : map.ours, swap ? map.ours : map.theirs);

  // what was on a page that is taken out, and that neither side touched, goes with it
  final gone = <String>{for (final e in pb.entries) if (!map.base.containsKey(e.value)) e.key};
  bool untouched(String key, Map<String, _Element> side) => gone.contains(key) && side[key] != null && _bare(side[key]!) == _bare(eb[key]!);
  _renumber(local, numbers.local, {for (final key in gone) if (untouched(key, el)) key});
  _renumber(theirs, numbers.theirs, {for (final key in gone) if (untouched(key, et)) key});
  // (erased on one side and changed on the other stays in the base: changed on both, so a copy is kept as for any such thing)
  bool erasedAndChanged(String key) => (el[key] == null && et[key] != null && _bare(et[key]!) != _bare(eb[key]!)) || (et[key] == null && el[key] != null && _bare(el[key]!) != _bare(eb[key]!));
  _renumber(base, numbers.base, {for (final key in gone) if (!erasedAndChanged(key)) key});
  return numbers;
}

/// The page of the merged note for a page of each of the three.
class PageNumbers {
  final Map<int, int> _base, _local, _theirs;
  const PageNumbers._(this._base, this._local, this._theirs);

  int base(int page) => _at(_base, page);
  int local(int page) => _at(_local, page);
  int theirs(int page) => _at(_theirs, page);

  /// (a page nothing was found for goes by the nearest one before it)
  static int _at(Map<int, int> map, int page) {
    for (var p = page; p >= 0; p--) {
      final to = map[p];
      if (to != null) return to + page - p;
    }
    return page;
  }
}

/// [ink] with the pages of [to].
InkReadingParts inkOnPages(InkReadingParts ink, int Function(int page) to) => InkReadingParts(
      texts: [
        for (final t in ink.texts)
          InkText(key: t.key, page: to(t.page), text: t.text, bounds: t.bounds, unsure: t.unsure, corrected: t.corrected, ids: t.ids, reader: t.reader, correctedAt: t.correctedAt),
      ],
      reads: [
        for (final r in ink.reads)
          (key: r.key, ids: r.ids, text: r.text, latex: r.latex, place: r.place == null ? null : (page: to(r.place!.page), top: r.place!.top, left: r.place!.left)),
      ],
    );

/// [rows] with the places they cite in the note [noteId] on the pages of [to].
List<NoteAiRow> aiOnPages(List<NoteAiRow> rows, String noteId, int Function(int page) to) => [
      for (final r in rows)
        NoteAiRow(
          noteId: r.noteId,
          kind: r.kind,
          key: r.key,
          content: r.content,
          sourceHash: r.sourceHash,
          model: r.model,
          createdAt: r.createdAt,
          cites: [for (final c in r.cites) c.noteId == noteId && c.page != null ? CitedPlace(c.noteId, page: to(c.page!), anchor: c.anchor) : c],
        ),
    ];

/// The sounds of [audio] with their marks on the pages of [to].
List<AudioPart> audioOnPages(List<AudioPart> audio, int Function(int page) to) => [
      for (final a in audio)
        AudioPart(
          id: a.id,
          kind: a.kind,
          title: a.title,
          bytes: a.bytes,
          durationMs: a.durationMs,
          createdAt: a.createdAt,
          transcript: a.transcript,
          marks: [for (final m in a.marks) SoundMark(m.elementId, to(m.page), m.offsetMs)],
        ),
    ];

typedef _Element = ({ElementKind kind, String id, Map<String, Object?> data});

ElementPages _pagesOf(Map<String, _Element> elements) => {for (final e in elements.entries) if (e.value.data['p'] case final int p) e.key: p};

/// Where on its page an element lies.
String _lies(_Element e) => jsonEncode([for (final part in const ['pts', 'x', 'y', 'l', 't', 'r', 'b']) e.data[part]]);

/// An element without the number of its page.
String _bare(_Element e) => NoteDelta.digestOf({...e.data}..remove('p'));

/// Gives everything of [note] the page [to] says, leaving out the elements [drop] names (`kind:id`).
void _renumber(NoteData note, int Function(int page) to, Set<String> drop) {
  Map<int, List<T>> moved<T>(Map<int, List<T>> pages, ElementKind kind, String Function(T item) id) {
    final out = <int, List<T>>{};
    for (final page in pages.keys.toList()..sort()) {
      final kept = [for (final item in pages[page]!) if (!drop.contains(Replica.keyOf(kind, id(item)))) item];
      if (kept.isNotEmpty) out.putIfAbsent(to(page), () => []).addAll(kept);
    }
    return out;
  }

  note.strokes = moved(note.strokes, ElementKind.stroke, (s) => s.id);
  note.textBoxes = moved(note.textBoxes, ElementKind.box, (b) => b.id);
  note.images = moved(note.images, ElementKind.image, (m) => m.id);
  note.highlights = moved(note.highlights, ElementKind.mark, (h) => h.id);
  for (final list in note.strokes.values) {
    for (final s in list) {
      if (s.inkLink case InkLink(kind: InkLinkKind.page, :final page?)) s.inkLink = InkLink.page(to(page));
    }
  }
}
