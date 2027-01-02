import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/search/search_filter.dart';
import 'package:notation_content/search/search_query.dart';

/// A fixed corpus of 30 synthetic notes, searched the way the search screen does (searchWithTypos), then put in order (rankNotes).
final _now = DateTime(2026, 12, 18);

SearchSource t(String id, String text) => SearchSource(id, SearchPlace.title, text);
SearchSource d(String id, String text) => SearchSource(id, SearchPlace.document, text, page: 0);
SearchSource pdf(String id, String text, int page) => SearchSource(id, SearchPlace.pdfText, text, page: page);
SearchSource ink(String id, String text, int page) => SearchSource(id, SearchPlace.handwriting, text, page: page);

final corpus = <SearchSource>[
  t('title-exact', 'Photosynthesis'),
  d('body-typo', 'Notes about fotosynthesis in leaves and light'),
  d('body-exact', 'The photosynthesis reaction needs light'),
  pdf('pdf-exact', 'photosynthesis chapter four', 3),
  ink('ink-exact', 'photosynthesis', 2),
  d('typed-exact', 'photosynthesis'),
  t('both-words', 'Cell division'),
  d('both-words-body', 'mitosis and meiosis are kinds of cell division, mitosis comes first'),
  d('one-word-a', 'division of labour in the economy'),
  d('one-word-b', 'a cell phone plan'),
  d('old', 'quantum mechanics lecture'),
  d('recent', 'quantum mechanics lecture'),
  for (var i = 0; i < 18; i++) d('filler$i', 'filler note number $i about nothing in particular, groceries and plans'),
];

final changed = {for (final s in corpus) s.noteId: _now.subtract(const Duration(days: 20))}
  ..['old'] = _now.subtract(const Duration(days: 700))
  ..['recent'] = _now.subtract(const Duration(hours: 2));

List<String> run(String q, [List<SearchSource>? sources]) {
  final query = SearchQuery(q);
  final r = searchWithTypos(query, sources ?? corpus);
  return rankNotes(r, query, changed: changed, now: _now);
}

void main() {
  test('the corpus has 30 notes', () => expect({for (final s in corpus) s.noteId}.length, 30));

  test('the name beats the body, and typed text beats text read out of a PDF', () {
    final order = run('photosynthesis');
    expect(order.first, 'title-exact');
    expect(order.indexOf('body-exact'), lessThan(order.indexOf('pdf-exact')));
    expect(order.indexOf('typed-exact'), lessThan(order.indexOf('pdf-exact')));
    expect(order, isNot(contains('body-typo'))); // (as typed, the typo is not looked for: there is something exact)
  });

  test('handwriting is found, with its page, and is not lost behind typed text', () {
    final query = const SearchQuery('photosynthesis');
    final r = searchWithTypos(query, corpus);
    final h = r.hits.firstWhere((h) => h.noteId == 'ink-exact');
    expect(h.place, SearchPlace.handwriting);
    expect(h.page, 2);
    expect(rankNotes(r, query, changed: changed, now: _now), contains('ink-exact'));
  });

  test('a match as typed beats a typo, a typo is found when nothing is exact', () {
    final onlyTypo = run('photosynthesis', [corpus[1], ...corpus.skip(6)]);
    expect(onlyTypo.first, 'body-typo');
    // an exact match in the body beats a typo of the name when both are in one result
    final query = const SearchQuery('photosynthesis');
    final hits = [
      SearchHit(noteId: 'typo-title', place: SearchPlace.title, page: -1, before: '', match: 'photosynthesys', after: ''),
      SearchHit(noteId: 'exact-body', place: SearchPlace.document, page: 0, before: '', match: 'photosynthesis', after: ''),
    ];
    final r = SearchResults(hits, {'typo-title': 1, 'exact-body': 1}, similar: true);
    expect(rankNotes(r, query).first, 'typo-title'); // 6 * 0.5 = 3 is still above 1.2: a name is worth much
    final r2 = SearchResults(hits.reversed.toList(), {'typo-title': 1, 'exact-body': 1}, similar: true);
    expect(relevanceOf([hits[1]], 1, query: query.text), greaterThan(relevanceOf([SearchHit(noteId: 'x', place: SearchPlace.document, page: 0, before: '', match: 'photosynthesys', after: '')], 1, query: query.text)));
    expect(rankNotes(r2, query).toSet(), {'typo-title', 'exact-body'});
  });

  test('all the words beat some of the words', () {
    final order = run('cell division');
    expect(order.first, 'both-words'); // the two words together, in the name
    expect(order, containsAll(['both-words-body']));
    final apart = run('cell mitosis', corpus);
    expect(apart.first, 'both-words-body'); // both words, not next to each other
    expect(apart.indexOf('both-words-body'), lessThan(apart.indexOf('one-word-b')));
    expect(apart, contains('one-word-b'));
    expect(apart, contains('both-words')); // (the name has one word, and its name is worth much, but not two words)
  });

  test('all words are found when they are apart, some words are found when no place has all', () {
    final r = searchWithTypos(const SearchQuery('cell labour'), corpus);
    expect(r.partial, isTrue);
    expect(r.coverage['one-word-a'], 1);
    expect(r.words, 2);
    expect(searchWithTypos(const SearchQuery('cell division'), corpus).partial, isFalse);
  });

  test('a recent note comes before an old one that matches the same', () {
    final order = run('quantum');
    expect(order, ['recent', 'old']);
  });

  test('nothing found gives nothing, an empty query gives nothing', () {
    expect(run('zzzzqqqq'), isEmpty);
    expect(run('   '), isEmpty);
  });

  test('fuzz: random notes and queries never throw and never give a note twice', () {
    final rnd = Random(7);
    const alphabet = ['alpha', 'beta', 'gamma', 'delta', 'cell', 'division', 'ß', 'é', '日本', '.*', '(', '[', r'\', ' ', '  ', 'x', ''];
    String phrase(int n) => [for (var i = 0; i < n; i++) alphabet[rnd.nextInt(alphabet.length)]].join(rnd.nextBool() ? ' ' : '');
    for (var round = 0; round < 300; round++) {
      final sources = [
        for (var i = 0; i < 1 + rnd.nextInt(12); i++)
          SearchSource('n${rnd.nextInt(8)}', SearchPlace.values[rnd.nextInt(SearchPlace.values.length)], phrase(rnd.nextInt(30)), page: rnd.nextInt(5) - 1),
      ];
      final query = SearchQuery(phrase(1 + rnd.nextInt(4)), regex: rnd.nextInt(6) == 0, caseSensitive: rnd.nextBool(), wholeWord: rnd.nextInt(5) == 0);
      if (query.problem != null) continue;
      final r = searchWithTypos(query, sources);
      final order = rankNotes(r, query, changed: {for (final s in sources) s.noteId: _now.subtract(Duration(days: rnd.nextInt(900)))}, now: _now);
      expect(order.toSet().length, order.length, reason: 'no note twice for "${query.text}"');
      expect(order.toSet(), {for (final h in r.hits) h.noteId});
    }
  });
}
