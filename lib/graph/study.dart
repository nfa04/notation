import '../ai/ai_prompt.dart';
import '../ai/flashcards.dart';

/// The study tools of the graph view, after the ones of OpenKnowledgeBase: flashcards and quiz questions made from the facts of a
/// topic, a grade for the answer a student wrote, and answers that rest on the facts alone. Every prompt asks for lines, not JSON
/// (small models keep to lines better); cards are the ones of the assistant ([Flashcard], [FlashcardDeck]).

/// A fact as the study tools read it.
class StudyFact {
  final String title;
  final String sentence;

  /// The note the fact is from and the page in it (zero-based), when known: what a card or a question made from it belongs to.
  final String? noteId;
  final int? page;
  const StudyFact(this.title, this.sentence, {this.noteId, this.page});

  String get line => title.isEmpty ? sentence : '$title: $sentence';
}

/// The most facts that go into one request (a small model on the device loses the thread with more).
const studyBatch = 10;

/// The facts as the numbered list the prompts take.
String factList(Iterable<StudyFact> facts) => [for (final (i, f) in facts.indexed) '${i + 1}. ${f.line}'].join('\n');

/// Flashcards from facts: the prompt of the assistant, with the facts as the passage (OpenKnowledgeBase's flashcard prompt asks for
/// the same: a short front, a one-sentence back, nothing that is not in the facts).
AiPrompt cardsFromFactsPrompt(List<StudyFact> facts, int count) => AiTask.factCards.template.fill({'facts': factList(facts), 'count': '$count'},
    format: 'Write each card exactly like this:\n'
        'Q: the question\n'
        'A: the answer [n]\n'
        'where n is the number of the fact the card is made from. Put a blank line between cards. Write nothing else: no numbering, no introduction.');

/// A card or question with the fact it was made from (null when it could not be told).
typedef CitedCard = ({Flashcard card, StudyFact? fact});

final _citation = RegExp(r'\s*\[\s*(?:fact\s*)?(\d{1,3})\s*\]\s*$', caseSensitive: false);
final _words = RegExp(r'[\p{L}\p{N}]{3,}', unicode: true);

Set<String> _wordsOf(String text) => {for (final m in _words.allMatches(text.toLowerCase())) m.group(0)!};

/// The fact of [facts] that [text] shares most words with (the one with fewer words when equal), or null when it shares none.
StudyFact? factByOverlap(String text, List<StudyFact> facts) {
  final mine = _wordsOf(text);
  StudyFact? best;
  var bestShared = 0, bestSize = 0;
  for (final f in facts) {
    final theirs = _wordsOf(f.line);
    final shared = mine.intersection(theirs).length;
    if (shared > bestShared || (shared == bestShared && shared > 0 && theirs.length < bestSize)) {
      best = f;
      bestShared = shared;
      bestSize = theirs.length;
    }
  }
  return best;
}

/// The cards in what a model wrote for the numbered [facts]: each card ends its answer (or its question) with the number of its fact in
/// brackets, `[2]`. The tag is taken off the text; a card without a valid tag gets the fact it shares most words with. A card
/// has the page of its fact (the model saw no page marks, so what it says about pages is dropped).
List<CitedCard> parseCitedCards(String text, List<StudyFact> facts) {
  final out = <CitedCard>[];
  for (final c in parseFlashcards(text)) {
    var front = c.front, back = c.back;
    int? n;
    final onBack = _citation.firstMatch(back);
    if (onBack != null) {
      n = int.parse(onBack.group(1)!);
      back = back.substring(0, onBack.start).trimRight();
    }
    final onFront = _citation.firstMatch(front);
    if (onFront != null) {
      n ??= int.parse(onFront.group(1)!);
      front = front.substring(0, onFront.start).trimRight();
    }
    final fact = n != null && n >= 1 && n <= facts.length ? facts[n - 1] : factByOverlap('$front $back', facts);
    if (front.isEmpty || back.isEmpty) continue;
    out.add((card: Flashcard(front, back, page: fact?.page), fact: fact));
  }
  return out;
}

/// Quiz questions from the facts of one topic (OpenKnowledgeBase's question prompt): they test understanding, stand on their own and
/// are answered by the facts alone; the answer is the reference a grade is made against.
AiPrompt quizPrompt(List<StudyFact> facts, int count) => AiTask.factQuiz.template.fill({'facts': factList(facts), 'count': '$count'},
    format: 'Write each question exactly like this, a blank line between questions, and nothing else (no numbering, no introduction):\n'
        'Q: the question\n'
        'A: the reference answer [n]\n'
        'where n is the number of the fact the question is made from.');

/// How a student's answer was judged.
class Grade {
  /// 1 to 10.
  final int score;
  final bool correct;

  /// What was missing or wrong; empty for a perfect answer.
  final String feedback;
  const Grade(this.score, this.correct, this.feedback);
}

/// The prompt that judges [answer] against the reference answer (OpenKnowledgeBase's grade prompt): the idea counts, not the wording.
AiPrompt gradePrompt(String question, String expected, String answer) => AiTask.grade.template.fill({'question': question, 'expected': expected, 'answer': answer},
    format: 'Answer in exactly these three lines and nothing else:\n'
        'Score: a number from 1 to 10\n'
        'Correct: yes or no\n'
        'Feedback: the correction',
    exact: true);

/// The grade in what a model wrote, or null when it did not say a score.
Grade? parseGrade(String text) {
  final score = RegExp(r'(?:score|punkte|note)\s*[:=]?\s*\**\s*(\d{1,2})', caseSensitive: false).firstMatch(text);
  if (score == null) return null;
  final n = int.parse(score.group(1)!).clamp(1, 10);
  final correct = RegExp(r'(?:correct|richtig)\s*[:=]?\s*\**\s*(yes|no|true|false|ja|nein)', caseSensitive: false).firstMatch(text)?.group(1)?.toLowerCase();
  final feedback = RegExp(r'^\s*\**(?:feedback|r(?:ü|u)ckmeldung)\**\s*[:=]?\s*(.*(?:\n(?!\s*\**(?:score|correct|richtig)\b).*)*)', caseSensitive: false, multiLine: true).firstMatch(text)?.group(1)?.trim() ?? '';
  return Grade(n, correct == null ? n >= 7 : const {'yes', 'true', 'ja'}.contains(correct), n >= 10 ? '' : feedback);
}

/// A question and the answer it is judged against.
class QuizQuestion {
  final String question;
  final String expected;

  /// The fact the question was made from, when known.
  final StudyFact? fact;
  QuizQuestion(this.question, this.expected, {this.fact});
}
