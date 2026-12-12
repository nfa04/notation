import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../data/note_data.dart';
import '../data/note_repository.dart';
import '../automations/note_sorter.dart';
import '../l10n/language.dart';
import 'ai_prompt.dart';
import 'ai_service.dart';
import 'document_index.dart';
import 'note_knowledge.dart';
import 'text_provider.dart';

/// What the AI can make of a whole note. The result is kept with the note (in the database and in the note file), so it is
/// made once and shown from then on, until the person asks for it to be made again.
enum NoteAiKind {
  summary('summary', 'Summary', 'The main points of the note, in a short text.'),
  presentation('presentation', 'Presentation', 'Slides made from the note, to show or to export as a PDF.'),
  studyGuide('studyGuide', 'Study guide', 'An outline with the key terms and what to remember.'),
  quiz('quiz', 'Quiz', 'Multiple-choice questions to test yourself on the note.'),
  actions('actions', 'Action items', 'The tasks and dates that the note mentions, to add to the calendar.');

  final String id;
  final String label;
  final String description;
  const NoteAiKind(this.id, this.label, this.description);

  static NoteAiKind? byId(String id) => values.where((k) => k.id == id).firstOrNull;
}

/// Now, and in any case later than [before]: a newer text must win over the one it was made from, also when another device's clock was ahead.
DateTime laterThan(DateTime? before) {
  final now = DateTime.now();
  return before == null || now.isAfter(before) ? now : before.add(const Duration(milliseconds: 1));
}

/// Keeps [row] with its text changed by hand to [text] (see [NoteRepository.keepAi]); what it was made from stays, to tell that the note
/// changed since.
Future<void> editNoteAi(NoteRepository notes, NoteAiRow row, String text) => notes.keepAi(NoteAiRow(
      noteId: row.noteId,
      kind: row.kind,
      key: row.key,
      content: text.trim(),
      sourceHash: row.sourceHash,
      model: row.byHand || row.kind == 'saved' ? row.model : '${NoteAiRow.editedPrefix}${row.model}',
      createdAt: laterThan(row.createdAt),
    ));

/// Makes and keeps what the AI makes of a note.
class NoteAi {
  final NoteRepository _notes;
  final AiService ai;

  NoteAi(this._notes, this.ai);

  NoteRepository get notes => _notes;

  /// A fingerprint of the text of the note now, to tell that it changed after something was made from it.
  Future<int> currentHash(String noteId) async => NoteSorter.hashOf((await chunksOfNote(_notes, noteId)).map((c) => c.text).join('\n'));

  Future<NoteAiRow?> saved(String noteId, NoteAiKind kind) => _notes.ai.get(noteId, kind.id);

  /// Whether the note has changed since [row] was made.
  Future<bool> isStale(NoteAiRow row) async => row.sourceHash != 0 && row.sourceHash != await currentHash(row.noteId);

  Future<void> delete(String noteId, NoteAiKind kind) => _notes.ai.delete(noteId, kind.id);

  /// What the AI made of the note of this [kind] before, or - when there is none or [again] - makes it now and keeps it.
  /// [onPartial] gets the text as it is written; cancelling [cancel] keeps nothing.
  Future<NoteAiRow> get(
    String noteId,
    NoteAiKind kind, {
    bool again = false,
    int? summaryWords,
    void Function(String partial)? onPartial,
    AiCancel? cancel,
  }) async {
    if (!again) {
      final kept = await saved(noteId, kind);
      if (kept != null) return kept;
    }
    final chunks = await chunksOfNote(_notes, noteId);
    if (chunks.every((c) => c.text.trim().isEmpty)) throw StateError(tr('The note has no text to work from.'));
    final index = DocumentIndex(chunks);
    // a long note is read as an even spread of it; a short one whole
    final passages = index.select('', ai.contextChars).text;
    final hash = NoteSorter.hashOf(chunks.map((c) => c.text).join('\n'));
    final provider = ai.provider;
    if (provider == null) throw StateError(tr('No AI provider is set up.'));

    final prompt = _prompt(kind, passages, summaryWords: summaryWords);
    final stop = cancel ?? AiCancel();
    var text = await provider.complete(prompt.$1, maxTokens: prompt.$2, onPartial: onPartial, cancel: stop);
    // an answer that ran into its limit is asked for again with room for twice as much; if it still does, what is half written at
    // its end is left out, so that no sentence stops in the middle
    if (stop.cutOff && !stop.cancelled) {
      stop.cutOff = false;
      text = await provider.complete(prompt.$1, maxTokens: prompt.$2 * 2, onPartial: onPartial, cancel: stop);
      if (stop.cutOff && !stop.cancelled) text = withoutLastPiece(text);
    }
    if (stop.cancelled) throw StateError(tr('(stopped)'));
    text = text.trim();
    if (text.isEmpty) throw StateError(tr('The model gave no answer.'));
    final problem = _check(kind, text);
    if (problem != null) throw StateError(problem);

    final before = await saved(noteId, kind);
    final row = NoteAiRow(
      noteId: noteId,
      kind: kind.id,
      content: text,
      sourceHash: hash,
      model: provider is SelectableModels ? (provider as SelectableModels).selectedModelId : provider.id,
      createdAt: laterThan(before?.createdAt),
    );
    // (over a text of the person's the new one is an edit too, or the other devices would keep theirs)
    if (before != null && before.byHand) {
      await _notes.keepAi(row);
    } else {
      await _notes.ai.put(row);
    }
    return row;
  }

  /// Keeps [row] with its text changed by hand (an answer that was kept, which has no kind of its own).
  Future<void> edit(NoteAiRow row, String text) => editNoteAi(_notes, row, text);

  /// Keeps what the person wrote as the [kind] of the note, over [from] (null: written where there was nothing).
  Future<void> write(String noteId, NoteAiKind kind, String text, {NoteAiRow? from}) => from != null
      ? editNoteAi(_notes, from, text)
      : _notes.keepAi(NoteAiRow(noteId: noteId, kind: kind.id, content: text.trim(), model: NoteAiRow.handModel, createdAt: DateTime.now()));

  /// [text] without its last, unfinished line, or - when it is a single paragraph - without the sentence at its end.
  @visibleForTesting
  static String withoutLastPiece(String text) {
    final t = text.trimRight();
    final line = t.lastIndexOf('\n');
    if (line > 0) return t.substring(0, line).trimRight();
    final end = t.lastIndexOf(RegExp(r'[.!?](?=\s|$)'));
    return end > 0 ? t.substring(0, end + 1) : t;
  }

  /// How many words the model is given of the note ([read]; a long note is read as an even spread of it) and how many the note has.
  Future<({int total, int read})> summarySize(String noteId) async {
    final chunks = await chunksOfNote(_notes, noteId);
    final total = _words(chunks.map((c) => c.text).join('\n'));
    if (total == 0) return (total: 0, read: 0);
    final read = _words(DocumentIndex(chunks).select('', ai.contextChars).text);
    return (total: total, read: read < total ? read : total);
  }

  static int _words(String text) => RegExp(r'\S+').allMatches(text).length;

  /// The shortest summary the slider gives, in words ("a few sentences").
  static const minSummaryWords = 60;

  /// The longest summary the slider gives for a note of which [basis] words are read: 40 % of it (never less than twice the shortest).
  static int maxSummaryWords(int basis) => (basis * 0.4).round().clamp(minSummaryWords * 2, 100000);

  /// The length at [t] (0 to 1) of the slider: the steps grow by the same factor, so that a few sentences and several pages are both
  /// within reach; rounded to ten words.
  static int summaryWordsAt(double t, int basis) {
    final max = maxSummaryWords(basis);
    final w = minSummaryWords * math.pow(max / minSummaryWords, t.clamp(0.0, 1.0));
    return (w / 10).round() * 10;
  }

  /// What `{length}` of the summary prompt becomes for [words].
  static String summaryLengthPhrase(int words) =>
      words <= minSummaryWords + 20 ? 'a few sentences (about $words words)' : 'about $words words';

  static (AiPrompt, int) _prompt(NoteAiKind kind, String passages, {int? summaryWords}) {
    final words = summaryWords ?? 150;
    final values = {'passages': passages, 'count': '6', 'length': summaryLengthPhrase(words)};
    switch (kind) {
      case NoteAiKind.summary:
        // (a word is about 1.5 tokens; a language with long words needs more)
        return (AiTask.noteSummary.template.fill(values), (words * 2 + 150).clamp(450, 8000));
      case NoteAiKind.presentation:
        return (
          AiTask.presentation.template.fill(values,
              format: 'Write exactly in this form and nothing else:\n'
                  '# Title of the presentation\n'
                  '## Title of a slide\n'
                  '- a short bullet\n'
                  '- another bullet\n'
                  '> what the speaker says (one or two sentences)\n'
                  'Make 6 to 10 slides with 2 to 5 short bullets each.'),
          1100,
        );
      case NoteAiKind.studyGuide:
        return (AiTask.studyGuide.template.fill(values), 900);
      case NoteAiKind.quiz:
        return (noteQuizPrompt(passages, 6), 900);
      case NoteAiKind.actions:
        return (
          AiTask.noteTasks.template.fill(values,
              format: 'Write one per line, exactly like "- the task (due: YYYY-MM-DD)", and leave "(due: ...)" out when the notes name no '
                  'day. If there are no tasks, write "None".'),
          400,
        );
    }
  }

  /// Why [text] is not a usable answer for [kind], or null.
  static String? _check(NoteAiKind kind, String text) {
    switch (kind) {
      case NoteAiKind.presentation:
        return parseSlides(text).slides.length < 2 ? tr('The model did not write a presentation. Try again.') : null;
      case NoteAiKind.quiz:
        return parseQuiz(text).isEmpty ? tr('The model did not write questions in the form asked for. Try again.') : null;
      default:
        return null;
    }
  }
}

// ---- presentation ------------------------------------------------------------------

/// One slide of a generated presentation: a title, its bullet points and what to say aloud.
class Slide {
  final String title;
  final List<String> bullets;
  final String notes;
  const Slide(this.title, this.bullets, this.notes);
}

/// A generated presentation (see [parseSlides]); kept with the note and exportable as a PDF.
class Presentation {
  final String title;
  final List<Slide> slides;
  const Presentation(this.title, this.slides);
}

/// The slides in what the model wrote: `# title`, then `## slide`, `- bullet` and `> speaker notes`. Anything else is ignored; a
/// line of text under a slide counts as a bullet.
Presentation parseSlides(String text) {
  var title = '';
  final slides = <Slide>[];
  String? slide;
  var bullets = <String>[];
  var notes = StringBuffer();

  void finish() {
    if (slide != null) slides.add(Slide(slide!, bullets, notes.toString().trim()));
    slide = null;
    bullets = [];
    notes = StringBuffer();
  }

  for (final raw in text.split('\n')) {
    final line = raw.trim().replaceAll('**', '');
    if (line.isEmpty || line.startsWith('```')) continue;
    if (line.startsWith('## ')) {
      finish();
      slide = line.substring(3).trim();
    } else if (line.startsWith('# ')) {
      if (title.isEmpty && slide == null && slides.isEmpty) {
        title = line.substring(2).trim();
      } else {
        finish();
        slide = line.substring(2).trim();
      }
    } else if (slide == null) {
      continue;
    } else if (line.startsWith('>')) {
      notes.write('${notes.isEmpty ? '' : ' '}${line.substring(1).trim()}');
    } else {
      bullets.add(line.replaceFirst(RegExp(r'^([-*•]|\d+[.)])\s*'), ''));
    }
  }
  finish();
  return Presentation(title.isEmpty && slides.isNotEmpty ? slides.first.title : title, slides);
}

// ---- quiz ----------------------------------------------------------------------------

/// The request for [count] multiple-choice questions on [passages] (the answer is read by [parseQuiz]).
AiPrompt noteQuizPrompt(String passages, int count) => AiTask.noteQuiz.template.fill({'passages': passages, 'count': '$count'},
    format: 'Write each question exactly like this:\n'
        'Q: the question\n'
        'A) first choice\n'
        'B) second choice\n'
        'C) third choice\n'
        'D) fourth choice\n'
        'Answer: the letter of the right choice\n'
        'Why: one sentence\n'
        'Put a blank line between questions. Only one choice is right. Write nothing else.');

/// A multiple-choice question of a generated quiz, with the reason the right choice is right.
class QuizQuestion {
  final String question;
  final List<String> choices;

  /// Index into [choices].
  final int answer;
  final String why;
  const QuizQuestion(this.question, this.choices, this.answer, this.why);
}

/// The questions in what the model wrote (`Q:`, `A)`..`D)`, `Answer:`, `Why:`). A question needs at least two choices and a right one.
List<QuizQuestion> parseQuiz(String text) {
  final out = <QuizQuestion>[];
  String? q;
  var choices = <String>[];
  int? answer;
  var why = '';

  void finish() {
    if (q != null && choices.length >= 2 && answer != null && answer! < choices.length) out.add(QuizQuestion(q!, choices, answer!, why.trim()));
    q = null;
    choices = [];
    answer = null;
    why = '';
  }

  final question = RegExp(r'^(?:\d+[.)]\s*)?(?:Q(?:uestion)?\s*\d*\s*[:.)]|Frage\s*\d*\s*[:.)])\s*(.+)$', caseSensitive: false);
  final choice = RegExp(r'^([A-Ha-h])\s*[).:]\s*(.+)$');
  final right = RegExp(r'^(?:Answer|Antwort|Correct)\s*[:.]?\s*\(?([A-Ha-h])\)?', caseSensitive: false);
  final reason = RegExp(r'^(?:Why|Explanation|Warum|Begründung)\s*[:.]\s*(.*)$', caseSensitive: false);
  for (final raw in text.split('\n')) {
    final line = raw.trim().replaceAll('**', '');
    if (line.isEmpty) continue;
    final a = right.firstMatch(line);
    if (a != null && q != null) {
      answer = a.group(1)!.toUpperCase().codeUnitAt(0) - 65;
      continue;
    }
    final r = reason.firstMatch(line);
    if (r != null && q != null) {
      why = r.group(1)!;
      continue;
    }
    final c = choice.firstMatch(line);
    if (c != null && q != null) {
      choices.add(c.group(2)!.trim());
      continue;
    }
    final m = question.firstMatch(line);
    if (m != null) {
      finish();
      q = m.group(1)!.trim();
      continue;
    }
    if (q != null && choices.isEmpty) q = '$q $line';
  }
  finish();
  return out;
}

// ---- action items --------------------------------------------------------------------

/// A task the model found in a note; [due] is null when the note names no date.
class ActionItem {
  final String title;
  final DateTime? due;
  const ActionItem(this.title, this.due);
}

/// The tasks in what the model wrote: `- task (due: 2026-11-05)`.
List<ActionItem> parseActions(String text) {
  final out = <ActionItem>[];
  final due = RegExp(r'\(?\s*due\s*:?\s*(\d{4})-(\d{2})-(\d{2})\s*\)?', caseSensitive: false);
  for (final raw in text.split('\n')) {
    var line = raw.trim().replaceAll('**', '');
    if (!RegExp(r'^([-*•]|\d+[.)])\s+').hasMatch(line)) continue;
    line = line.replaceFirst(RegExp(r'^([-*•]|\d+[.)])\s+(\[[ xX]\]\s*)?'), '');
    DateTime? day;
    final m = due.firstMatch(line);
    if (m != null) {
      day = DateTime.tryParse('${m.group(1)}-${m.group(2)}-${m.group(3)}');
      line = line.replaceFirst(m.group(0)!, '');
    }
    line = line.trim().replaceAll(RegExp(r'[\s,;-]+$'), '');
    if (line.isNotEmpty && line.toLowerCase() != 'none') out.add(ActionItem(line, day));
  }
  return out;
}
