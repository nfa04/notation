/// Cards of a note's text, written by a model and kept for review. Nothing here shows anything.
library;

import '../ai/ai_service.dart';
import '../ai/flashcards.dart';
import '../ai/text_provider.dart';
import '../data/card_repository.dart';

/// How many cards are asked for when no number is said.
const cardsFromNoteCount = 8;

/// Up to [count] cards of [text]; empty when the model wrote none that can be read, or it was stopped.
Future<List<Flashcard>> cardsFromText(AiService ai, String text, int count, AiCancel cancel) async {
  final made = parseFlashcards(await ai.flashcards(text, count, cancel: cancel));
  if (cancel.cancelled) return const [];
  return made.length > count ? made.sublist(0, count) : made;
}

/// Keeps [list] for review with the note [source] (a card with the same question is there already and stays): [ids] are the cards there
/// are now of them, [made] those that are new.
Future<({List<String> ids, List<String> made})> keepNoteCards(CardRepository cards, String source, List<Flashcard> list, {DateTime? now}) async {
  final before = {for (final c in await cards.all(source: source)) c.id};
  await cards.addAll(source, list, now: now);
  final there = await cards.byIds({for (final c in list) CardRepository.idOf(source, c.identity)});
  return (ids: [...there.keys], made: [for (final id in there.keys) if (!before.contains(id)) id]);
}
