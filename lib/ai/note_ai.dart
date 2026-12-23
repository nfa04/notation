import 'dart:math' as math;


import '../data/note_data.dart';
import '../data/note_repository.dart';
import '../automations/note_sorter.dart';
import '../l10n/language.dart';
import 'ai_prompt.dart';
import 'cite_places.dart';
import '../data/learning_repository.dart';
import '../data/locked_study.dart';
import 'ai_service.dart';
import 'document_index.dart';
import 'note_knowledge.dart';
import 'origin.dart';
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

/// Something made from several notes: its [kind] (the id of a [NoteAiKind], or of a kept answer), its text, when, and the notes it drew
/// on by id with their titles. [id] is its row in `learning_items`, in the group of a course or of a note (see [LearningRepository]).
class SourcesMade {
  /// The places it rests on.
  final List<CitedPlace> cites;
  final String id;
  final String kind;
  final String content;
  final DateTime at;
  final Map<String, String> sources;
  const SourcesMade(this.id, this.kind, this.content, this.at, this.sources, {this.cites = const []});

  String get label => NoteAiKind.byId(kind)?.label ?? 'Kept answer';
}

/// Keeps [content], made from the notes [cites] names, with the course of folder [course], else with note [noteId].
Future<void> keepMade(NoteRepository notes, String kind, String content, List<CitedPlace> cites, {String? course, String? noteId, String model = ''}) =>
    LearningRepository(notes.database).put(course != null ? '${LearningRepository.courseMadePrefix}$course' : '${LearningRepository.noteMadePrefix}${noteId!}', 'made', {
      'kind': kind,
      'content': content,
      'model': model,
      'at': DateTime.now().millisecondsSinceEpoch,
      'cites': [for (final c in cites) c.toJson()],
    });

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
      cites: row.cites,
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

  /// Whether the note has changed since [row] was made; for the record of a text put into the note, whether a passage it was made from
  /// has ([originStale]).
  Future<bool> isStale(NoteAiRow row) async {
    final origin = OriginRecord.fromRow(row);
    if (origin != null) return originStale(_notes, row.noteId, origin);
    return row.sourceHash != 0 && row.sourceHash != await currentHash(row.noteId);
  }

  Future<void> delete(String noteId, NoteAiKind kind) => _notes.ai.delete(noteId, kind.id);

  /// What the AI made of the note of this [kind] before, or - when there is none or [again] - makes it now and keeps it.
  /// [onPartial] gets the text as it is written; cancelling [cancel] keeps nothing.
  Future<NoteAiRow> get(
    String noteId,
    NoteAiKind kind, {
    bool again = false,
    int? summaryWords,
    void Function(String partial)? onPartial,
    void Function(String progress)? onProgress,
    AiCancel? cancel,
  }) async {
    if (!again) {
      final kept = await saved(noteId, kind);
      if (kept != null) return kept;
    }
    final chunks = await chunksOfNote(_notes, noteId);
    if (chunks.every((c) => c.text.trim().isEmpty)) throw StateError(tr('The note has no text to work from.'));
    final index = DocumentIndex(chunks);
    final hash = NoteSorter.hashOf(chunks.map((c) => c.text).join('\n'));
    final provider = ai.provider;
    if (provider == null) throw StateError(tr('No AI provider is set up.'));
    // a note that fits one call is read whole; a longer one is read part by part (notes on every part), so that its middle counts too
    // (more than AiService.maxParts parts: an even spread of them)
    final String passages;
    if (index.totalChars <= ai.contextChars) {
      passages = index.select('', ai.contextChars).text;
    } else {
      passages = await ai.condense(AiService.evenly(index.parts(ai.contextChars)), budget: ai.contextChars, onProgress: onProgress ?? onPartial, cancel: cancel);
    }

    final prompt = _prompt(kind, passages, summaryWords: summaryWords);
    final stop = cancel ?? AiCancel();
    var text = await AiService.completeWhole(provider, prompt.$1, maxTokens: prompt.$2, onPartial: onPartial, cancel: stop);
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
      cites: await citedPlacesOf(_notes, noteId, text),
    );
    // (over a text of the person's the new one is an edit too, or the other devices would keep theirs)
    if (before != null && before.byHand) {
      await _notes.keepAi(row);
    } else {
      await _notes.ai.put(row);
    }
    return row;
  }

  /// The kinds that can be made from several notes.
  static const fromSourcesKinds = [NoteAiKind.summary, NoteAiKind.studyGuide];

  /// Makes a [kind] from the notes [sources] (the locked ones say nothing) and keeps it, with the notes it was made from: with the course
  /// of folder [course], else with note [noteId].
  Future<void> makeFromSources(NoteAiKind kind, Set<String> sources, {String? course, String? noteId, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    assert(course != null || noteId != null);
    final chunks = <DocChunk>[];
    final used = <String>[];
    for (final n in await _notes.listNotes()) {
      if (!sources.contains(n.id)) continue;
      final own = await chunksOfNote(_notes, n.id);
      if (own.every((c) => c.text.trim().isEmpty)) continue;
      used.add(n.id);
      final title = n.title.trim().isEmpty ? 'Untitled' : n.title.trim();
      chunks.addAll([for (final c in own) DocChunk('$title - ${c.where}', c.page, c.text)]);
    }
    if (chunks.isEmpty) throw StateError(tr('The chosen sources have no text to work from.'));
    final provider = ai.provider;
    if (provider == null) throw StateError(tr('No AI provider is set up.'));
    final index = DocumentIndex(chunks);
    final passages = index.totalChars <= ai.contextChars
        ? index.select('', ai.contextChars).text
        : await ai.condense(AiService.evenly(index.parts(ai.contextChars)), budget: ai.contextChars, onProgress: onPartial, cancel: cancel);
    final prompt = _prompt(kind, passages);
    final stop = cancel ?? AiCancel();
    final text = (await AiService.completeWhole(provider, prompt.$1, maxTokens: prompt.$2 * 2, onPartial: onPartial, cancel: stop)).trim();
    if (stop.cancelled) throw StateError(tr('(stopped)'));
    if (text.isEmpty) throw StateError(tr('The model gave no answer.'));
    final model = provider is SelectableModels ? (provider as SelectableModels).selectedModelId : provider.id;
    final cites = <CitedPlace>[];
    for (final id in used) {
      cites.addAll(await citedPlacesOf(_notes, id, text));
    }
    await keepMade(_notes, kind.id, text, cites, course: course, noteId: noteId, model: model);
  }

  /// What was made from several notes and is kept with the course of folder [course] and with note [noteId], the newest first. One that
  /// drew on a note that is put away is not shown: it may say what is in it. (On the device the note was locked on it is not in the
  /// database at all then, see `LockedStudy`.)
  Future<List<SourcesMade>> madeFromSources({String? course, String? noteId}) async {
    final learning = LearningRepository(_notes.database);
    final rows = [for (final grp in [if (course != null) '${LearningRepository.courseMadePrefix}$course', if (noteId != null) '${LearningRepository.noteMadePrefix}$noteId']) ...await learning.list(grp, kind: 'made')];
    if (rows.isEmpty) return const []; // (the notes are only read where there is something to name them for)
    final closed = await LockedStudy.closedNotes(_notes.database);
    final titles = {for (final n in await _notes.listNotes()) n.id: n.title.trim().isEmpty ? 'Untitled' : n.title.trim()};
    final out = <SourcesMade>[];
    for (final i in rows) {
      final d = i.data;
      final kind = d['kind'], cites = CitedPlace.listFrom(d['cites']);
      if (kind is! String || LockedStudy.citesNote(d, closed)) continue;
      out.add(SourcesMade(i.id, kind, '${d['content'] ?? ''}', DateTime.fromMillisecondsSinceEpoch(d['at'] is num ? (d['at'] as num).toInt() : i.updatedAt), {for (final c in cites) c.noteId: ?titles[c.noteId]}, cites: cites));
    }
    return out..sort((a, b) => b.at.compareTo(a.at));
  }

  /// Takes away what [madeFromSources] gave; the answer puts it back.
  Future<Future<void> Function()> removeMade(SourcesMade made) async {
    final learning = LearningRepository(_notes.database);
    final was = await learning.get(made.id);
    await learning.remove(made.id);
    return () async {
      if (was != null) await learning.put(was.grp, was.kind, was.data, id: was.id);
    };
  }

  /// Keeps [row] with its text changed by hand (an answer that was kept, which has no kind of its own).
  Future<void> edit(NoteAiRow row, String text) => editNoteAi(_notes, row, text);

  /// Keeps what the person wrote as the [kind] of the note, over [from] (null: written where there was nothing).
  Future<void> write(String noteId, NoteAiKind kind, String text, {NoteAiRow? from}) => from != null
      ? editNoteAi(_notes, from, text)
      : _notes.keepAi(NoteAiRow(noteId: noteId, kind: kind.id, content: text.trim(), model: NoteAiRow.handModel, createdAt: DateTime.now()));

  static final _fenceLine = RegExp(r'^\s*(?:```|~~~)', multiLine: true);
  static final _qaBlockStart = RegExp(
    r'^(?:\*\*)?(?:[-*]\s*)?(?:\d+[.)]\s*)?(?:Q(?:uestion)?|Front|Frage|Vorderseite)\s*\d*\s*[:.\-)]',
    caseSensitive: false,
  );
  static final _headingLine = RegExp(r'^\s*#{1,6}\s');
  static final _danglingMarker = RegExp(r'^\s*(?:[-*•]|>)\s*$');
  static final _sentenceEnd = RegExp(r'''(?:[.!?…]["'”’»)\]*_`\$]*(?=\s|$)|[。！？]["'”’»」』）)\]*_`\$]*)''');

  static String _stripDangling(String text) {
    var t = text.trimRight();
    while (true) {
      final nl = t.lastIndexOf('\n');
      if (nl <= 0) break;
      final last = t.substring(nl + 1);
      if (last.trim().isEmpty || _headingLine.hasMatch(last) || _danglingMarker.hasMatch(last)) {
        final before = t.substring(0, nl).trimRight();
        if (before.isEmpty) break;
        t = before;
      } else {
        break;
      }
    }
    return t;
  }

  /// [text] without its last, unfinished piece: unclosed code fences, incomplete trailing Q/A blocks, headings, pipe-delimited
  /// fact lines, or a trailing half-written sentence.
  static String withoutLastPiece(String text) {
    var t = text.trimRight();
    if (t.isEmpty) return t;

    final fences = _fenceLine.allMatches(t).toList();
    if (fences.length.isOdd) {
      final open = fences.last.start;
      final before = open > 0 ? t.substring(0, open).trimRight() : '';
      if (before.isNotEmpty) return _stripDangling(before);
    }

    final lastBlank = t.lastIndexOf(RegExp(r'\n\s*\n'));
    if (lastBlank > 0) {
      final tail = t.substring(lastBlank).trimLeft();
      if (_qaBlockStart.hasMatch(tail)) {
        return _stripDangling(t.substring(0, lastBlank).trimRight());
      }
    }

    final lastNl = t.lastIndexOf('\n');
    final lastLine = lastNl < 0 ? t : t.substring(lastNl + 1);
    if (_headingLine.hasMatch(lastLine) || lastLine.contains(' | ')) {
      if (lastNl > 0) t = t.substring(0, lastNl).trimRight();
      return _stripDangling(t);
    }

    final matches = _sentenceEnd.allMatches(lastLine).toList();
    if (matches.isNotEmpty) {
      final prefix = lastNl < 0 ? '' : t.substring(0, lastNl + 1);
      t = '$prefix${lastLine.substring(0, matches.last.end)}'.trimRight();
    } else if (lastNl > 0) {
      t = t.substring(0, lastNl).trimRight();
    }
    return _stripDangling(t);
  }

  /// The shortest and the longest summary the slider gives, in words.
  static const minSummaryWords = 100;
  static const maxSummaryWords = 2500;

  /// The length at [t] (0 to 1) of the slider: the steps grow by the same factor, so that short and long are both within reach;
  /// rounded to ten words.
  static int summaryWordsAt(double t) {
    final w = minSummaryWords * math.pow(maxSummaryWords / minSummaryWords, t.clamp(0.0, 1.0));
    return (w / 10).round() * 10;
  }

  /// What `{length}` of the summary prompt becomes for [words].
  static String summaryLengthPhrase(int words) =>
      'about $words words';

  static (AiPrompt, int) _prompt(NoteAiKind kind, String passages, {int? summaryWords}) {
    final words = summaryWords ?? 150;
    final values = {'passages': passages, 'count': '6', 'length': summaryLengthPhrase(words)};
    switch (kind) {
      case NoteAiKind.summary:
        // (a word is about 1.5 tokens; a language with long words needs more)
        return (AiTask.noteSummary.template.fill(values), (words * 3 + 250).clamp(700, 8000));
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
          2200,
        );
      case NoteAiKind.studyGuide:
        return (AiTask.studyGuide.template.fill(values), 2200);
      case NoteAiKind.quiz:
        return (noteQuizPrompt(passages, 6), 1600);
      case NoteAiKind.actions:
        return (
          AiTask.noteTasks.template.fill(values,
              format: 'Write one per line, exactly like "- the task (due: YYYY-MM-DD)", and leave "(due: ...)" out when the notes name no '
                  'day. If there are no tasks, write "None".'),
          800,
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
