/// The tools of the assistant that make study material ([StudyMakers]). For the assistant only: they are not in `agentTools`, so neither
/// extensions nor agents from outside have them. Which notes a call may name is kept here, not by what the model is told.
library;

import '../extensions/extension_host.dart';
import '../extensions/extension_manifest.dart';
import '../l10n/language.dart';
import 'ai_texts.dart';
import 'note_agent.dart';
import 'study_makers.dart';
import 'text_provider.dart';

/// A tool that makes something and says what ([Made]), so that the conversation can keep it and take it back.
class MakerTool extends AgentTool {
  final Future<Made> Function(Map<String, Object?> args) make;

  MakerTool({required super.name, required super.usage, super.parameters, super.permission, super.permissionOf, super.question, required super.describe, required this.make})
      : super(run: (api, args) async => (await make(args)).text);
}

const quizMakeDoes = 'writes a multiple-choice quiz about notes and keeps it. "notes": their ids (default: the open note, or the sources of this conversation). '
    'Use it when the user asks for a quiz to practise with.';
const examMakeDoes = 'writes a practice exam with model answers from notes; it starts when the user opens it. "notes": their ids (default as for quiz.make).';
const cardsMakeDoes = 'writes flashcards from the whole text of notes and keeps them for review. "notes": their ids (default as for quiz.make). '
    'For cards you write yourself from what was said, use cards.add.';
const noteMakeDoes = 'makes a summary or a study guide of notes and keeps it beside them; the text of a note is not changed, and one that is there already stays. '
    '"kind": "summary" or "guide"; "notes": their ids (default as for quiz.make).';
const studyWeakDoes = 'the places of notes the user remembers worst, from their cards and quizzes. Reads only. "notes": their ids (default as for quiz.make).';
const studyProposeDoes = 'proposes study sessions until an exam: for the study plan of these notes, or a new one for the exam on "day" (like 2026-12-24). '
    'Nothing is written; the user looks at the proposal and approves it.';

const _notes = {'type': 'array', 'items': {'type': 'string'}, 'description': 'The ids of the notes (from notes.search). Left out: the open note, or the sources of the conversation.'};

Map<String, Object?> _schema(Map<String, Object?> properties, [List<String> required = const []]) => {'type': 'object', 'properties': properties, if (required.isNotEmpty) 'required': required};

final quizMakeArguments = _schema({
  'notes': _notes,
  'count': {'type': 'integer', 'description': 'How many questions (1 to 30, default 8).'},
  'title': {'type': 'string', 'description': 'A short name for it.'},
});
final examMakeArguments = _schema({
  'notes': _notes,
  'count': {'type': 'integer', 'description': 'How many questions (2 to 20, default 5, or one for each note when there are more).'},
  'minutes': {'type': 'integer', 'description': 'The time for it in minutes (1 to 180, default two for each question).'},
  'title': {'type': 'string', 'description': 'A short name for it.'},
});
final cardsMakeArguments = _schema({
  'notes': _notes,
  'count': {'type': 'integer', 'description': 'How many cards (1 to 30, default 8).'},
});
final noteMakeArguments = _schema({
  'kind': {'type': 'string', 'enum': ['summary', 'guide'], 'description': 'What to make.'},
  'notes': _notes,
}, ['kind']);
final studyWeakArguments = _schema({'notes': _notes});
final studyProposeArguments = _schema({
  'notes': _notes,
  'day': {'type': 'string', 'description': 'The day of the exam, like 2026-12-24; needed when there is no plan for these notes.'},
  'minutes': {'type': 'integer', 'description': 'At most this many minutes of study a day, for a new plan.'},
  'title': {'type': 'string', 'description': 'The name of the exam, for a new plan.'},
});

/// The tools over [makers]. [mayUseRecall] is the switch "Let the tutor use this": off, what is known of the person goes to no model.
/// [sources] are the notes the conversation may use as it is now; [openNote] the note that is open beside it.
/// [cancel] stops what is under way, [onProgress] says what is being done.
List<MakerTool> makerTools(StudyMakers makers, {required Set<String> Function() sources, required Future<bool> Function() mayUseRecall, String? openNote, AiCancel? cancel, void Function(String line)? onProgress}) {
  /// The notes a call is about. Every one it names has to be one of the sources.
  Set<String> targets(Map<String, Object?> args) {
    final allowed = sources();
    final given = args['notes'];
    if (given == null || (given is List && given.isEmpty)) {
      if (allowed.isEmpty) throw ExtensionError('None of the sources of this conversation can be used.');
      return allowed;
    }
    if (given is! List || given.any((n) => n is! String || n.isEmpty)) throw ExtensionError('"notes" has to be a list of note ids.');
    final ids = {...given.cast<String>()};
    if (!allowed.containsAll(ids)) throw ExtensionError('That note is not one of the sources chosen for this conversation.');
    return ids;
  }

  // (whether it reaches beyond the open note; asked before the arguments are checked, so it must not fail)
  bool beyond(Map<String, Object?> args) {
    final given = args['notes'];
    final ids = given is List && given.isNotEmpty ? given : sources().toList();
    return ids.any((id) => id != openNote);
  }

  int? number(Map<String, Object?> args, String key, int min, int max) {
    final v = args[key];
    if (v == null) return null;
    final n = v is num ? v : num.tryParse('$v'.trim());
    if (n == null || n != n.roundToDouble() || n < min || n > max) throw ExtensionError('"$key" has to be a whole number from $min to $max.');
    return n.toInt();
  }

  String? title(Map<String, Object?> args) {
    final v = args['title'];
    if (v == null || v == '') return null;
    if (v is! String || v.length > MakerCall.maxTitle) throw ExtensionError('"title" has to be a short text.');
    return v.trim().isEmpty ? null : v.trim();
  }

  MakerCall call(MakerKind kind, Map<String, Object?> args) {
    final day = args['day'];
    final when = day == null || day == '' ? null : MakerCall.parseDay(day);
    if (when == null && day != null && day != '') throw ExtensionError('"day" has to be a day like 2026-12-24.');
    // (too many to take them all, and which ones is not for the order of a list to say)
    final unnamed = args['notes'] == null || (args['notes'] is List && (args['notes'] as List).isEmpty);
    if (unnamed && kind != MakerKind.weak && kind != MakerKind.sessions && sources().length > MakerCall.maxAtOnce) {
      throw ExtensionError('There are ${sources().length} notes here, too many to take them all: name the ones that are meant in "notes" (find them with notes.search).');
    }
    return MakerCall(
      kind: kind,
      noteIds: targets(args),
      count: number(args, 'count', kind == MakerKind.exam ? 2 : 1, kind == MakerKind.exam ? 20 : MakerCall.maxCount),
      minutes: number(args, 'minutes', 1, kind == MakerKind.exam ? 180 : MakerCall.maxMinutes),
      title: title(args),
      day: when,
    );
  }

  AgentAction said(MakerCall c, String summary) =>
      AgentAction(summary, c.noteIds.length == 1 && c.noteIds.single == openNote ? null : trCount(c.noteIds.length, '{n} note', '{n} notes'));

  MakerKind textKind(Map<String, Object?> args) => switch (args['kind']) {
        'summary' => MakerKind.summary,
        'guide' => MakerKind.guide,
        _ => throw ExtensionError('"kind" has to be "summary" or "guide".'),
      };

  MakerTool tool(String name, String form, String does, Map<String, Object?> parameters, MakerKind Function(Map<String, Object?>) kind, String Function(MakerCall) summary, {bool writes = true}) =>
      MakerTool(
        name: name,
        usage: '$name $form : $does',
        parameters: parameters,
        permission: writes ? ExtensionPermission.cardsAdd : null,
        permissionOf: name == 'study.propose' ? null : (args) => beyond(args) ? ExtensionPermission.notesReadAll : (writes ? ExtensionPermission.cardsAdd : null),
        question: writes ? () => tr('The assistant asks to make study material from this note.') : null,
        describe: (args) {
          final c = call(kind(args), args);
          return said(c, summary(c));
        },
        make: (args) async {
          final c = call(kind(args), args);
          if (c.kind == MakerKind.weak && !await mayUseRecall()) return Made(kind: MadeKind.weak, text: AiTexts.studyWeakOff.text);
          return makers.make(c, cancel: cancel, onProgress: onProgress);
        },
      );

  return [
    tool('quiz.make', '{"notes"?, "count"?, "title"?}', quizMakeDoes, quizMakeArguments, (_) => MakerKind.quiz, (_) => tr('Make a quiz')),
    tool('exam.make', '{"notes"?, "count"?, "minutes"?, "title"?}', examMakeDoes, examMakeArguments, (_) => MakerKind.exam, (_) => tr('Make a practice exam')),
    tool('cards.make', '{"notes"?, "count"?}', cardsMakeDoes, cardsMakeArguments, (_) => MakerKind.cards, (_) => tr('Make flashcards')),
    tool('note.make', '{"kind", "notes"?}', noteMakeDoes, noteMakeArguments, textKind, (c) => c.kind == MakerKind.summary ? tr('Write a summary') : tr('Write a study guide')),
    tool('study.weak', '{"notes"?}', studyWeakDoes, studyWeakArguments, (_) => MakerKind.weak, (_) => tr('Find your weak places'), writes: false),
    tool('study.propose', '{"notes"?, "day"?, "minutes"?, "title"?}', studyProposeDoes, studyProposeArguments, (_) => MakerKind.sessions, (_) => tr('Propose study sessions'), writes: false),
  ];
}

/// What the person can change of these tools in the settings (see `agentToolTexts`).
List<(String, String, Map<String, Object?>)> get makerToolTexts => [
      ('quiz.make', quizMakeDoes, quizMakeArguments),
      ('exam.make', examMakeDoes, examMakeArguments),
      ('cards.make', cardsMakeDoes, cardsMakeArguments),
      ('note.make', noteMakeDoes, noteMakeArguments),
      ('study.weak', studyWeakDoes, studyWeakArguments),
      ('study.propose', studyProposeDoes, studyProposeArguments),
    ];
