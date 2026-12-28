/// Which pages of a note have something of the person's that is kept apart from what is drawn on them, or that records their learning:
/// an old slide with any of it stays when the slides are replaced. What can be made again from the file does not count.
library;

import '../coach/coach_state.dart' show coachPagesOfPerson;
import '../data/card_repository.dart';
import '../data/cited_places_repository.dart';
import '../data/learning_repository.dart';
import '../data/note_repository.dart';
import '../review/mastery_repository.dart';

/// The pages of [noteId] with a card, a result of a quiz or mock exam, a quiz question, anything that cites them (a kept answer, a made
/// text) or something the coach was told or asked there. [texts]: the text of each page (for old rows of the coach, which go by it).
Future<Set<int>> pagesWithRecords(
  NoteRepository notes,
  String noteId, {
  required CardRepository cards,
  required MasteryRepository mastery,
  Map<int, String> texts = const {},
}) async =>
    {
      for (final c in await cards.all(source: noteId)) ?c.card.page,
      for (final e in await mastery.inNotes({noteId})) ?e.page,
      for (final r in await CitedPlacesRepository(notes.database).citing(noteId)) ?r.place.page,
      ...await coachPagesOfPerson(LearningRepository(notes.database), noteId, texts),
    };
