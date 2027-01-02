import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/fsrs.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/review/mastery.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/study_material.dart';

final _t0 = DateTime(2026, 12, 1, 9);

int _n = 0;

/// A card of [source] on [page] that was answered [answers] (each at the time given, from a card never seen).
ReviewCard _card(String source, int? page, [List<Recall> answers = const [], DateTime? start]) {
  var s = const CardSchedule();
  var at = start ?? _t0;
  for (final r in answers) {
    s = s.review(r, at);
    at = at.add(const Duration(days: 1));
  }
  return ReviewCard(id: 'c${_n++}', source: source, card: Flashcard('q$_n', 'a', page: page), schedule: s);
}

MasteryEntry _row(String note, int? page, double score, [DateTime? at]) => MasteryEntry(id: 'm${_n++}', noteId: note, page: page, at: at ?? _t0, score: score, kind: 'quiz');

StudyUnit _unit(String note, int? from, int? to) => StudyUnit(id: 'u', noteId: note, title: 't', fromPage: from, toPage: to, minutes: 30);

GraphNode _node(String id, GraphNodeKind kind, String? note, int? page, int cluster) => GraphNode(id: id, kind: kind, label: id, noteId: note, page: page, cluster: cluster);

KnowledgeGraph _graph(String mode, List<GraphNode> nodes) => KnowledgeGraph(mode: mode, builtAt: _t0, nodes: nodes, edges: const [], clusters: const []);

void main() {
  test('a wrong answer shows as weak at once, a right one does not, and a later success lifts the cap', () {
    final wrong = MasteryIndex.of(const [], [_row('a', 0, 0)]);
    final right = MasteryIndex.of(const [], [_row('a', 0, 1)]);
    for (final d in [0, 1, 3]) {
      final at = _t0.add(Duration(days: d));
      expect(wrong.forNote('a', at).recall!, lessThan(weakRecall), reason: 'wrong, day $d');
      expect(right.forNote('a', at).recall!, greaterThanOrEqualTo(weakRecall), reason: 'right, day $d');
    }
    final mended = MasteryIndex.of(const [], [_row('a', 0, 0), _row('a', 0, 1, _t0.add(const Duration(hours: 1)))]);
    expect(mended.forNote('a', _t0).recall!, greaterThanOrEqualTo(weakRecall));
    // a card forgotten just now is weak too
    final again = MasteryIndex.of([_card('a', 0, [Recall.good, Recall.again])], const []);
    expect(again.forNote('a', _t0.add(const Duration(days: 1))).recall!, lessThan(weakRecall));
  });

  test('a place with no evidence is unknown, not zero', () {
    final i = MasteryIndex.of([_card('a', 1)], const []);
    final m = i.forNote('b', _t0);
    expect(m.recall, isNull);
    expect(m.known, 0);
    final unseen = i.forNote('a', _t0);
    expect(unseen.recall, isNull, reason: 'a card never answered is no evidence');
    expect(unseen.cards, 1);
    expect(unseen.unseen, 1);
    expect(unseen.due, 1);
    expect(unseen.known, 0);
    expect(MasteryIndex.empty.forNote('a', _t0).recall, isNull);
  });

  test('a card that was answered good fades with time, and the answer is what FSRS says', () {
    final c = _card('a', 0, [Recall.good]);
    final i = MasteryIndex.of([c], const []);
    final soon = i.forNote('a', _t0).recall!, later = i.forNote('a', _t0.add(const Duration(days: 30))).recall!, far = i.forNote('a', _t0.add(const Duration(days: 300))).recall!;
    expect(soon, closeTo(Fsrs().retrievability(c.schedule.stability!, 1), 1e-9), reason: 'recall is measured a day ahead');
    expect(later, lessThan(soon));
    expect(far, lessThan(later));
    expect(later, closeTo(Fsrs().retrievability(c.schedule.stability!, 31), 1e-9));
    expect(i.forNote('a', _t0).known, 1);
    expect(i.forNote('a', _t0).lastSeen, c.schedule.lastReview);
  });

  test('cards that were forgotten are weak and low, and are counted', () {
    final bad = _card('a', 0, [Recall.good, Recall.again, Recall.good, Recall.again]);
    expect(bad.schedule.weak, isTrue);
    final i = MasteryIndex.of([bad, _card('a', 0, [Recall.easy]), _card('a', 0)], const []);
    final m = i.forNote('a', _t0.add(const Duration(days: 10)));
    expect(m.cards, 3);
    expect(m.weak, 1);
    expect(m.unseen, 1);
    expect(m.due, greaterThanOrEqualTo(1));
  });

  test('log rows are replayed as answers: good ones last, wrong ones do not, and they fade', () {
    final good = MasteryIndex.of(const [], [_row('a', 2, 1), _row('a', 2, 0.9, _t0.add(const Duration(days: 1)))]);
    final bad = MasteryIndex.of(const [], [_row('a', 2, 0), _row('a', 2, 0.2, _t0.add(const Duration(days: 1)))]);
    final at = _t0.add(const Duration(days: 10));
    expect(good.forNote('a', at).recall!, greaterThan(bad.forNote('a', at).recall!));
    expect(good.forNote('a', at).recall!, greaterThan(good.forNote('a', at.add(const Duration(days: 60))).recall!));
    expect(good.forNote('a', at).cards, 0);
    expect(good.forNote('a', at).known, 1);
    // the order of the rows in the list does not matter: they are replayed in the order they happened
    final shuffled = MasteryIndex.of(const [], [_row('a', 2, 0.9, _t0.add(const Duration(days: 1))), _row('a', 2, 1)]);
    expect(shuffled.forNote('a', at).recall, good.forNote('a', at).recall);
    // hard sits between good and again
    double after(double score) => MasteryIndex.of(const [], [_row('a', 0, score)]).forNote('a', _t0.add(const Duration(days: 5))).recall!;
    expect(after(0.9), greaterThan(after(0.6)));
    expect(after(0.6), greaterThan(after(0.1)));
  });

  test('cards and log rows are combined by the answers behind them', () {
    final card = _card('a', 0, [Recall.good]);
    final cardOnly = MasteryIndex.of([card], const []);
    final logOnly = MasteryIndex.of(const [], [_row('a', 0, 0), _row('a', 0, 0, _t0.add(const Duration(hours: 1)))]);
    final both = MasteryIndex.of([card], [_row('a', 0, 0), _row('a', 0, 0, _t0.add(const Duration(hours: 1)))]);
    final at = _t0.add(const Duration(days: 3));
    final c = cardOnly.forNote('a', at).recall!, l = logOnly.forNote('a', at).recall!, b = both.forNote('a', at).recall!;
    expect(l, lessThan(c));
    expect(b, lessThan(c));
    expect(b, greaterThan(l));
    // one card answer (weight 1) and two logged answers (weight 2)
    expect(b, closeTo((c * 1 + l * 2) / 3, 1e-9));
  });

  test('a card on another note, in the graph, the pictures or an Anki deck has no place', () {
    final i = MasteryIndex.of([_card('graph', null, [Recall.good]), _card('pictures', null, [Recall.good]), _card('anki:deck', null, [Recall.good])], const []);
    expect(i.recallAt([const Place('graph'), const Place('pictures'), const Place('anki:deck')], _t0).cards, 0);
  });

  test('a unit takes the evidence of its pages and of the whole note, and nothing of other pages or notes', () {
    final i = MasteryIndex.of([
      _card('a', 2, [Recall.good]), // in the unit
      _card('a', 5, [Recall.good]), // in the unit
      _card('a', 6, [Recall.good]), // not
      _card('a', null, [Recall.good]), // the whole note: counts for every unit of it
      _card('b', 3, [Recall.good]), // another note
    ], [_row('a', 4, 1), _row('a', 9, 1)]);
    final m = i.forUnit(_unit('a', 2, 5), _t0);
    expect(m.cards, 3);
    expect(m.recall, isNotNull);
    // 4 pages: 2, 4, 5 have evidence, 3 has the whole note's, so all four
    expect(m.known, 1);
    final sparse = i.forUnit(_unit('a', 7, 9), _t0);
    expect(sparse.cards, 1, reason: 'only the whole-note card');
    expect(sparse.known, 1, reason: 'the whole-note card is evidence for every page, page 9 has a row');
    expect(i.forUnit(_unit('a', 10, 11), _t0).cards, 1);
    expect(i.forUnit(_unit('c', 0, 3), _t0).known, 0);
  });

  test('known is the share of the places that have evidence', () {
    final i = MasteryIndex.of([_card('a', 0, [Recall.good]), _card('a', 1)], [_row('a', 2, 1)]);
    final m = i.forUnit(_unit('a', 0, 3), _t0);
    expect(m.known, closeTo(0.5, 1e-9)); // pages 0 and 2 of 0..3
  });

  test('a unit with no pages is its whole note', () {
    final i = MasteryIndex.of([_card('a', 4, [Recall.good]), _card('a', 7, [Recall.good])], [_row('a', null, 1)]);
    final m = i.forUnit(_unit('a', null, null), _t0);
    expect(m.cards, 2);
    expect(m.recall, isNotNull);
    expect(m.known, 1);
  });

  test('a whole-note row counts once in a rollup of several pages, not once for each', () {
    final i = MasteryIndex.of(const [], [_row('a', null, 1)]);
    final m = i.recallAt([const Place('a', 0), const Place('a', 1), const Place('a', 2)], _t0);
    expect(m.recall, greaterThan(0.9));
    expect(m.known, 1);
    // one weighted answer of full marks and one page row of nothing: the same as without the duplicates
    final j = MasteryIndex.of(const [], [_row('a', null, 1), _row('a', 1, 0)]);
    final both = j.recallAt([const Place('a', 0), const Place('a', 1), const Place('a', 2)], _t0).recall!;
    final single = j.recallAt([const Place('a', 1)], _t0).recall!;
    expect(both, closeTo(single, 1e-9));
  });

  test('a topic of a facts graph is the places of its facts', () {
    final g = _graph('facts', [
      _node('f1', GraphNodeKind.fact, 'a', 1, 0),
      _node('f2', GraphNodeKind.fact, 'a', 2, 0),
      _node('f3', GraphNodeKind.fact, 'b', 0, 1),
      _node('n', GraphNodeKind.note, 'a', null, 0), // (a note node of a facts graph is not a place of the topic)
      _node('t', GraphNodeKind.topic, null, null, 0),
    ]);
    expect(MasteryIndex.placesOfTopic(g, 0), [const Place('a', 1), const Place('a', 2)]);
    final i = MasteryIndex.of([_card('a', 1, [Recall.good]), _card('a', 3, [Recall.good]), _card('b', 0, [Recall.again])], const []);
    final m = i.forTopic(g, 0, _t0);
    expect(m.cards, 1);
    expect(m.known, closeTo(0.5, 1e-9));
    final later = _t0.add(const Duration(days: 5));
    expect(i.forTopic(g, 1, later).recall, lessThan(i.forTopic(g, 0, later).recall!));
    expect(i.forTopic(g, 7, _t0).recall, isNull);
  });

  test('a topic of a notes graph is its notes as wholes', () {
    final g = _graph('notes', [
      _node('n1', GraphNodeKind.note, 'a', null, 0),
      _node('n2', GraphNodeKind.note, 'b', null, 0),
      _node('n3', GraphNodeKind.note, 'c', null, 1),
    ]);
    expect(MasteryIndex.placesOfTopic(g, 0), [const Place('a'), const Place('b')]);
    final i = MasteryIndex.of([_card('a', 3, [Recall.good]), _card('c', 0, [Recall.good])], [_row('b', 2, 0.9)]);
    final m = i.forTopic(g, 0, _t0);
    expect(m.cards, 1);
    expect(m.known, 1);
    expect(i.forNotes(['a', 'b', 'c', 'd'], _t0).known, closeTo(0.75, 1e-9));
  });

  test('a fact with no page takes the whole note', () {
    final g = _graph('facts', [_node('f1', GraphNodeKind.fact, 'a', null, 0)]);
    final i = MasteryIndex.of([_card('a', 4, [Recall.good])], const []);
    expect(i.forTopic(g, 0, _t0).cards, 1);
  });

  test('weak and fading', () {
    const high = Mastery(recall: 0.9), low = Mastery(recall: 0.4), none = Mastery.unknown;
    expect(low.isWeak, isTrue);
    expect(high.isWeak, isFalse);
    expect(none.isWeak, isFalse);
    expect(isFading(high, low), isTrue);
    expect(isFading(high, high), isFalse);
    expect(isFading(low, low), isFalse, reason: 'already weak: not fading');
    expect(isFading(none, low), isFalse);
    expect(isFading(high, none), isFalse);
    expect(weakRecall, 0.6);
  });

  test('building an index over thousands of cards is fast', () {
    final cards = [for (var i = 0; i < 5000; i++) _card('n${i % 40}', i % 30, [Recall.good, Recall.good])];
    final log = [for (var i = 0; i < 2000; i++) _row('n${i % 40}', i % 30, (i % 10) / 10)];
    final sw = Stopwatch()..start();
    final index = MasteryIndex.of(cards, log);
    final built = sw.elapsedMilliseconds;
    sw.reset();
    for (var i = 0; i < 40; i++) {
      index.forNote('n$i', _t0);
    }
    expect(built, lessThan(200), reason: 'a loose bound for a slow runner; it is a few ms');
    expect(sw.elapsedMilliseconds, lessThan(200));
  });

  test('a suspended card is never due, and still counts for what is known', () {
    final card = _card('a', 0, [Recall.again]);
    final later = _t0.add(const Duration(days: 30));
    final places = [const Place('a', 0)];
    expect(MasteryIndex.of([card], const []).dueCardIds(places, later), {card.id});
    final set = MasteryIndex.of([card], const [], suspended: {card.id});
    expect(set.dueCardIds(places, later), isEmpty);
    expect(set.recallAt(places, later).due, 0);
    expect(set.recallAt(places, later).recall, isNotNull);
  });
}
