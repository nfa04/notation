import 'dart:math' as math;

import '../core/fsrs.dart';
import '../core/spaced_repetition.dart';
import '../data/card_repository.dart';
import '../graph/graph_model.dart';
import 'mastery_repository.dart';
import 'study_material.dart';

/// Below this chance of remembering a part of the material counts as weak (a plan unit whose recall on the exam day is lower is a gap).
const weakRecall = 0.6;

/// Where something is known: a note and a page in it (zero-based). A [page] of null is the note as a whole.
class Place {
  final String noteId;
  final int? page;

  const Place(this.noteId, [this.page]);

  @override
  bool operator ==(Object other) => other is Place && other.noteId == noteId && other.page == page;

  @override
  int get hashCode => Object.hash(noteId, page); // (only ever used in memory: never stored, it changes with every start)

  @override
  String toString() => 'Place($noteId, $page)';
}

/// How well a set of places is known at some time, from every piece of evidence there is (see [MasteryIndex]).
class Mastery {
  /// The chance of remembering it, 0 to 1; null when nothing was ever tried there (unknown is not 0).
  final double? recall;

  /// The share of the places that have any evidence at all (a card answered, a quiz graded), 0 to 1.
  final double known;

  /// The cards of the places, those that are due then, those that are weak (forgotten again and again, or hard), and those never answered.
  final int cards, due, weak, unseen;

  /// When something was last answered there; null if never.
  final DateTime? lastSeen;

  const Mastery({this.recall, this.known = 0, this.cards = 0, this.due = 0, this.weak = 0, this.unseen = 0, this.lastSeen});

  static const unknown = Mastery();

  /// Whether there is evidence behind [recall].
  bool get hasEvidence => recall != null;

  /// Known, and below [weakRecall].
  bool get isWeak => recall != null && recall! < weakRecall;

  @override
  String toString() => 'Mastery(recall: ${recall?.toStringAsFixed(2)}, known: ${known.toStringAsFixed(2)}, cards: $cards, due: $due, weak: $weak, unseen: $unseen)';
}

/// Recall that is fine today but below [weakRecall] on the exam day: what has to be gone over before it.
bool isFading(Mastery today, Mastery atExam) => today.recall != null && today.recall! >= weakRecall && atExam.recall != null && atExam.recall! < weakRecall;

/// How far ahead recall is measured: the recall "at" a time is the chance of remembering one day later. "Do you remember it this second"
/// is always about 1 right after an answer, wrong answers included; one day on, a place that was answered badly shows as it is, and one
/// that was answered well still holds. (So "on the exam day" means through it.)
const recallHorizon = Duration(days: 1);

/// The most a place can show while its last answer was a failure (a wrong quiz answer or mock-exam question, an Again on a card that is
/// not yet learned): below [weakRecall] until a later answer succeeds, however soon it is asked, because one day of forgetting alone does
/// not lower a fresh wrong answer far enough.
const failedRecall = 0.5;

/// The most answers one card, or one place's quiz answers, count for: a card answered thirty times is not thirty times as certain as one
/// answered ten times.
const _maxWeight = 10;

/// The answers of one place (a note and a page, or the note as a whole) as the index keeps them.
class _Bucket {
  final List<ReviewCard> cards = [];
  final List<MasteryEntry> log = [];

  /// What replaying the log gives: how firmly it is known, when it was last answered, and how many answers.
  double? logStability;
  DateTime? logLast;
  int logCount = 0;

  /// Whether the last logged answer was a failure.
  bool logFailed = false;

  /// The seen cards and their weights (set when the index is done).
  final List<(ReviewCard, int)> seen = [];

  bool get hasEvidence => seen.isNotEmpty || logCount > 0;
}

class _NoteBucket {
  final Map<int, _Bucket> pages = {};
  _Bucket? whole;
  bool hasEvidence = false;
}

/// What is known, worked out from the cards (their FSRS memory state) and the evidence log: for any set of places, at any time. It is made
/// once from the rows and then asked, so that a plan, the graph and the hub all read the same numbers.
///
/// **Evidence.** A card is at the place (its note, its page); a log row is at the place it names. A place with a page takes the evidence of
/// that page and of the note as a whole (a row without a page counts for every page of its note); a place without a page takes every row of
/// its note. A rollup counts each piece of evidence once however many of its places it matches.
///
/// **Recall at a time.** The recall of a card is its FSRS retrievability then (cards never answered count for nothing but [Mastery.unseen]).
/// The log rows of a place are given in the order they happened, as answers (a score of 0.8 or more is good, 0.5 or more hard, else again), from
/// a card that was never seen: what comes out is one stability for the place, which fades with time as a card does. The recall of a rollup is
/// the mean of these, each weighted by the answers behind it: one for each answer to a card (its reviews and lapses, at least one, at most ten),
/// and one for each logged answer of a place (at most ten for the place). With no evidence the recall is null.
class MasteryIndex {
  final Fsrs _fsrs;
  final Map<String, _NoteBucket> _notes = {};

  /// Cards set aside: what was answered on them still counts, but they are never due.
  final Set<String> _suspended;

  /// Whether a card's source is a note (not the graph's old cards, pictures, or an Anki deck: those have no place).
  static bool isNoteSource(String source) => source != CardRepository.graphSource && source != CardRepository.pictureSource && !source.startsWith('anki:') && !source.startsWith(CardRepository.handPrefix);

  MasteryIndex.of(Iterable<ReviewCard> cards, Iterable<MasteryEntry> log, {Fsrs? fsrs, Set<String> suspended = const {}}) : _fsrs = fsrs ?? Fsrs(), _suspended = suspended {
    for (final c in cards) {
      if (!isNoteSource(c.source)) continue;
      _bucket(c.source, c.card.page).cards.add(c);
    }
    for (final e in log) {
      _bucket(e.noteId, e.page).log.add(e);
    }
    for (final n in _notes.values) {
      for (final b in [...n.pages.values, ?n.whole]) {
        _finish(b);
        if (b.hasEvidence) n.hasEvidence = true;
      }
    }
  }

  static final empty = MasteryIndex.of(const [], const []);

  _Bucket _bucket(String noteId, int? page) {
    final n = _notes[noteId] ??= _NoteBucket();
    return page == null ? (n.whole ??= _Bucket()) : (n.pages[page] ??= _Bucket());
  }

  static bool _seen(CardSchedule s) => s.reps > 0 || s.lapses > 0 || s.stability != null || s.lastReview != null;

  static Recall _answer(double score) => score >= 0.8 ? Recall.good : (score >= 0.5 ? Recall.hard : Recall.again);

  void _finish(_Bucket b) {
    for (final c in b.cards) {
      if (_seen(c.schedule)) b.seen.add((c, (c.schedule.reps + c.schedule.lapses).clamp(1, _maxWeight)));
    }
    if (b.log.isEmpty) return;
    b.log.sort((x, y) => x.at.compareTo(y.at));
    var s = const CardSchedule();
    for (final e in b.log) {
      s = s.review(_answer(e.score), e.at, fsrs: _fsrs);
    }
    b.logStability = s.stability;
    b.logLast = s.lastReview;
    b.logCount = b.log.length;
    b.logFailed = _answer(b.log.last.score) == Recall.again;
  }

  /// How likely the card is remembered at [when]; null for one never answered.
  double? _cardRecall(CardSchedule s, DateTime when) {
    if (!_seen(s)) return null;
    var stability = s.stability;
    var last = s.lastReview;
    if (stability == null) {
      // scheduled before FSRS: the interval it had is about how long it is known (as CardSchedule.review takes it over)
      stability = s.interval > 0 ? s.interval : 1.0;
      last ??= s.due?.subtract(Duration(days: s.interval.round()));
    }
    if (last == null) return null;
    final r = _fsrs.retrievability(stability, math.max(0, when.add(recallHorizon).difference(last).inDays));
    // (a card whose last answer was Again and that is not learned again yet)
    return s.reps == 0 && s.interval == 0 ? math.min(r, failedRecall) : r;
  }

  /// The buckets of [places] with the places that have evidence, each bucket once.
  ({List<_Bucket> buckets, int places, int known}) _match(Iterable<Place> places) {
    final wanted = <String, ({bool all, Set<int> pages})>{};
    final seenPlaces = <Place>{};
    var known = 0;
    for (final p in places) {
      if (!seenPlaces.add(p)) continue;
      final n = _notes[p.noteId];
      final w = wanted[p.noteId] ?? (all: false, pages: <int>{});
      wanted[p.noteId] = p.page == null ? (all: true, pages: w.pages) : (all: w.all, pages: w.pages..add(p.page!));
      if (n == null) continue;
      if (p.page == null ? n.hasEvidence : ((n.pages[p.page!]?.hasEvidence ?? false) || (n.whole?.hasEvidence ?? false))) known++;
    }
    final out = <_Bucket>[];
    for (final e in wanted.entries) {
      final n = _notes[e.key];
      if (n == null) continue;
      if (e.value.all) {
        out.addAll(n.pages.values);
      } else {
        for (final page in e.value.pages) {
          final b = n.pages[page];
          if (b != null) out.add(b);
        }
      }
      if (n.whole != null) out.add(n.whole!);
    }
    return (buckets: out, places: seenPlaces.length, known: known);
  }

  /// Whether anything was ever tried in the note (or a card was answered there): nothing has to be worked out for one without.
  bool hasEvidence(String noteId) => _notes[noteId]?.hasEvidence ?? false;

  /// The recall of the logged answers of [b] at [when]; null when there are none.
  double? _logRecall(_Bucket b, DateTime when) {
    final s = b.logStability, at = b.logLast;
    if (s == null || at == null) return null;
    final r = _fsrs.retrievability(s, math.max(0, when.add(recallHorizon).difference(at).inDays));
    return b.logFailed ? math.min(r, failedRecall) : r;
  }

  /// The recall of the weakest single thing at [places] at [when] (the card, or the answers of a place, that is remembered worst); null
  /// when nothing was tried there. [recallAt] is the mean.
  double? weakestAt(Iterable<Place> places, DateTime when) {
    double? low;
    void take(double? r) {
      if (r != null && (low == null || r < low!)) low = r;
    }

    for (final b in _match(places).buckets) {
      for (final (c, _) in b.seen) {
        take(_cardRecall(c.schedule, when));
      }
      take(_logRecall(b, when));
    }
    return low?.clamp(0.0, 1.0).toDouble();
  }

  /// What is known of [places] at [when] (today, or the day of an exam: what has faded by then is counted).
  Mastery recallAt(Iterable<Place> places, DateTime when) {
    final m = _match(places);
    var sum = 0.0, weight = 0;
    var cards = 0, due = 0, weak = 0, unseen = 0;
    DateTime? last;
    void seenAt(DateTime? t) {
      if (t != null && (last == null || t.isAfter(last!))) last = t;
    }

    for (final b in m.buckets) {
      for (final c in b.cards) {
        cards++;
        if (c.schedule.isDue(when) && !_suspended.contains(c.id)) due++;
        if (c.schedule.weak) weak++;
        if (!_seen(c.schedule)) unseen++;
      }
      for (final (c, w) in b.seen) {
        final r = _cardRecall(c.schedule, when);
        seenAt(c.schedule.lastReview);
        if (r == null) continue;
        sum += r * w;
        weight += w;
      }
      final logged = _logRecall(b, when);
      if (logged != null) {
        final w = math.min(b.logCount, _maxWeight);
        sum += logged * w;
        weight += w;
        seenAt(b.logLast);
      }
    }
    return Mastery(
      recall: weight == 0 ? null : (sum / weight).clamp(0.0, 1.0).toDouble(),
      known: m.places == 0 ? 0 : m.known / m.places,
      cards: cards,
      due: due,
      weak: weak,
      unseen: unseen,
      lastSeen: last,
    );
  }

  /// The places of a plan unit: each of its pages, or its note as a whole when it has no pages (a section of the written document).
  static List<Place> placesOfUnit(StudyUnit u) => u.manual ? const [] : u.hasPages ? [for (var p = u.fromPage!; p <= u.toPage!; p++) Place(u.noteId, p)] : [Place(u.noteId)];

  /// The places of a topic (graph cluster): those of its facts in a graph of facts (a fact with no page is its note as a whole), its notes
  /// in a graph of notes, and in a graph of concepts where they are defined and their relations stated, each once (see
  /// [KnowledgeGraph.topicPlaces]).
  static List<Place> placesOfTopic(KnowledgeGraph g, int cluster) {
    if (g.kind == GraphMode.concepts) return [for (final (noteId, page) in g.topicPlaces(cluster).keys) Place(noteId, page)];
    return [
      for (final n in g.nodes)
        if (n.cluster == cluster && n.kind == g.kind.nodeKind && n.noteId != null) Place(n.noteId!, g.kind.hasPages ? n.page : null),
    ];
  }

  /// The cards at [places], each once (the cards of a place with a page are those of the page and of its note as a whole).
  List<ReviewCard> cardsAt(Iterable<Place> places) => [for (final b in _match(places).buckets) ...b.cards];

  /// The ids of the cards at [places] that are due at [when]: what a review of those places goes through.
  Set<String> dueCardIds(Iterable<Place> places, DateTime when) => {for (final c in cardsAt(places)) if (c.schedule.isDue(when) && !_suspended.contains(c.id)) c.id};

  /// Whether the checked answers in [log] (in the order they happened) show that it is known: the last one was right, and the last three
  /// together were at least 0.8. So one wrong answer is made good by three right ones, not by the next lucky one.
  static bool _strong(List<MasteryEntry> log) {
    if (log.isEmpty || _answer(log.last.score) != Recall.good) return false;
    final last = log.length > 3 ? log.sublist(log.length - 3) : log;
    return last.fold<double>(0, (n, e) => n + e.score) / last.length >= 0.8 - 1e-9;
  }

  /// How many right answers show a part that has no pages (a section of a written document).
  static const answersForSection = 3;

  /// The share (0 to 1) of [u] that strong checked results show to be known, without a study session. Only the log counts (quizzes, exams,
  /// problems, oral exams), not the cards: those are answered in passing and graded by feeling.
  ///
  /// A part with pages: the share of its pages with strong results of their own; an answer about the note as a whole says nothing of a page.
  /// A part without pages takes all answers of its note, and there have to be [answersForSection] right ones for each of the [sharing]
  /// parts of the plan that go by this note as a whole: which of them an answer was about is not known.
  double provenShare(StudyUnit u, {int sharing = 1}) {
    final n = u.manual ? null : _notes[u.noteId];
    if (n == null) return 0;
    if (u.hasPages) {
      final from = u.fromPage!, to = u.toPage!;
      if (to < from) return 0;
      return [for (var p = from; p <= to; p++) if (_strong(n.pages[p]?.log ?? const [])) p].length / (to - from + 1);
    }
    final log = [for (final b in [...n.pages.values, ?n.whole]) ...b.log]..sort((x, y) => x.at.compareTo(y.at));
    if (!_strong(log)) return 0;
    final right = log.where((e) => _answer(e.score) == Recall.good).length;
    return math.min(1.0, right / (answersForSection * math.max(1, sharing)));
  }

  Mastery forUnit(StudyUnit u, DateTime when) => recallAt(placesOfUnit(u), when);

  Mastery forTopic(KnowledgeGraph g, int cluster, DateTime when) => recallAt(placesOfTopic(g, cluster), when);

  Mastery forNote(String noteId, DateTime when) => recallAt([Place(noteId)], when);

  Mastery forNotes(Iterable<String> noteIds, DateTime when) => recallAt([for (final id in noteIds) Place(id)], when);
}
