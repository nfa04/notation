import 'package:flutter/material.dart' hide Text;

import '../data/card_repository.dart';
import '../graph/study.dart' show StudyFact;
import '../l10n/text.dart';
import '../review/mastery.dart';
import '../review/study_planner.dart';
import '../review/study_material.dart';
import '../review/study_practice.dart';
import 'review_view.dart';

/// Practises one part of a plan: goes through the cards that are due at its places (those of its pages, as [index] knows them). It never
/// starts a quiz (that is the Quiz button); with no card due it says so.
Future<void> practiseUnit(BuildContext context, {required StudyPlanner planner, required StudyPlanEntry plan, required StudyUnit unit, required MasteryIndex index, CardRepository? cards, DateTime Function()? clock}) async {
  final now = (clock ?? DateTime.now)();
  final ids = cards == null ? const <String>{} : index.dueCardIds(MasteryIndex.placesOfUnit(unit), now);
  if (ids.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No flashcard is due in this part. Use Quiz to test yourself on it.')));
    return;
  }
  await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: cards!, cardIds: ids, clock: clock)));
}

/// Runs the quiz of one part at once (no cards first): the one kept for it, or one made now from its summary, cards and graph facts.
Future<void> quizUnit(BuildContext context, {required StudyPlanner planner, required StudyPlanEntry plan, required StudyUnit unit, CardRepository? cards}) async {
  final key = quizKeyOf(plan.id, unit.id);
  final kept = await planner.facts?.kept(key) ?? false;
  if (!context.mounted) return;
  final facts = kept ? const <StudyFact>[] : await planner.factsOf(unit, material: plan.material[unit.id]);
  if (!context.mounted) return;
  if (!kept && facts.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('There is nothing to make a quiz of now: it needs a summary of this part, its flashcards or its facts in a knowledge graph, and an AI model.')));
    return;
  }
  await planner.facts!.quiz(context, unit.title, facts, cards: cards, key: key);
}

/// Practises a topic or a note: goes through the cards that are due at [places] (as [index] knows them). With none due it says so.
Future<void> practisePlaces(BuildContext context, {required Iterable<Place> places, required MasteryIndex index, required CardRepository cards, DateTime Function()? clock}) async {
  final ids = index.dueCardIds(places, (clock ?? DateTime.now)());
  if (ids.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Nothing is due here.')));
    return;
  }
  await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: cards, cardIds: ids, clock: clock)));
}
