import 'package:flutter/widgets.dart';

import '../ai/flashcards.dart';
import '../algebra/mistake_card.dart';
import '../data/card_repository.dart';
import '../graph/study.dart';
import 'mastery.dart';
import 'mastery_repository.dart';
import 'step_questions.dart';
import 'study_material.dart';

/// A fact of a knowledge graph, with the note and the page (zero-based) it is from.
typedef FactSpot = ({String noteId, int? page, StudyFact fact});

/// The facts a session's quiz is made of (the knowledge graphs of the facts kind), and the quiz itself. The plan only places a quiz where a
/// part has enough facts and a model can write the questions ([canQuiz]); the questions are made when the quiz is opened.
/// A [StudyFactSource] that also gives what the questions of a guided session's warm-up and quiz are made and kept with (one that does not
/// has its quiz opened by [StudyFactSource.quiz] as before).
abstract interface class StudyQuestions {
  QuestionSource? get questions;
}

abstract class StudyFactSource {
  /// Whether a quiz can be made (it needs an AI model that is set up; it may still have to be loaded when the quiz is opened).
  bool get canQuiz;

  /// The facts of every kept graph that has them, with where each is from.
  Future<List<FactSpot>> facts();

  /// Whether the quiz of [key] was made before and can be opened again.
  Future<bool> kept(String key);

  /// Opens the quiz on [facts] (called [title]); with a [key] the one made for it before, and one made now is kept for it.
  Future<void> quiz(BuildContext context, String title, List<StudyFact> facts, {CardRepository? cards, MasteryRepository? mastery, String? key});
}

/// What a quiz of the step [from]..[to] of the part [unitId] of the plan [planId] is kept for.
String quizKeyOf(String planId, String unitId, [double from = 0, double to = 1]) => 'plan:$planId:$unitId:${from.toStringAsFixed(4)}:${to.toStringAsFixed(4)}';

/// A part needs at least this many facts for a quiz.
const quizFacts = 3;

/// A quiz of a plan asks about this many facts at a time: a part with more is quizzed in steps (at most [quizStepsMax]).
const quizStepFacts = 5, quizStepsMax = 4;

/// How many steps a quiz of [facts] facts is cut into (0: too few for a quiz).
int quizSteps(int facts) => facts < quizFacts ? 0 : (facts / quizStepFacts).ceil().clamp(1, quizStepsMax);

/// The facts of a step [from]..[to] (shares of the whole, see `SessionItem`) of a quiz on [facts]: those of facts known to be weak
/// first ([weakestFirst] order) are the first ones; a whole quiz (0..1) is all of them.
List<StudyFact> quizStep(List<StudyFact> facts, double from, double to) {
  if (from <= 1e-6 && to >= 1 - 1e-6) return facts;
  final a = (from * facts.length).round().clamp(0, facts.length), b = (to * facts.length).round().clamp(a, facts.length);
  return facts.sublist(a, b);
}

/// The flashcards of [u] made as questions and answers (not maths mistakes), as facts a quiz can be made of when the part has no summary
/// and no facts in a knowledge graph.
List<StudyFact> cardFactsIn(StudyUnit u, Iterable<ReviewCard> cards) => [
      for (final c in cards)
        if (!isMistakeCard(c.card.front) && RegionCard.of(c.card) == null && inUnit(u, c.source, c.card.page)) StudyFact(c.card.faces.$1, c.card.faces.$2, noteId: c.source, page: c.card.page),
    ];

/// A mistake card counts as known once it is not asked again for this many days.
const _mistakeKnownDays = 21;

/// Whether [page] of the note [noteId] is in [u] (a part without pages is the whole of its note's written document: a page is not in it).
bool inUnit(StudyUnit u, String noteId, int? page) =>
    noteId == u.noteId && (u.hasPages ? page != null && page >= u.fromPage! && page <= u.toPage! : page == null);

/// The mistake cards of [u] that are worth doing again (the lines of maths found wrong that were kept, not known well yet), in page order.
List<ReviewCard> mistakesIn(StudyUnit u, Iterable<ReviewCard> cards) => [
      for (final c in cards)
        if (isMistakeCard(c.card.front) && c.schedule.interval < _mistakeKnownDays && inUnit(u, c.source, c.card.page)) c,
    ]..sort((a, b) => (a.card.page ?? 0).compareTo(b.card.page ?? 0));

/// The facts of [u] with their places (from the facts of the graphs, each once).
List<FactSpot> spotsIn(StudyUnit u, Iterable<FactSpot> facts) {
  final seen = <String>{};
  return [
    for (final f in facts)
      if (inUnit(u, f.noteId, f.page) && seen.add(f.fact.line)) f,
  ];
}

/// The facts of [u] (from the facts of the graphs, each once).
List<StudyFact> factsIn(StudyUnit u, Iterable<FactSpot> facts) => [for (final f in spotsIn(u, facts)) f.fact];

/// The facts of [spots] with the weakest first: those whose place has evidence, by recall at [now] from the lowest, then those with none
/// (they keep their order).
List<StudyFact> weakestFirst(List<FactSpot> spots, MasteryIndex index, DateTime now) {
  final known = <(int, StudyFact, double)>[], unknown = <StudyFact>[];
  for (final (i, s) in spots.indexed) {
    final r = index.recallAt([Place(s.noteId, s.page)], now).recall;
    if (r == null) {
      unknown.add(s.fact);
    } else {
      known.add((i, s.fact, r));
    }
  }
  // (a stable order: equal recall keeps the order of the facts)
  known.sort((a, b) {
    final c = a.$3.compareTo(b.$3);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final k in known) k.$2, ...unknown];
}
