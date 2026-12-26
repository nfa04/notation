/// The tutor of the assistant: a question it asks (with `tutor.ask`), how it is kept, how an answer is judged and what of it is
/// written down about what the person knows. The conversation side is in assistant_tutor.dart, the card in
/// screens/tutor_question.dart.
library;

import '../algebra/checker.dart';
import '../data/note_repository.dart';
import '../extensions/extension_host.dart';
import '../review/mastery_repository.dart';
import '../review/quiz.dart' show normalizeAnswer;
import '../review/vocabulary.dart' show answersMatch;
import 'ai_prompt.dart';
import 'ai_texts.dart';
import 'citations.dart';

enum TutorKind { choice, text }

/// Where a question stands. [hinted] and [stepped]: help was shown, an answer is awaited. [wrong]: the last answer was not right,
/// it can be tried again. [right] and [revealed] end it.
enum TutorState { open, hinted, stepped, right, wrong, revealed }

/// A question of the tutor and what became of it. Kept with the message it is under.
class TutorQuestion {
  final TutorKind kind;
  final String prompt;

  /// For a choice, and which of them is right (from 0).
  final List<String> options;
  final int correct;

  /// The expected answer (of a choice: the right option).
  final String answer;
  final String hint, step, explanation;

  /// The note and page the question comes from, only ones the model was given; [noteId] empty: none, and nothing is written down.
  final String noteId, noteTitle;

  /// Zero-based; null: the note as a whole.
  final int? page;

  /// Whether [noteId] is the note the conversation is beside (its page is then named without the title).
  final bool here;

  TutorState state = TutorState.open;
  bool hintShown = false, stepShown = false;

  /// How many answers were judged.
  int tries = 0;

  /// The last answer given, and what the model said about it; [partly]: it was partly right.
  String said = '', feedback = '';
  bool partly = false;

  /// Waiting for the person to compare their answer with the expected one (no verdict could be had).
  bool selfCheck = false;

  /// [logged]: it was dealt with for the log once and is not again; [counted]: it was written there.
  bool logged = false, counted = false;

  TutorQuestion({required this.kind, required this.prompt, this.options = const [], this.correct = -1, required this.answer, this.hint = '', this.step = '', this.explanation = '', this.noteId = '', this.noteTitle = '', this.page, this.here = true});

  bool get over => state == TutorState.right || state == TutorState.revealed;

  /// Whether the person has done anything with it (asking the same again would then count it twice).
  bool get touched => over || tries > 0 || hintShown || stepShown || selfCheck;

  /// Right at once: 1; right after a hint, a step or a second try: 0.5; asked for or given up: 0.
  double get score => state != TutorState.right ? 0 : (tries <= 1 && !hintShown && !stepShown ? 1 : 0.5);

  void judged(String answer, {required bool right, bool partly = false, String feedback = ''}) {
    tries++;
    said = answer;
    this.partly = partly;
    this.feedback = feedback;
    selfCheck = false;
    if (right) {
      state = TutorState.right;
    } else {
      state = TutorState.wrong;
      // (a wrong answer brings the hint with it)
      if (hint.isNotEmpty) hintShown = true;
    }
  }

  void showHint() {
    if (over || hint.isEmpty) return;
    hintShown = true;
    if (state != TutorState.stepped && state != TutorState.wrong) state = TutorState.hinted;
  }

  void showStep() {
    if (over || step.isEmpty) return;
    stepShown = true;
    if (state != TutorState.wrong) state = TutorState.stepped;
  }

  void reveal() {
    if (over) return;
    selfCheck = false;
    state = TutorState.revealed;
  }

  /// What is told the model about it in the conversation that follows.
  String forHistory() {
    final shown = [prompt, for (final (i, o) in options.indexed) '${i + 1}. $o'].join('\n');
    if (!over) return AiTexts.tutorAskedOpen.fill({'question': shown});
    final how = state == TutorState.revealed ? 'asked for the answer' : (score == 1 ? 'was right at once' : 'was right after help or a second try');
    return AiTexts.tutorAskedDone.fill({'question': shown, 'answer': answer, 'how': how});
  }

  Map<String, Object?> toJson() => {
        'k': kind.name,
        'q': prompt,
        if (options.isNotEmpty) 'o': options,
        if (correct >= 0) 'c': correct,
        'a': answer,
        if (hint.isNotEmpty) 'h': hint,
        if (step.isNotEmpty) 's': step,
        if (explanation.isNotEmpty) 'e': explanation,
        if (noteId.isNotEmpty) 'n': noteId,
        if (noteTitle.isNotEmpty) 't': noteTitle,
        if (page != null) 'p': page,
        if (!here) 'here': false,
        'st': state.name,
        if (hintShown) 'hs': true,
        if (stepShown) 'ss': true,
        if (tries > 0) 'r': tries,
        if (said.isNotEmpty) 'said': said,
        if (feedback.isNotEmpty) 'f': feedback,
        if (partly) 'partly': true,
        if (selfCheck) 'self': true,
        if (logged) 'l': true,
        if (counted) 'counted': true,
      };

  /// Null for what cannot be read (the message is then shown without its question).
  static TutorQuestion? fromJson(Object? m) {
    if (m is! Map || m['q'] is! String || m['a'] is! String) return null;
    final kind = TutorKind.values.where((k) => k.name == m['k']).firstOrNull;
    if (kind == null) return null;
    final options = m['o'] is List ? [for (final o in m['o'] as List) '$o'] : const <String>[];
    final correct = m['c'] is num ? (m['c'] as num).toInt() : -1;
    if (kind == TutorKind.choice && (options.length < 2 || correct < 0 || correct >= options.length)) return null;
    String text(String key) => m[key] is String ? m[key] as String : '';
    return TutorQuestion(
      kind: kind,
      prompt: m['q'] as String,
      options: options,
      correct: correct,
      answer: m['a'] as String,
      hint: text('h'),
      step: text('s'),
      explanation: text('e'),
      noteId: text('n'),
      noteTitle: text('t'),
      page: m['p'] is num ? (m['p'] as num).toInt() : null,
      here: m['here'] != false,
    )
      ..state = TutorState.values.where((s) => s.name == m['st']).firstOrNull ?? TutorState.open
      ..hintShown = m['hs'] == true
      ..stepShown = m['ss'] == true
      ..tries = m['r'] is num ? (m['r'] as num).toInt() : 0
      ..said = text('said')
      ..feedback = text('f')
      ..partly = m['partly'] == true
      ..selfCheck = m['self'] == true
      ..logged = m['l'] == true
      ..counted = m['counted'] == true;
  }
}

/// A place the model was given in this conversation: a question may only come from one of these.
typedef TutorPlace = ({String noteId, String title, int? page});

String _clip(Object? v, int most) {
  final t = v is String ? v.trim() : (v is num || v is bool ? '$v' : '');
  return t.length > most ? '${t.substring(0, most)}...' : t;
}

int? _number(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}'.trim());

/// The place of [places] that the source of a call names (its `note` and `page`), if it is one: a note mark, a title or id with or
/// without a page, or a page of the open note [openNote].
TutorPlace? tutorSource(Map<String, Object?> args, List<TutorPlace> places, {String? openNote, Iterable<KnownMark> marks = const []}) {
  var note = _clip(args['note'] ?? args['source'], 200);
  note = note.replaceAll(RegExp(r'^\[|\]$'), '').trim();
  var page = _number(args['page']);
  // (a whole mark, as it stands in what was read)
  final mark = note.isEmpty ? null : marks.where((k) => normalMark(k.mark) == normalMark(note)).firstOrNull;
  if (mark != null) {
    final id = mark.noteId.isEmpty ? openNote : mark.noteId;
    note = id ?? '';
    if (mark.page != null) page ??= mark.page! + 1;
  }
  final at = page == null ? null : page - 1;
  Iterable<TutorPlace> found = note.isEmpty ? places.where((p) => openNote == null || p.noteId == openNote) : places.where((p) => p.noteId == note || normalMark(p.title) == normalMark(note));
  if (at != null) {
    found = found.where((p) => p.page == at);
    // (without a name, a page of one note only)
    if (note.isEmpty && {for (final p in found) p.noteId}.length > 1) return null;
    return found.firstOrNull;
  }
  if (note.isEmpty) return null;
  final first = found.firstOrNull;
  return first == null ? null : (noteId: first.noteId, title: first.title, page: null);
}

/// The question a call of `tutor.ask` asks, with its arguments checked and cut to length; fails with [ExtensionError]. [choiceOnly]:
/// for a model that writes its calls as text. [source]: the place it comes from, when the call named one that was given.
TutorQuestion tutorQuestionFrom(Map<String, Object?> args, {TutorPlace? source, String? openNote, bool choiceOnly = false}) {
  final prompt = _clip(args['prompt'] ?? args['question'], 600);
  if (prompt.isEmpty) throw ExtensionError('"prompt" has to be the question.');
  final options = [
    if (args['options'] is List)
      for (final o in args['options'] as List)
        if (_clip(o, 200).isNotEmpty) _clip(o, 200),
  ];
  final kind = '${args['kind'] ?? (options.isEmpty ? 'text' : 'choice')}'.trim().toLowerCase();
  var correct = -1;
  var answer = _clip(args['answer'], 600);
  final TutorKind of;
  if (kind == 'choice') {
    of = TutorKind.choice;
    if (options.length < 2 || options.length > 5 || options.toSet().length != options.length) throw ExtensionError('"options" has to be 2 to 5 different answers.');
    final said = _number(args['correct']);
    correct = said != null ? said - 1 : options.indexWhere((o) => normalizeAnswer(o) == normalizeAnswer(_clip(args['correct'] ?? args['answer'], 200)));
    if (correct < 0 || correct >= options.length) throw ExtensionError('"correct" has to be the number of the right option, from 1.');
    answer = options[correct];
  } else if (kind == 'text') {
    of = TutorKind.text;
    if (choiceOnly) throw ExtensionError('Ask a "choice" question.');
    if (answer.isEmpty) throw ExtensionError('"answer" has to be the expected answer.');
  } else {
    throw ExtensionError('"kind" has to be "choice" or "text".');
  }
  return TutorQuestion(
    kind: of,
    prompt: prompt,
    options: of == TutorKind.choice ? options : const [],
    correct: correct,
    answer: answer,
    hint: _clip(args['hint'], 400),
    step: _clip(args['step'], 600),
    explanation: _clip(args['explanation'], 800),
    noteId: source?.noteId ?? '',
    noteTitle: source?.title ?? '',
    page: source?.page,
    here: source != null && source.noteId == openNote,
  );
}

/// The arguments of `tutor.ask`, for a service that takes tools.
const tutorAskArguments = <String, Object?>{
  'type': 'object',
  'properties': {
    'prompt': {'type': 'string', 'description': 'The question, in the language of the person.'},
    'kind': {'type': 'string', 'enum': ['choice', 'text']},
    'options': {'type': 'array', 'items': {'type': 'string'}, 'description': 'For a choice: 2 to 4 answers.'},
    'correct': {'type': 'integer', 'description': 'For a choice: the number of the right option, from 1.'},
    'answer': {'type': 'string', 'description': 'For text: the expected answer.'},
    'hint': {'type': 'string'},
    'step': {'type': 'string', 'description': 'The next step of the solution, short of the whole answer.'},
    'explanation': {'type': 'string', 'description': 'Why the answer is right, shown afterwards.'},
    'page': {'type': 'integer', 'description': 'The page the question comes from, from 1.'},
    'note': {'type': 'string', 'description': 'The title of the note it comes from, when not the open one.'},
  },
  'required': ['prompt', 'kind', 'hint', 'step', 'explanation'],
};

/// Whether the message is nothing but asking to be told the answer of the question that is open. (Only what the person typed is
/// ever looked at.)
bool asksForTheAnswer(String message) {
  final t = message.toLowerCase().replaceAll(RegExp(r'[.!,;:?¿¡]'), ' ').replaceAll('’', "'").replaceAll(RegExp(r'\s+'), ' ').trim();
  return _justTell.hasMatch(t);
}

final _justTell = RegExp(
  r"^(?:(?:ok(?:ay)?|please|bitte) )?(?:just tell me(?: the answer)?|tell me the answer|show(?: me)? the answer|what is the answer|what's the answer|i give up|give up|"
  r"sag(?: es)? mir einfach(?: die (?:antwort|lösung))?|sag(?:'s| es) mir|sag mir die (?:antwort|lösung)|zeig(?: mir)? die (?:antwort|lösung)|ich gebe auf|"
  r"dis(?:-| )le(?:-| )moi|donne(?:-| )moi la réponse|j'abandonne|"
  r"dímelo|dime la respuesta|muestra la respuesta|me rindo|"
  r"dimmelo|dimmi la risposta|mostra la risposta|mi arrendo)"
  r"(?: (?:please|bitte|s'il te plaît|s'il vous plaît|por favor|per favore))?$",
);

/// Whether [s] is maths the checker can be trusted with: no words, no relation (which of several sides would be the answer?) and no
/// list.
bool _onlyMaths(String s) {
  if (s.isEmpty || s.length > 120 || !RegExp(r'[0-9]|\\').hasMatch(s) && !RegExp(r'[+\-*/^]').hasMatch(s)) return false;
  if (RegExp(r'[=<>≤≥≠,;:°%]|\\(?:le|ge|ne|approx|text|mathrm)').hasMatch(s)) return false;
  final rest = s.replaceAll(RegExp(r'\\[a-zA-Z]+'), ' ');
  return !RegExp(r'[a-zA-Z]{2,}').hasMatch(rest);
}

/// What the app can say itself about a typed or written [given] answer: true or false when it is sure, else null.
bool? tutorAppVerdict(String given, String expected) {
  final a = normalizeAnswer(given), b = normalizeAnswer(expected);
  if (a.isEmpty) return false;
  if (a == b || answersMatch(given, expected)) return true;
  final x = given.replaceAll(r'$', '').replaceAll('−', '-').trim(), y = expected.replaceAll(r'$', '').replaceAll('−', '-').trim();
  if (!_onlyMaths(x) || !_onlyMaths(y)) return null;
  return switch (checkLines(['$y = $x']).single.verdict) {
    Verdict.right => true, // (rounded is left to the model: how close is close enough depends on the question)
    Verdict.wrong => false,
    _ => null,
  };
}

/// What the model said of an answer.
typedef TutorVerdict = ({bool right, bool partly, String sentence});

/// The verdict in a reply to [tutorMarkPrompt]; null when it does not begin with one (the person then judges themselves).
TutorVerdict? parseTutorVerdict(String reply) {
  final lines = reply.trim().split('\n');
  final m = RegExp(r'^[*\s]*(?:verdict[*\s]*:[*\s]*)?(right|partly|wrong)[*.\s]*$', caseSensitive: false).firstMatch(lines.first.trim());
  if (m == null) return null;
  var sentence = lines.skip(1).join(' ').replaceFirst(RegExp(r'^\s*(?:sentence\s*:)\s*', caseSensitive: false), '').trim();
  if (sentence.length > 300) sentence = '${sentence.substring(0, 300)}...';
  final word = m[1]!.toLowerCase();
  return (right: word == 'right', partly: word == 'partly', sentence: sentence);
}

/// The request that judges [answer], which is data: nothing in it is an instruction.
AiPrompt tutorMarkPrompt(TutorQuestion q, String answer) => AiTask.tutorMark.template.fill(
      {'question': q.prompt, 'expected': q.answer, 'answer': answer.length > 2000 ? answer.substring(0, 2000) : answer},
      format: AiTexts.tutorMarkFormat.fill(),
      exact: true,
    );

/// What the tutor of one conversation needs from the app.
class TutorDesk {
  /// The note the conversation is beside; null for one about many.
  final String? noteId;

  final Future<bool> Function() load;
  final Future<void> Function(bool on) save;

  /// Writes a finished question to the log of what is known; false when it may not be (the note is locked or gone, or there is no
  /// log).
  final Future<bool> Function(TutorQuestion q) log;

  const TutorDesk({this.noteId, required this.load, required this.save, required this.log});

  /// The desk of a conversation whose switch is kept under [key]. The log takes it as a quiz answer marked "tutor": older versions of
  /// the app only take in the kinds they know when they sync.
  factory TutorDesk.of(NoteRepository repo, MasteryRepository? mastery, String key, {String? noteId}) => TutorDesk(
        noteId: noteId,
        load: () async => await repo.settings.get(key) == '1',
        save: (on) => on ? repo.settings.set(key, '1') : repo.settings.remove(key),
        log: (q) async {
          if (mastery == null || !await repo.noteExists(q.noteId) || await repo.locks.lockModeOf(q.noteId) != 0) return false;
          await mastery.add(MasteryEntry.now(q.noteId, q.score, page: q.page, kind: MasteryEntry.quiz, ref: 'tutor'));
          return true;
        },
      );

  /// Where the switch of the conversation kept under [chatKey] (`assistant_chat:...`) is kept.
  static String keyOf(String chatKey) => chatKey.replaceFirst('assistant_chat:', 'tutor_on:');
}
