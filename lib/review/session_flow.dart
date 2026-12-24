/// The steps of a guided session: a routine, the parts the session is about and what there is to do for each step make the list that is
/// gone through. The scheduler decides which parts and how long; the routine decides how they are worked through. Pure: nothing is read
/// here (see [FlowFacts]).
library;

import 'dart:math' as math;

import '../l10n/language.dart';
import 'routine.dart';
import 'study_material.dart';
import 'study_schedule.dart';

/// A part of the material as a session is about it: [from] to [to] (shares of the unit), and whether it is to be read (a part that is
/// only practised has no pages to go through).
class GuidedPart {
  final StudyUnit unit;
  final double from, to;
  final bool read;

  const GuidedPart(this.unit, {this.from = 0, this.to = 1, this.read = true});

  String get id => unit.id;
}

/// The parts of a planned session: those it learns or goes over (in their order), then those it only practises (mistakes, quiz). A unit
/// that several items are about is one part, over all their shares. Items of units that are not in the plan any more give none.
List<GuidedPart> partsOfSession(List<SessionItem> items, StudyUnit? Function(String id) unitOf) {
  final read = <String, (double, double)>{}, practised = <String>{};
  for (final i in items) {
    final id = i.unitId;
    if (id == null || unitOf(id) == null) continue;
    if (i.kind == WorkKind.learn || i.kind == WorkKind.review) {
      final was = read[id];
      read[id] = was == null ? (i.from, i.to) : (math.min(was.$1, i.from), math.max(was.$2, i.to));
    } else if (i.kind == WorkKind.quiz || i.kind == WorkKind.mistakes) {
      practised.add(id);
    }
  }
  return [
    for (final e in read.entries) GuidedPart(unitOf(e.key)!, from: e.value.$1, to: e.value.$2),
    for (final id in practised)
      if (!read.containsKey(id)) GuidedPart(unitOf(id)!, read: false),
  ];
}

/// The pages (zero-based, inclusive) of the share [from] to [to] of [u], at least one (null: it has no pages).
(int, int)? pagesOfShare(StudyUnit u, double from, double to) {
  if (!u.hasPages) return null;
  final first = u.fromPage! + (from * u.pageCount).round().clamp(0, u.pageCount - 1);
  final last = u.fromPage! + (to * u.pageCount).round().clamp(1, u.pageCount) - 1;
  return (first, math.max(first, last));
}

/// What there is to do for the steps (read before the steps are made).
class FlowFacts {
  /// Flashcards due: all of the session's, and those of its parts.
  final int dueCards, partCards;

  /// The units (ids) that have lines to do again, something to warm up with, and something to be quizzed on.
  final Set<String> mistakes, warmup, quiz;

  const FlowFacts({this.dueCards = 0, this.partCards = 0, this.mistakes = const {}, this.warmup = const {}, this.quiz = const {}});
}

/// One step as it is gone through.
class FlowStep {
  /// Tells the step apart from the others of the session, and is the same after switching to another routine that has such a step.
  final String id;

  /// What the routine says of it (null: the list of what no step is for, "Also planned").
  final RoutineStep? step;

  /// The parts it is about.
  final List<GuidedPart> parts;

  /// The items of the session (by their place) of "Also planned".
  final List<int> items;

  const FlowStep(this.id, this.step, {this.parts = const [], this.items = const []});

  StepKind? get kind => step?.kind;

  @override
  String toString() => id;
}

/// The name of a step (null: what no step is for).
String stepName(StepKind? kind) => switch (kind) {
      StepKind.overview => tr('Overview'),
      StepKind.warmup => tr('Warm-up'),
      StepKind.slides => tr('Slides'),
      StepKind.coach => tr('Coach'),
      StepKind.cards => tr('Flashcards'),
      StepKind.quiz => tr('Quiz'),
      StepKind.mistakes => tr('Mistakes'),
      StepKind.own => tr('Your own step'),
      null => tr('Also planned'),
    };

/// The parts [s] has something to do for.
List<GuidedPart> _partsFor(RoutineStep s, List<GuidedPart> parts, FlowFacts facts) => switch (s.kind) {
      StepKind.overview => parts,
      StepKind.warmup => [for (final p in parts) if (facts.warmup.contains(p.id)) p],
      StepKind.slides || StepKind.coach => [for (final p in parts) if (p.read && !p.unit.manual) p],
      StepKind.quiz => [for (final p in parts) if (facts.quiz.contains(p.id)) p],
      StepKind.mistakes => [for (final p in parts) if (facts.mistakes.contains(p.id)) p],
      StepKind.cards || StepKind.own => const [],
    };

bool _hasWork(RoutineStep s, List<GuidedPart> mine, FlowFacts facts) => switch (s.kind) {
      StepKind.cards => (s.todayOnly ? facts.partCards : facts.dueCards) > 0,
      StepKind.own => true,
      _ => mine.isNotEmpty,
    };

const _perPart = {StepKind.overview, StepKind.warmup, StepKind.slides, StepKind.coach};

/// The steps to go through: those of [routine] that have something to do (and those in [keep]: already gone through, or in front, so
/// that they do not go away under the person), then "Also planned" for the items of the session no step is for. With [Routine.byPart],
/// the overview, warm-up and slides come one part after the other, where the first of them stands in the routine.
List<FlowStep> sessionFlow(Routine routine, {required List<GuidedPart> parts, List<SessionItem> items = const [], FlowFacts facts = const FlowFacts(), Set<String> keep = const {}}) {
  final seen = <String, int>{};
  String idOf(RoutineStep s, [GuidedPart? part]) {
    final base = part == null ? s.kind.name : '${s.kind.name}:${part.id}';
    final n = seen.update(base, (v) => v + 1, ifAbsent: () => 0);
    return n == 0 ? base : '$base#$n';
  }

  final out = <FlowStep>[];
  void add(RoutineStep s, List<GuidedPart> of, [GuidedPart? part]) {
    final mine = _partsFor(s, of, facts);
    final id = idOf(s, part);
    if (_hasWork(s, mine, facts) || keep.contains(id) && (mine.isNotEmpty || s.kind == StepKind.cards)) out.add(FlowStep(id, s, parts: mine));
  }

  final grouped = routine.byPart ? [for (final s in routine.steps) if (_perPart.contains(s.kind)) s] : const <RoutineStep>[];
  var placed = false;
  for (final s in routine.steps) {
    if (!routine.byPart || !_perPart.contains(s.kind)) {
      add(s, parts);
    } else if (!placed) {
      placed = true;
      // (the counts of repeats are per part, so the base of each id has the part in it)
      for (final p in parts) {
        for (final g in grouped) {
          add(g, [p], p);
        }
      }
    }
  }
  final left = unplacedItems(items, out, routine, facts);
  if (left.isNotEmpty) out.add(FlowStep('also', null, items: left));
  return out;
}

bool _covers(FlowStep f, StepKind kind, String? unitId) => f.kind == kind && f.parts.any((p) => p.id == unitId);

/// Whether a step of [flow] is where [item] is done.
bool _hasStepFor(SessionItem item, List<FlowStep> flow) => switch (item.kind) {
      WorkKind.learn || WorkKind.review => flow.any((f) => _covers(f, StepKind.slides, item.unitId) || _covers(f, StepKind.coach, item.unitId)),
      WorkKind.cards => flow.any((f) => f.kind == StepKind.cards),
      WorkKind.mistakes => flow.any((f) => _covers(f, StepKind.mistakes, item.unitId)),
      WorkKind.quiz => flow.any((f) => _covers(f, StepKind.quiz, item.unitId)),
      WorkKind.lastLook || WorkKind.note => false,
    };

/// Whether [item] is work the routine has a step for but there is nothing of it left (no cards due, no mistakes).
bool _nothingToDo(SessionItem item, Routine routine, FlowFacts facts) => switch (item.kind) {
      WorkKind.cards => routine.steps.any((s) => s.kind == StepKind.cards && (s.todayOnly ? facts.partCards : facts.dueCards) == 0),
      WorkKind.mistakes => !facts.mistakes.contains(item.unitId) && routine.steps.any((s) => s.kind == StepKind.mistakes),
      _ => false,
    };

/// The items of the session (by place) that no step of [flow] is for, and that are not done by there being nothing to do.
List<int> unplacedItems(List<SessionItem> items, List<FlowStep> flow, Routine routine, FlowFacts facts) =>
    [for (final (i, item) in items.indexed) if (!_hasStepFor(item, flow) && !_nothingToDo(item, routine, facts)) i];

/// The items of the session that count as done once the steps [gone] were gone through (not skipped). Reading is done with its slides,
/// cards with a flashcard step, mistakes and quizzes with the step that covers their part; where there was nothing left to do, they count
/// once anything was gone through. What no step is for is ticked by the person.
Set<int> doneItems(List<SessionItem> items, List<FlowStep> flow, Set<String> gone, Routine routine, FlowFacts facts) {
  if (gone.isEmpty) return const {};
  final went = [for (final f in flow) if (gone.contains(f.id)) f];
  return {
    for (final (i, item) in items.indexed)
      if (_hasStepFor(item, went) || !_hasStepFor(item, flow) && _nothingToDo(item, routine, facts)) i,
  };
}
