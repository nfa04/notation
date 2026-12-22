import 'package:flutter/material.dart' hide Text;

import '../data/card_repository.dart';
import '../l10n/language.dart' show tr;
import '../l10n/text.dart';
import '../review/mastery.dart';
import '../review/mastery_repository.dart';
import '../review/quiz.dart';
import 'quiz_launch.dart';
import 'quiz_runner.dart' show QuizMarker;
import 'review_view.dart';

/// The saved questions about page [page] of note [noteId] (and about the note as a whole, as [MasteryIndex] counts a place), each asked
/// once; with them the ids of those whose quiz does not turn wrong answers into cards.
Future<({List<QuizItem> questions, Set<String> noCards})> pageQuestions(QuizRepository quizzes, String noteId, int page) async {
  final questions = <QuizItem>[];
  final noCards = <String>{}, asked = <String>{};
  for (final q in await quizzes.all()) {
    for (final item in q.questions) {
      if (item.noteId != noteId || (item.page != null && item.page != page) || !askable(item) || !asked.add('${item.type?.wire}\n${item.prompt.trim()}')) continue;
      questions.add(item);
      if (!q.quiz.wrongToCards) noCards.add(item.id);
    }
  }
  return (questions: questions, noCards: noCards);
}

/// Practises one page of a note: its cards that are due in the review screen, then the saved quiz questions about it in the quiz screen
/// (not when the review was left before its end). With neither, it says so.
Future<void> practisePage(BuildContext context,
    {required String noteId, required int page, required CardRepository cards, required QuizRepository quizzes, MasteryRepository? mastery, String noteTitle = '', QuizMarker? marker, DateTime Function()? clock}) async {
  DateTime now() => (clock ?? DateTime.now)();
  final kept = await cards.all(source: noteId);
  final meta = await cards.learning.allCardMeta();
  final index = MasteryIndex.of(kept, const [], suspended: {for (final m in meta.values) if (m.suspended) m.cardId});
  final places = [Place(noteId, page)];
  final ids = index.dueCardIds(places, now());
  // (what the review would show: of the new cards only as many as are still allowed today)
  final ready = ids.isEmpty ? const <ReviewCard>[] : await cards.dueIds(ids, now: now());
  final asked = await pageQuestions(quizzes, noteId, page);
  if (!context.mounted) return;
  if (ready.isEmpty && asked.questions.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: const ValueKey('practise-nothing'),
      content: Text(index.cardsAt(places).isEmpty
          ? 'There is nothing to practise on this page yet: no flashcard and no quiz question is about it.'
          : 'No flashcard of this page is due now, and no quiz question is about it.'),
    ));
    return;
  }
  final navigator = Navigator.of(context);
  if (ready.isNotEmpty) {
    await navigator.push(MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: cards, cardIds: ids, clock: clock)));
    if (asked.questions.isEmpty || !context.mounted || (await cards.dueIds(ids, now: now())).isNotEmpty || !context.mounted) return;
  }
  await pushQuizRunner(context,
      quizzes: quizzes,
      quizId: '',
      cards: cards,
      mastery: mastery,
      noteTitles: {noteId: noteTitle},
      marker: marker,
      clock: clock,
      unsaved: SavedQuiz(Quiz(id: '', name: tr('Page {n}', {'n': page + 1})), asked.questions, const []),
      startAtOnce: true,
      noCards: asked.noCards);
}
