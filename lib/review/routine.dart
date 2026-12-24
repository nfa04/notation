/// Routines: how a study session is gone through, as the person set it up. The plan says which parts and how long; the routine says in
/// which steps. They are kept in `learning_items` (group [LearningRepository.routinesGroup]), so they sync and are backed up.
library;

import '../data/learning_repository.dart';
import '../l10n/language.dart';

/// What a step of a routine does.
enum StepKind {
  /// The parts of the session and their summaries.
  overview,

  /// A few quick questions before the reading.
  warmup,

  /// The pages of the parts.
  slides,

  /// Walk through the pages with the AI coach.
  coach,

  /// The flashcards that are due.
  cards,

  /// Questions on the parts.
  quiz,

  /// The lines of maths that were found wrong.
  mistakes,

  /// A text of the person's own.
  own,
}

/// What a warm-up asks about.
enum WarmupFrom { today, earlier, both }

const warmupCount = 3, quizCount = 8, maxQuestions = 30, maxSteps = 20;

class RoutineStep {
  final StepKind kind;

  /// How many questions ([StepKind.warmup], [StepKind.quiz]).
  final int count;

  /// What a warm-up asks about.
  final WarmupFrom from;

  /// The cards of the session's parts only, not all that are due ([StepKind.cards]).
  final bool todayOnly;

  /// The warm-up questions are asked again in the quiz ([StepKind.quiz]).
  final bool again;

  /// What a step of the person's own says, and how long it is meant to take.
  final String text;
  final int minutes;

  RoutineStep(this.kind, {int? count, this.from = WarmupFrom.today, this.todayOnly = false, this.again = true, this.text = '', this.minutes = 5})
      : count = (count ?? (kind == StepKind.warmup ? warmupCount : quizCount)).clamp(1, maxQuestions);

  RoutineStep copyWith({int? count, WarmupFrom? from, bool? todayOnly, bool? again, String? text, int? minutes}) => RoutineStep(kind,
      count: count ?? this.count, from: from ?? this.from, todayOnly: todayOnly ?? this.todayOnly, again: again ?? this.again, text: text ?? this.text, minutes: minutes ?? this.minutes);

  bool get asks => kind == StepKind.warmup || kind == StepKind.quiz;

  Map<String, Object?> toJson() => {
        'k': kind.name,
        if (asks) 'n': count,
        if (kind == StepKind.warmup) 'from': from.name,
        if (kind == StepKind.cards && todayOnly) 'today': true,
        if (kind == StepKind.quiz) 'again': again,
        if (kind == StepKind.own) 'text': text,
        if (kind == StepKind.own) 'min': minutes,
      };

  /// Null: a step of a kind this version does not know, or not a step.
  static RoutineStep? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = StepKind.values.where((k) => k.name == j['k']).firstOrNull;
    if (kind == null) return null;
    final n = j['n'], min = j['min'], text = j['text'];
    return RoutineStep(kind,
        count: n is int ? n : null,
        from: WarmupFrom.values.where((f) => f.name == j['from']).firstOrNull ?? WarmupFrom.today,
        todayOnly: j['today'] == true,
        again: j['again'] != false,
        text: text is String ? text : '',
        minutes: min is int ? min.clamp(1, 240) : 5);
  }

  @override
  bool operator ==(Object other) =>
      other is RoutineStep && other.kind == kind && other.count == count && other.from == from && other.todayOnly == todayOnly && other.again == again && other.text == text && other.minutes == minutes;

  @override
  int get hashCode => Object.hash(kind, count, from, todayOnly, again, text, minutes);
}

class Routine {
  final String id;

  /// Empty: a built-in routine that was not renamed (see [title]).
  final String name;
  final List<RoutineStep> steps;

  /// One part after the other (overview, questions and pages of a part, then of the next), not all parts in each step.
  final bool byPart;

  const Routine({required this.id, this.name = '', required this.steps, this.byPart = false});

  static const guided = 'routine:guided', quick = 'routine:quick', drill = 'routine:drill', coached = 'routine:coached';

  bool get builtIn => builtInOf(id) != null;

  String get title {
    if (name.isNotEmpty) return name;
    return switch (id) {
      guided => tr('Guided'),
      quick => tr('Quick review'),
      drill => tr('Exam drill'),
      coached => tr('Coach & recall'),
      _ => tr('Routine'),
    };
  }

  Routine copyWith({String? id, String? name, List<RoutineStep>? steps, bool? byPart}) =>
      Routine(id: id ?? this.id, name: name ?? this.name, steps: steps ?? this.steps, byPart: byPart ?? this.byPart);

  /// The routines there are before any is made or changed, the one used by default first.
  static List<Routine> get builtIns => [
        Routine(id: guided, steps: [RoutineStep(StepKind.slides), RoutineStep(StepKind.overview), RoutineStep(StepKind.cards), RoutineStep(StepKind.quiz)]),
        Routine(id: quick, steps: [RoutineStep(StepKind.cards), RoutineStep(StepKind.mistakes), RoutineStep(StepKind.quiz, count: 5)]),
        Routine(id: drill, steps: [RoutineStep(StepKind.quiz, count: 15), RoutineStep(StepKind.mistakes), RoutineStep(StepKind.cards)]),
        Routine(id: coached, steps: [RoutineStep(StepKind.coach), RoutineStep(StepKind.cards), RoutineStep(StepKind.quiz)]),
      ];

  static Routine? builtInOf(String id) => builtIns.where((r) => r.id == id).firstOrNull;

  Map<String, Object?> toData() => {'name': name, 'byPart': byPart, 'steps': [for (final s in steps) s.toJson()]};

  static Routine fromData(String id, Map<String, Object?> data) {
    final name = data['name'], steps = data['steps'];
    return Routine(
      id: id,
      name: name is String ? name : '',
      byPart: data['byPart'] == true,
      steps: [if (steps is List) for (final s in steps.take(maxSteps)) ?RoutineStep.fromJson(s)],
    );
  }
}

/// The saved routines: the built-in ones (as changed, where they were) and the person's own.
class RoutineRepository {
  final LearningRepository store;

  RoutineRepository(this.store);

  static const _group = LearningRepository.routinesGroup;
  static const _defaultRow = 'routine-default';

  /// Says that a routine or the default changed.
  Stream<void> get changes => store.changes.where((g) => g.contains(_group)).map((_) {});

  /// The built-in routines first, then the others by name.
  Future<List<Routine>> all() async {
    final rows = {for (final r in await store.list(_group, kind: 'routine')) r.id: r};
    final own = [
      for (final r in rows.values)
        if (Routine.builtInOf(r.id) == null) Routine.fromData(r.id, r.data),
    ]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return [
      for (final b in Routine.builtIns) rows[b.id] == null ? b : Routine.fromData(b.id, rows[b.id]!.data),
      ...own,
    ];
  }

  Future<String> defaultId() async {
    final id = (await store.get(_defaultRow))?.data['id'];
    return id is String ? id : Routine.guided;
  }

  Future<void> setDefault(String id) => store.put(_group, 'choice', {'id': id}, id: _defaultRow);

  /// The routine [id], or the default one when there is none such (any more), or the first built-in one.
  Future<Routine> resolve([String? id]) async {
    final routines = await all();
    Routine? find(String id) => routines.where((r) => r.id == id).firstOrNull;
    return (id == null ? null : find(id)) ?? find(await defaultId()) ?? routines.first;
  }

  Future<void> save(Routine r) => store.put(_group, 'routine', r.toData(), id: r.id);

  /// A new routine of the person's own, saved, as a copy of [from].
  Future<Routine> create(String name, {required Routine from}) async {
    final r = from.copyWith(id: 'routine:${LearningRepository.newId()}', name: name);
    await save(r);
    return r;
  }

  /// Removes a routine of the person's own; a built-in one goes back to how it was.
  Future<void> delete(String id) => store.remove(id);
}
