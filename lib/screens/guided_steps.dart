/// The steps of a guided session that ask questions (warm-up and quiz): each is built by a [GuidedStepBuilder], so that how the
/// questions are made can change without the session screen knowing.
library;

import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import '../data/card_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/routine.dart';
import '../review/session_flow.dart';
import '../review/study_generate.dart';
import '../review/study_material.dart';
import '../review/study_planner.dart';
import '../review/study_schedule.dart';

/// What a step is built for.
class GuidedStepRequest {
  final StudyPlanner planner;
  final CardRepository? cards;

  /// The step of the routine (its count, what it asks about, whether the warm-up is asked again).
  final RoutineStep step;

  /// The parts it is about: all of the session's when [GuidedStepBuilder.unitsWith] is asked, those of the step when it is built.
  final List<GuidedPart> parts;

  /// What the session holds (empty without a plan): a quiz item says which step of a part's quiz it is.
  final List<SessionItem> items;
  final UnitMaterial? Function(String unitId) material;

  /// What a quiz of the share [from] to [to] of a part is kept for.
  final String Function(StudyUnit unit, double from, double to) quizKey;

  /// Starts the clock of the session.
  final Future<void> Function() begin;

  /// All parts of the session (for sharing the questions of a step between them), and the parts of the plan that are not in it (what
  /// "earlier" material is).
  final List<GuidedPart> sessionParts;
  final List<StudyUnit> earlier;

  /// Says that the questions of the step were gone through (the step then counts as done, also when it is left with Skip).
  final VoidCallback? asked;
  final DateTime Function()? clock;

  const GuidedStepRequest(
      {required this.planner,
      required this.step,
      required this.parts,
      required this.material,
      required this.quizKey,
      required this.begin,
      this.cards,
      this.items = const [],
      this.sessionParts = const [],
      this.earlier = const [],
      this.asked,
      this.clock});

  DateTime now() => (clock ?? DateTime.now)();

  /// The shares of [part] a quiz is made of: those of the session's quiz items of it, else the whole part.
  List<(double, double)> quizzesOf(GuidedPart part) {
    final mine = [for (final i in items) if (i.kind == WorkKind.quiz && i.unitId == part.id) (i.from, i.to)];
    return mine.isEmpty ? const [(0.0, 1.0)] : mine;
  }
}

abstract class GuidedStepBuilder {
  const GuidedStepBuilder();

  /// The units there is something for (or can be made for): the others are left out, a step with none is passed over.
  Future<Set<String>> unitsWith(GuidedStepRequest request);

  /// Called when the session is read, once for each such step of the routine (and again when the routine changes): the questions can be
  /// made in the background from here, so that they are there when the step comes.
  void prepare(GuidedStepRequest request) {}

  Widget build(BuildContext context, GuidedStepRequest request);

  /// The session was left.
  void dispose() {}
}

/// The builders of the steps that ask. Without a [warmup] the warm-up is passed over.
class GuidedSteps {
  final GuidedStepBuilder? warmup, quiz;

  const GuidedSteps({this.warmup, this.quiz = const SavedQuizStep()});

  GuidedStepBuilder? of(StepKind kind) => kind == StepKind.warmup ? warmup : (kind == StepKind.quiz ? quiz : null);

  void dispose() {
    warmup?.dispose();
    quiz?.dispose();
  }
}

/// The quiz of each part as the list of a session opens it: the one kept for it, or one made of its facts, summary or flashcards.
class SavedQuizStep extends GuidedStepBuilder {
  const SavedQuizStep();

  @override
  Future<Set<String>> unitsWith(GuidedStepRequest r) async {
    final source = r.planner.facts;
    if (source == null) return const {};
    final out = <String>{};
    for (final p in r.parts) {
      if (p.unit.manual) continue;
      for (final (from, to) in r.quizzesOf(p)) {
        if (await source.kept(r.quizKey(p.unit, from, to)) || (await r.planner.factsOf(p.unit, material: r.material(p.id), from: from, to: to)).isNotEmpty) {
          out.add(p.id);
          break;
        }
      }
    }
    return out;
  }

  Future<void> _open(BuildContext context, GuidedStepRequest r, GuidedPart p, double from, double to, String title) async {
    await r.begin();
    final source = r.planner.facts!;
    final key = r.quizKey(p.unit, from, to);
    // (a quiz made for this step before is taken again, also when none could be made now)
    final kept = await source.kept(key);
    final facts = kept ? null : await r.planner.factsOf(p.unit, material: r.material(p.id), from: from, to: to);
    if (!context.mounted) return;
    if (facts != null && facts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('There is nothing to make a quiz of now: it needs a summary of this part, its flashcards or its facts in a knowledge graph, and an AI model.')));
      return;
    }
    await source.quiz(context, title, facts ?? const [], cards: r.cards, key: key);
  }

  @override
  Widget build(BuildContext context, GuidedStepRequest r) => ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          for (final p in r.parts)
            for (final (i, (from, to)) in r.quizzesOf(p).indexed)
              Builder(builder: (context) {
                final title = itemText(SessionItem(WorkKind.quiz, unitId: p.id, from: from, to: to, minutes: 0), p.unit);
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text.verbatim(title),
                  trailing: IconButton.filledTonal(
                    key: ValueKey('guided-quiz-${p.id}${i == 0 ? '' : '-$i'}'),
                    tooltip: tr('Start the quiz'),
                    icon: const Icon(Symbols.quiz),
                    onPressed: () => _open(context, r, p, from, to, title),
                  ),
                );
              }),
        ],
      );
}
