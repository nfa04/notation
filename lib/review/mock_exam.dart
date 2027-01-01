import 'dart:convert';
import 'dart:math' as math;

import '../ai/flashcards.dart';
import '../data/card_repository.dart';
import '../data/learning_repository.dart';
import '../data/page_move_repository.dart';
import '../data/settings_repository.dart';
import '../core/page_moves.dart';

/// How a question was marked after the exam.
enum Mark {
  wrong(0),
  partly(0.5),
  right(1);

  /// The share of the question's points it earned.
  final double share;
  const Mark(this.share);
}

/// A question as the exam itself keeps it: the card and where it belongs. A card made for an exam is taken away again when it was
/// answered right (or with the exam), and this is what a retake makes it from.
class ExamQuestion {
  final String source;
  final Flashcard card;

  const ExamQuestion(this.source, this.card);

  Map<String, Object?> toJson() => {'src': source, 'f': card.front, 'b': card.back, 'k': card.kind, 'p': ?card.page, 'm': ?card.media};

  static ExamQuestion? fromJson(Object? j) {
    if (j is! Map || j['src'] is! String || j['f'] is! String || j['b'] is! String) return null;
    return ExamQuestion(
      j['src'] as String,
      Flashcard(j['f'] as String, j['b'] as String,
          page: j['p'] is int ? j['p'] as int : null, kind: j['k'] is String ? j['k'] as String : CardKind.basic, media: j['m'] is Map ? (j['m'] as Map).cast<String, Object?>() : null),
    );
  }
}

/// A practice exam made of the cards of a course (or of decks): [cardIds] are the questions, asked with no answer showing and a clock running; after
/// it the student marks each answer against the card. Kept in the settings as `mock_exam:<id>` (synced like the study plans), so an exam
/// that is under way survives a restart and a finished one stays as a result.
class MockExam {
  final String id;
  final String? courseId;
  final String title;
  final int minutes;
  final List<String> cardIds;

  /// When it was started (the clock runs from here); null before.
  final DateTime? startedAt;

  /// When it was handed in; null while it is open.
  final DateTime? finishedAt;

  /// What was typed or noted for each question (by card id), the questions put off, and the marks.
  final Map<String, String> answers;
  final Set<String> flagged;
  final Map<String, Mark> marks;

  /// The answers written by hand (by card id): the picture of the writing (see `CardRepository.putPicture`).
  final Map<String, String> pictures;

  /// The cards that were made for this exam (the pages of a past paper, questions the assistant wrote): the ones answered right are
  /// taken away again when it is marked, so that only the mistakes stay as cards.
  final Set<String> made;

  /// The questions that were made for this exam, as it keeps them (by card id).
  final Map<String, ExamQuestion> inline;

  /// Whether the person gave it its title (else it goes by its course).
  final bool named;

  const MockExam({
    required this.id,
    this.courseId,
    required this.title,
    required this.minutes,
    required this.cardIds,
    this.startedAt,
    this.finishedAt,
    this.answers = const {},
    this.pictures = const {},
    this.flagged = const {},
    this.marks = const {},
    this.made = const {},
    this.inline = const {},
    this.named = false,
  });

  bool get finished => finishedAt != null;
  bool get started => startedAt != null;

  /// When the time is up.
  DateTime? get endsAt => startedAt?.add(Duration(minutes: minutes));

  Duration remaining(DateTime now) => endsAt == null ? Duration(minutes: minutes) : endsAt!.difference(now);

  /// Every question marked.
  bool get marked => cardIds.isNotEmpty && cardIds.every(marks.containsKey);

  /// The share of the points earned (0 to 1) once all are marked; null before.
  double? get score => marked ? cardIds.fold<double>(0, (s, id) => s + marks[id]!.share) / cardIds.length : null;

  MockExam copyWith({String? title, bool? named, int? minutes, List<String>? cardIds, DateTime? startedAt, DateTime? finishedAt, Map<String, String>? answers, Set<String>? flagged, Map<String, Mark>? marks, Set<String>? made, Map<String, ExamQuestion>? inline, Map<String, String>? pictures}) => MockExam(
        id: id,
        courseId: courseId,
        title: title ?? this.title,
        named: named ?? this.named,
        minutes: minutes ?? this.minutes,
        cardIds: cardIds ?? this.cardIds,
        startedAt: startedAt ?? this.startedAt,
        finishedAt: finishedAt ?? this.finishedAt,
        answers: answers ?? this.answers,
        pictures: pictures ?? this.pictures,
        flagged: flagged ?? this.flagged,
        marks: marks ?? this.marks,
        made: made ?? this.made,
        inline: inline ?? this.inline,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'course': ?courseId,
        'title': title,
        'min': minutes,
        'cards': cardIds,
        'start': ?startedAt?.millisecondsSinceEpoch,
        'end': ?finishedAt?.millisecondsSinceEpoch,
        if (answers.isNotEmpty) 'answers': answers,
        if (pictures.isNotEmpty) 'pics': pictures,
        if (flagged.isNotEmpty) 'flags': flagged.toList(),
        if (marks.isNotEmpty) 'marks': {for (final e in marks.entries) e.key: e.value.name},
        if (made.isNotEmpty) 'made': made.toList(),
        if (inline.isNotEmpty) 'q': {for (final e in inline.entries) e.key: e.value.toJson()},
        if (named) 'named': true,
      };

  static MockExam? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['cards'] is! List) return null;
    DateTime? time(Object? v) => v is int ? DateTime.fromMillisecondsSinceEpoch(v) : null;
    return MockExam(
      id: j['id'] as String,
      courseId: j['course'] as String?,
      title: j['title'] is String ? j['title'] as String : '',
      minutes: j['min'] is int ? math.max(1, j['min'] as int) : 30,
      cardIds: [for (final c in j['cards'] as List) if (c is String) c],
      startedAt: time(j['start']),
      finishedAt: time(j['end']),
      answers: {for (final e in ((j['answers'] as Map?) ?? const {}).entries) if (e.key is String && e.value is String) e.key as String: e.value as String},
      flagged: {for (final f in (j['flags'] as List?) ?? const []) if (f is String) f},
      pictures: {
        if (j['pics'] case final Map pics)
          for (final e in pics.entries)
            if (e.key is String && e.value is String) e.key as String: e.value as String,
      },
      made: {for (final m in (j['made'] as List?) ?? const []) if (m is String) m},
      named: j['named'] == true,
      inline: {
        if (j['q'] case final Map q)
          for (final e in q.entries)
            if (e.key case final String id)
              id: ?ExamQuestion.fromJson(e.value),
      },
      marks: {
        for (final e in ((j['marks'] as Map?) ?? const {}).entries)
          if (e.key is String) e.key as String: Mark.values.firstWhere((m) => m.name == e.value, orElse: () => Mark.wrong),
      },
    );
  }
}

/// [count] of [cards] for an exam: a card is more likely the weaker it is and the longer it has been due, so that the exam asks what
/// the student knows least; never the same card twice. [seed] makes the choice repeatable (tests).
List<ReviewCard> pickQuestions(List<ReviewCard> cards, int count, {required DateTime now, int? seed}) {
  final random = math.Random(seed);
  final pool = [...cards];
  double weight(ReviewCard c) {
    var w = 1.0;
    if (c.schedule.weak) w += 2;
    if (c.schedule.isDue(now)) w += 1;
    if (c.schedule.lapses > 0) w += 0.5;
    return w;
  }

  final out = <ReviewCard>[];
  while (out.length < count && pool.isNotEmpty) {
    final total = pool.fold<double>(0, (s, c) => s + weight(c));
    var r = random.nextDouble() * total;
    var i = 0;
    for (; i < pool.length - 1; i++) {
      r -= weight(pool[i]);
      if (r <= 0) break;
    }
    out.add(pool.removeAt(i));
  }
  return out;
}

/// The cards [cards] an exam can draw from: those of the notes [noteIds] and those that are in the decks [decks] (see
/// `CardRepository.groupOf`); the suspended ones are left out.
Future<List<ReviewCard>> examPool(CardRepository cards, {Iterable<String> noteIds = const [], Set<String> decks = const {}}) async {
  final notes = noteIds.toSet();
  final meta = await cards.learning.allCardMeta();
  final hand = await cards.handDecks();
  return [for (final c in await cards.all(suspended: false)) if (notes.contains(c.source) || decks.contains(CardRepository.groupOf(c, meta, hand))) c];
}

/// The decks of the course of the folder [course], as the learning hub has them: the decks given to it, and those of its notes
/// [noteIds] that were given to no other.
Set<String> courseDecks(Map<String, DeckInfo> info, String course, Iterable<String> noteIds) => {
      for (final id in noteIds)
        if (info[id]?.course == null) id,
      for (final MapEntry(:key, :value) in info.entries)
        if (value.course == course) key,
    };

/// One question to put in an exam: a card there is (its [id]; [card] is shown, and used when the card is gone and the exam keeps no
/// copy of it), or one that is yet to be written (no id).
typedef ExamPick = ({String? id, Flashcard card});

/// The deck that questions written for exams go to, one for each course; it is gone again when none of its cards stays.
String _writtenDeckId(String? course) => course == null ? 'mockq' : 'mockq-$course';

Future<void> _ensureWrittenDeck(CardRepository cards, String source, String name, String? course) async {
  if (!source.startsWith(CardRepository.handPrefix)) return;
  final id = source.substring(CardRepository.handPrefix.length);
  if (!id.startsWith('mockq') || await cards.learning.get(id) != null) return;
  await cards.learning.put(LearningRepository.decksGroup, 'deck', {'name': name, 'course': ?course}, id: id);
}

Future<void> _pruneWrittenDecks(CardRepository cards, Iterable<String> sources) async {
  for (final source in sources.toSet()) {
    if (!source.startsWith('${CardRepository.handPrefix}mockq')) continue;
    if ((await cards.cardIdsIn(source)).isEmpty) await cards.learning.remove(source.substring(CardRepository.handPrefix.length));
  }
}

Future<void> _removeCards(CardRepository cards, List<String> ids) async {
  final sources = [for (final c in (await cards.byIds(ids)).values) c.source];
  await cards.removeAll(ids);
  await _pruneWrittenDecks(cards, sources);
}

/// Takes away the cards among [ids] that were made for [exam] and that nothing else holds on to: not marked wrong or half right
/// (those are kept to be learnt), and not a question of another exam.
Future<void> _dropTemporary(CardRepository cards, MockExamRepository exams, MockExam exam, Iterable<String> ids) async {
  final others = {for (final e in await exams.all()) if (e.id != exam.id) ...e.cardIds};
  await _removeCards(cards, [for (final id in ids) if (exam.made.contains(id) && exam.marks[id] != Mark.wrong && exam.marks[id] != Mark.partly && !others.contains(id)) id]);
}

/// Once an exam is marked: the cards made for it that were answered right are taken away, only the mistakes stay as cards.
Future<void> removeRightQuestions(CardRepository cards, MockExam exam) => _removeCards(cards, [for (final id in exam.made) if (exam.marks[id] == Mark.right) id]);

/// Deletes the exam on all devices, with the cards that were only there for it.
Future<void> deleteMockExam(CardRepository cards, MockExamRepository exams, MockExam exam) async {
  await exams.markRemoved(exam.id);
  await _dropTemporary(cards, exams, exam, exam.cardIds);
  // (the pictures the exam alone held on to)
  await cards.prunePictures();
}

/// [question] with the page of its note where it is now ([made]: when the page was written down).
ExamQuestion _onPagesNow(ExamQuestion question, Map<String, PageMoves> moves, DateTime made) {
  final card = question.card;
  final region = RegionCard.of(card);
  final of = moves[region?.note ?? question.source];
  final page = region?.page ?? card.page;
  if (of == null || page == null) return question;
  final now = of.current(page, made.millisecondsSinceEpoch);
  return ExamQuestion(question.source, Flashcard(card.front, card.back, page: now, kind: card.kind, media: region == null || card.media == null ? card.media : ({...card.media!, 'page': now}..removeWhere((k, v) => v == null))));
}

/// Makes an exam of [picks] and saves it. [from], while it is not handed in, is changed in place (its answers to the questions that
/// stay are kept); else a new exam is made, started [now], and [from] and its result stay as they are. A question whose card is gone is
/// made again from the copy the exam keeps, with a new id (the old one stays deleted on every device). [writtenDeck] names the deck
/// that new questions go to. [redraw] draws the page of a picture question again when the picture is not here any more. Null: no
/// question is left.
Future<MockExam?> composeExam(
  CardRepository cards,
  MockExamRepository exams, {
  MockExam? from,
  required List<ExamPick> picks,
  required String title,
  required int minutes,
  String? courseId,
  required String writtenDeck,
  required DateTime now,
  Future<Flashcard?> Function(RegionCard region)? redraw,
}) async {
  final inPlace = from != null && !from.finished;
  final course = from == null ? courseId : from.courseId;
  final have = await cards.byIds([for (final p in picks) ?p.id]);
  final ids = <String>[];
  final made = <String>{};
  final inline = <String, ExamQuestion>{};
  for (final pick in picks) {
    final id = pick.id;
    final card = id == null ? null : have[id];
    if (card != null) {
      if (ids.contains(card.id)) continue;
      ids.add(card.id);
      // (a card of an exam that was marked is a mistake that is being learnt: it is no longer one to take away)
      if (inPlace && from.made.contains(card.id)) made.add(card.id);
      if (from?.inline.containsKey(card.id) ?? false) inline[card.id] = ExamQuestion(card.source, card.card);
      continue;
    }
    var question = id == null ? ExamQuestion('${CardRepository.handPrefix}${_writtenDeckId(course)}', pick.card) : from?.inline[id];
    // (the copy the exam keeps names pages as they were when it was made)
    if (question != null && from?.startedAt != null && id != null) question = _onPagesNow(question, await PageMoveStore(cards.database).all(), from!.startedAt!);
    if (question == null) continue;
    final region = RegionCard.of(question.card);
    if (region != null && await cards.picture(region.picture) == null) {
      final drawn = await redraw?.call(region);
      if (drawn == null) continue;
      question = ExamQuestion(question.source, drawn);
    }
    await _ensureWrittenDeck(cards, question.source, writtenDeck, course);
    final fresh = (await cards.insertNew(question.source, [question.card], now: now)).single;
    ids.add(fresh);
    made.add(fresh);
    inline[fresh] = question;
  }
  if (ids.isEmpty) return null;
  final MockExam exam;
  if (inPlace) {
    exam = from.copyWith(
      minutes: minutes,
      cardIds: ids,
      made: made,
      inline: inline,
      answers: {for (final e in from.answers.entries) if (ids.contains(e.key)) e.key: e.value},
      flagged: {for (final f in from.flagged) if (ids.contains(f)) f},
      pictures: {for (final e in from.pictures.entries) if (ids.contains(e.key)) e.key: e.value},
    );
  } else {
    exam = MockExam(id: LearningRepository.newId(), courseId: course, title: title, named: from?.named ?? false, minutes: minutes, cardIds: ids, made: made, inline: inline, startedAt: now);
  }
  await exams.save(exam);
  if (inPlace) await _dropTemporary(cards, exams, from, [for (final id in from.cardIds) if (!ids.contains(id)) id]);
  return exam;
}

/// The questions of [exam] as they can be asked again: its cards (the suspended ones left out), and for a card that is gone the copy
/// the exam keeps.
Future<List<ExamPick>> examPicks(CardRepository cards, MockExam exam) async {
  final have = await cards.byIds(exam.cardIds);
  final meta = await cards.learning.allCardMeta();
  return [
    for (final id in exam.cardIds)
      if (!(meta[id]?.suspended ?? false))
        if (have[id]?.card ?? exam.inline[id]?.card case final card?) (id: id, card: card),
  ];
}

/// Keeps [mine], cards written for an exam, with the note [note]: [ids] are the questions, [made] the cards that are new (and go again with
/// the exam).
Future<({List<String> ids, Set<String> made})> keepExamCards(CardRepository cards, String note, List<Flashcard> mine) async {
  final before = {for (final c in await cards.all(source: note)) c.id};
  await cards.addAll(note, mine);
  final ids = <String>[];
  final made = <String>{};
  for (final c in mine) {
    final id = CardRepository.idOf(note, c.identity);
    if (!ids.contains(id)) ids.add(id);
    if (!before.contains(id)) made.add(id);
  }
  return (ids: ids, made: made);
}

/// Saves a new exam of the cards [ids], of which [made] were written for it. What was made for it is kept in it too: a retake makes it
/// again after the right ones were taken away. Without [startedAt] the clock runs from when it is first opened.
Future<MockExam> saveMockExam(CardRepository cards, MockExamRepository exams,
    {String? courseId, required String title, required int minutes, required List<String> ids, required Set<String> made, DateTime? startedAt, bool named = false}) async {
  final inline = {for (final c in (await cards.byIds(made)).values) c.id: ExamQuestion(c.source, c.card)};
  final exam = MockExam(id: LearningRepository.newId(), courseId: courseId, title: title, minutes: minutes, cardIds: ids, made: made, inline: inline, startedAt: startedAt, named: named);
  await exams.save(exam);
  return exam;
}

/// The saves of one open exam, one after the other. Each says what was edited since the last one that was written (a sync may have
/// brought answers of another device meanwhile, which stay), so what a failed save did not keep is written by the next.
class MockExamSaves {
  final MockExamRepository exams;
  MockExam _written;
  Future<void>? _last;

  MockExamSaves(this.exams, this._written);

  Future<void> save(MockExam e) {
    Future<void> write() async {
      await exams.save(e, since: _written);
      _written = e;
    }

    final done = _last?.then((_) => write()) ?? write();
    _last = done.then((_) {}, onError: (_) {}); // (who asked is told; the next save runs all the same)
    return done;
  }
}

/// The mock exams, kept in the settings.
class MockExamRepository {
  static const keyPrefix = 'mock_exam:';
  final SettingsRepository settings;

  MockExamRepository(this.settings);

  /// Keeps [e]. [since], when given, is the exam as whoever saves it last had it: what changed elsewhere meanwhile then stays.
  Future<void> save(MockExam e, {MockExam? since}) => settings.set('$keyPrefix${e.id}', jsonEncode(e.toJson()), since: since == null ? null : jsonEncode(since.toJson()));

  /// Leaves a line that says the exam is gone, so that the other devices learn of it (older versions read it as no exam).
  Future<void> markRemoved(String id) => settings.set('$keyPrefix$id', jsonEncode({'id': id, 'removed': true}));

  Future<MockExam?> load(String id) async {
    final raw = await settings.get('$keyPrefix$id');
    if (raw == null) return null;
    try {
      return MockExam.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  /// All of them, the latest first; those of [courseId] when given.
  Future<List<MockExam>> all({String? courseId}) async {
    final rows = await settings.under(keyPrefix);
    final out = <MockExam>[];
    for (final v in rows.values) {
      try {
        final e = MockExam.fromJson(jsonDecode(v.value));
        if (e != null && (courseId == null || e.courseId == courseId)) out.add(e);
      } on FormatException {
        // (a broken line is left out)
      }
    }
    return out..sort((a, b) => (b.startedAt ?? DateTime(0)).compareTo(a.startedAt ?? DateTime(0)));
  }
}
