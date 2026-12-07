import 'dart:convert';
import 'dart:math' as math;

import '../data/card_repository.dart';
import '../data/settings_repository.dart';
import 'mastery.dart';

/// How a question was marked after the exam.
enum Mark {
  wrong(0),
  partly(0.5),
  right(1);

  /// The share of the question's points it earned.
  final double share;
  const Mark(this.share);
}

/// A practice exam made of the cards of a course: [cardIds] are the questions, asked with no answer showing and a clock running; after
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

  /// The cards that were made for this exam (the pages of a past paper, questions the assistant wrote): the ones answered right are
  /// taken away again when it is marked, so that only the mistakes stay as cards.
  final Set<String> made;

  const MockExam({
    required this.id,
    this.courseId,
    required this.title,
    required this.minutes,
    required this.cardIds,
    this.startedAt,
    this.finishedAt,
    this.answers = const {},
    this.flagged = const {},
    this.marks = const {},
    this.made = const {},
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

  MockExam copyWith({DateTime? startedAt, DateTime? finishedAt, Map<String, String>? answers, Set<String>? flagged, Map<String, Mark>? marks}) => MockExam(
        id: id,
        courseId: courseId,
        title: title,
        minutes: minutes,
        cardIds: cardIds,
        startedAt: startedAt ?? this.startedAt,
        finishedAt: finishedAt ?? this.finishedAt,
        answers: answers ?? this.answers,
        flagged: flagged ?? this.flagged,
        marks: marks ?? this.marks,
        made: made,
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
        if (flagged.isNotEmpty) 'flags': flagged.toList(),
        if (marks.isNotEmpty) 'marks': {for (final e in marks.entries) e.key: e.value.name},
        if (made.isNotEmpty) 'made': made.toList(),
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
      made: {for (final m in (j['made'] as List?) ?? const []) if (m is String) m},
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

/// The notes (by [sourceOf], a question's note) a practice exam went badly on: those where less than [weakRecall] of the points were earned.
Set<String> weakSources(MockExam exam, Map<String, String> sourceOf) {
  final earned = <String, double>{}, asked = <String, int>{};
  for (final id in exam.cardIds) {
    final source = sourceOf[id], mark = exam.marks[id];
    if (source == null || mark == null) continue;
    earned[source] = (earned[source] ?? 0) + mark.share;
    asked[source] = (asked[source] ?? 0) + 1;
  }
  return {for (final e in asked.entries) if (earned[e.key]! / e.value < weakRecall) e.key};
}

/// The mock exams, kept in the settings.
class MockExamRepository {
  static const keyPrefix = 'mock_exam:';
  final SettingsRepository settings;

  MockExamRepository(this.settings);

  Future<void> save(MockExam e) => settings.set('$keyPrefix${e.id}', jsonEncode(e.toJson()));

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
    final rows = await settings.allWhere((k) => k.startsWith(keyPrefix));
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
