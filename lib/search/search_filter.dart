import 'package:notation_content/data/note_data.dart';
import '../tags/tag_names.dart';
import 'package:notation_content/search/search_query.dart';

/// What kind of note to look in.
enum SearchKind { any, notes, pdfs }

/// How recently a note was changed.
enum SearchAge {
  any(null),
  day(Duration(days: 1)),
  week(Duration(days: 7)),
  month(Duration(days: 30)),
  year(Duration(days: 365));

  final Duration? span;
  const SearchAge(this.span);
}

/// How the notes that were found are put in order.
enum SearchOrder { relevance, changed, mostMatches, title }

/// How much a match in [place] says about the note: its name counts most, text somebody wrote more than text read out of a PDF.
double placeWeight(SearchPlace place) => switch (place) {
      SearchPlace.title => 6,
      SearchPlace.pdfName => 4,
      SearchPlace.document => 1.2,
      SearchPlace.textBox => 1.2,
      SearchPlace.handwriting => 1,
      SearchPlace.spoken => 0.9,
      SearchPlace.pdfText => 0.7,
    };

final _whitespaceRe = RegExp(r'\s+');

/// How well a note answers a search, from the places of its [hits] and how many matches there are in all ([total]): the places add
/// up, and each further match counts less than the one before (a word said ten times is not ten times as good).
///
/// With [query] given, a match that is not the words as typed (a typo found) counts half: an exact hit beats a near one.
double relevanceOf(Iterable<SearchHit> hits, int total, {String? query}) {
  var score = 0.0;
  final seen = <SearchPlace, int>{};
  final q = query?.trim().toLowerCase();
  final words = q == null || q.isEmpty ? const <String>[] : q.split(_whitespaceRe);
  for (final h in hits) {
    final n = seen[h.place] = (seen[h.place] ?? 0) + 1;
    final lower = h.match.toLowerCase();
    final exact = q == null || q.isEmpty || lower.contains(q) || words.any((w) => w == lower);
    score += placeWeight(h.place) / n * (exact ? 1 : 0.5);
  }
  // (hits past those kept still say something)
  final kept = hits.length;
  if (total > kept) score += 0.3 * (1 - 1 / (1 + (total - kept) / 10));
  return score;
}

/// The groups of places the search can be limited to; the names (of the note and of its PDF) count as one.
const searchPlaceGroups = <List<SearchPlace>>[
  [SearchPlace.title, SearchPlace.pdfName],
  [SearchPlace.document],
  [SearchPlace.textBox],
  [SearchPlace.pdfText],
  [SearchPlace.handwriting],
  [SearchPlace.spoken],
];

/// Which notes and which parts of them a search looks in: the query says what to find, this says where.
class SearchFilter {
  /// The places of a note to look in.
  final Set<SearchPlace> places;
  final SearchKind kind;
  final SearchAge age;

  /// Only notes in this folder (or one inside it), or null for any.
  final String? folderId;
  final bool favoritesOnly;

  /// Only notes with one of these tags (or a tag nested under one of them); empty for any.
  final Set<String> tags;

  static final _allPlaces = Set<SearchPlace>.unmodifiable(SearchPlace.values);

  SearchFilter({Set<SearchPlace>? places, this.kind = SearchKind.any, this.age = SearchAge.any, this.folderId, this.favoritesOnly = false, Set<String> tags = const {}})
      : places = places == null || places.isEmpty ? _allPlaces : Set.unmodifiable(places),
        tags = Set.unmodifiable(tags);

  /// Whether it limits nothing.
  bool get isDefault => places.length == SearchPlace.values.length && kind == SearchKind.any && age == SearchAge.any && folderId == null && !favoritesOnly && tags.isEmpty;

  /// How many of its parts limit something.
  int get activeCount =>
      (places.length == SearchPlace.values.length ? 0 : 1) +
      (kind == SearchKind.any ? 0 : 1) +
      (age == SearchAge.any ? 0 : 1) +
      (folderId == null ? 0 : 1) +
      (favoritesOnly ? 1 : 0) +
      (tags.isEmpty ? 0 : 1);

  /// Whether it limits which notes are looked in (and not only which parts of them).
  bool get limitsNotes => kind != SearchKind.any || age != SearchAge.any || folderId != null || favoritesOnly || tags.isNotEmpty;

  SearchFilter copyWith({Set<SearchPlace>? places, SearchKind? kind, SearchAge? age, String? folderId, bool clearFolder = false, bool? favoritesOnly, Set<String>? tags}) => SearchFilter(
        places: places ?? this.places,
        kind: kind ?? this.kind,
        age: age ?? this.age,
        folderId: clearFolder ? null : folderId ?? this.folderId,
        favoritesOnly: favoritesOnly ?? this.favoritesOnly,
        tags: tags ?? this.tags,
      );

  /// Whether [note] passes the limits on notes. [folders] tells the folder tree, [now] is what "recently" counts back from and
  /// [noteTags] are the tags of the note.
  bool allowsNote(NoteSummary note, Map<String, FolderEntry> folders, {DateTime? now, Set<String> noteTags = const {}}) {
    if (kind == SearchKind.notes && note.isPdf) return false;
    if (kind == SearchKind.pdfs && !note.isPdf) return false;
    if (favoritesOnly && !note.favorite) return false;
    final span = age.span;
    if (span != null && note.updatedAt.isBefore((now ?? DateTime.now()).subtract(span))) return false;
    if (folderId != null && !_inFolder(note.folderId, folders)) return false;
    if (tags.isNotEmpty && !noteTags.any((t) => tags.any((wanted) => tagIsUnder(t, wanted)))) return false;
    return true;
  }

  bool _inFolder(String? from, Map<String, FolderEntry> folders) {
    var id = from;
    for (var depth = 0; id != null && depth < 64; depth++) {
      if (id == folderId) return true;
      id = folders[id]?.parentId;
    }
    return false;
  }

  /// The pieces of text in [sources] that this lets through.
  List<SearchSource> apply(List<SearchSource> sources, Map<String, NoteSummary> notes, Map<String, FolderEntry> folders,
      {DateTime? now, Map<String, Set<String>> tagsOfNotes = const {}}) {
    if (isDefault) return sources;
    final byNote = <String, bool>{};
    return [
      for (final s in sources)
        if (places.contains(s.place) &&
            (!limitsNotes ||
                byNote.putIfAbsent(s.noteId, () {
                  final n = notes[s.noteId];
                  return n != null && allowsNote(n, folders, now: now, noteTags: tagsOfNotes[s.noteId] ?? const {});
                })))
          s,
    ];
  }

  Map<String, Object?> toJson() => {
        'v': 2,
        'places': [for (final p in places) p.name],
        'kind': kind.name,
        'age': age.name,
        if (folderId != null) 'folder': folderId,
        'fav': favoritesOnly,
        'tags': tags.toList()..sort(),
      };

  /// The filter [toJson] made; what is missing or unknown counts as no limit.
  static SearchFilter fromJson(Map<Object?, Object?> j) {
    final places = {
      for (final n in (j['places'] as List?) ?? const [])
        for (final p in SearchPlace.values)
          if (p.name == n) p,
    };
    // (kept before what was said could be searched: with every place there was then, it still means everywhere)
    if (j['v'] != 2 && places.length == SearchPlace.values.length - 1 && !places.contains(SearchPlace.spoken)) places.add(SearchPlace.spoken);
    return SearchFilter(
      places: places,
      kind: SearchKind.values.where((k) => k.name == j['kind']).firstOrNull ?? SearchKind.any,
      age: SearchAge.values.where((a) => a.name == j['age']).firstOrNull ?? SearchAge.any,
      folderId: j['folder'] as String?,
      favoritesOnly: j['fav'] == true,
      tags: {for (final t in (j['tags'] as List?) ?? const []) '$t'},
    );
  }
}

/// The notes of [r] best match first: notes with more of the typed words come before any with fewer, then by [relevanceOf]
/// plus a little for a recently changed note ([changed] has when each note last changed; an unknown note counts as old). Ties
/// keep the order of [r]'s hits, and each note appears once.
List<String> rankNotes(SearchResults r, SearchQuery query, {Map<String, DateTime> changed = const {}, DateTime? now}) {
  final byNote = <String, List<SearchHit>>{};
  for (final h in r.hits) {
    byNote.putIfAbsent(h.noteId, () => []).add(h);
  }
  final at = now ?? DateTime.now();
  final order = byNote.keys.toList();
  final score = <String, double>{};
  for (final id in order) {
    var s = relevanceOf(byNote[id]!, r.countByNote[id] ?? 0, query: r.partial || query.regex ? null : query.text);
    // (a note with all the words is worth more than any amount of one word; up to a quarter point for a note changed today, fading over 90 days)
    s += (r.coverage[id] ?? 0) * 100;
    final when = changed[id];
    if (when != null) {
      final days = at.difference(when).inHours / 24;
      s += 0.25 / (1 + (days < 0 ? 0 : days) / 90);
    }
    score[id] = s;
  }
  final first = {for (var i = 0; i < order.length; i++) order[i]: i};
  order.sort((a, b) {
    final c = score[b]!.compareTo(score[a]!);
    return c != 0 ? c : first[a]!.compareTo(first[b]!);
  });
  return order;
}
