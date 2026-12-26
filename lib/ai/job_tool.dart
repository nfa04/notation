part of 'assistant_chat.dart';

// `job.plan`: the model lists the steps of a piece of work, each one of the fixed makers, and the app runs them (see JobRunner). The
// model only chooses the steps and their arguments. What it names is held to the sources of the conversation here, by the app.

const jobPlanName = 'job.plan';

const _fewestSteps = 2, _mostSteps = 8, _mostNotes = 50, _longest = 120;

final jobPlanArguments = <String, Object?>{
  'type': 'object',
  'properties': {
    'title': {'type': 'string', 'description': 'What the work is, in a few words.'},
    'steps': {
      'type': 'array',
      'description': '$_fewestSteps to $_mostSteps steps, in their order.',
      'items': {
        'type': 'object',
        'properties': {
          'make': {'type': 'string', 'enum': [for (final k in MakerKind.values) k.name]},
          'notes': {'type': 'array', 'items': {'type': 'string'}, 'description': 'The ids of the notes; left out: the open note, or the sources of the chat.'},
          'count': {'type': 'integer', 'description': 'How many questions or flashcards.'},
          'minutes': {'type': 'integer', 'description': 'How long a practice exam takes.'},
          'day': {'type': 'string', 'description': 'The day of the exam, like 2027-01-31.'},
          'label': {'type': 'string', 'description': 'The step, in the language of the person.'},
        },
        'required': ['make', 'label'],
      },
    },
  },
  'required': ['title', 'steps'],
};

/// The job a call of `job.plan` asks for. [allowed]: the notes of the conversation, none other may be named. [fallback]: those of a
/// step that names none. Fails with [ExtensionError] when it cannot be done.
({String title, List<JobStep> steps}) parseJobPlan(Map<String, Object?> args, {required Set<String> allowed, required Set<String> fallback}) {
  String words(Object? v) {
    final s = v is String ? v.replaceAll(RegExp(r'\s+'), ' ').trim() : '';
    return s.length > _longest ? s.substring(0, _longest) : s;
  }

  int? number(Map<Object?, Object?> step, String key, int most) {
    final v = step[key];
    if (v == null) return null;
    final n = v is num ? v : num.tryParse('$v'.trim());
    if (n == null || n != n.roundToDouble() || n < 1 || n > most) throw ExtensionError('"$key" has to be a whole number from 1 to $most.');
    return n.toInt();
  }

  final list = args['steps'];
  if (list is! List || list.length < _fewestSteps || list.length > _mostSteps) {
    throw ExtensionError('"steps" has to be a list of $_fewestSteps to $_mostSteps steps. For a single thing, make it with its own tool.');
  }
  final steps = <JobStep>[];
  for (final step in list) {
    if (step is! Map) throw ExtensionError('Each step needs "make" and "label".');
    final kind = MakerKind.values.where((k) => k.name == '${step['make']}'.trim()).firstOrNull;
    if (kind == null) throw ExtensionError('There is no "${step['make']}" to make. There are: ${MakerKind.values.map((k) => k.name).join(', ')}.');
    final named = step['notes'];
    if (named != null && named is! List) throw ExtensionError('"notes" has to be a list of ids of notes.');
    var notes = {for (final n in (named as List?) ?? const []) '$n'.trim()}..remove('');
    if (notes.any((n) => !allowed.contains(n))) throw ExtensionError('A note of that step is not one of the sources chosen for this conversation.');
    if (notes.isEmpty) notes = fallback;
    if (notes.isEmpty) throw ExtensionError('Say in "notes" which notes each step is about.');
    if (notes.length > _mostNotes) throw ExtensionError('A step can be about $_mostNotes notes at most: name them in "notes".');
    DateTime? day;
    if (step['day'] != null) {
      final text = '${step['day']}'.trim();
      day = RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text) ? DateTime.tryParse(text) : null;
      if (day == null) throw ExtensionError('"day" has to be a day like 2027-01-31.');
    }
    steps.add(JobStep(
      MakerCall(kind: kind, noteIds: notes, count: number(step, 'count', MakerCall.maxCount), minutes: number(step, 'minutes', MakerCall.maxMinutes), day: day),
      label: words(step['label']),
    ));
  }
  return (title: words(args['title']), steps: steps);
}

extension AssistantJobs on AssistantChat {
  /// The note that is open beside the conversation; null: none.
  String? get _openNote => scoping?.here ?? openNote ?? tutorDesk?.noteId;

  ({String title, List<JobStep> steps}) _plan(Map<String, Object?> args, Set<String> allowed) {
    final here = _openNote;
    return parseJobPlan(args, allowed: allowed, fallback: here != null && allowed.contains(here) ? {here} : allowed);
  }

  /// The notes the words of [answer] may come from: what it was given and will be said to draw on (see the end of the turn), the open
  /// note, and what the earlier answers that were given along drew on. A job's title and labels are kept from them when locked.
  Set<String> _wordsOf(ChatMessage answer) {
    final at = messages.indexOf(answer);
    return {
      ?_openNote,
      ..._gave,
      ..._askedOf,
      for (final s in answer.sources) s.noteId,
      for (final k in answer.known) if (k.noteId.isNotEmpty) k.noteId,
      for (final m in messages.take(at < 0 ? 0 : at).toList().reversed.take(AssistantChat._historyMessages)) ...?m.drew,
    };
  }

  /// Offered in a turn that may change things, to the assistant only.
  AgentTool _jobTool(ChatMessage answer, Set<String> Function() sources) => AgentTool(
        name: jobPlanName,
        usage: 'job.plan {"title", "steps": [{"make", "notes"?, "count"?, "minutes"?, "day"?, "label"}]} : ${AiTexts.jobPlanDoes.fill()}',
        parameters: jobPlanArguments,
        // (reading other notes than the open one counts as it does for each step on its own)
        permissionOf: (args) => _plan(args, sources()).steps.any((s) => s.call.noteIds.any((n) => n != _openNote)) ? ExtensionPermission.notesReadAll : ExtensionPermission.cardsAdd,
        describe: (args) {
          final plan = _plan(args, sources());
          return AgentAction(
            tr('Work through {n} steps', {'n': plan.steps.length}),
            // (what the app will do, in its own words, before the words of the model)
            [for (final (i, s) in plan.steps.indexed) '${i + 1}. ${makerName(s.call.kind)} (${tr('notes: {n}', {'n': s.call.noteIds.length})}): ${s.label}'].join('\n'),
          );
        },
        run: (api, args) async {
          final runner = jobs;
          if (runner == null || answer.job != null || _planning) throw ExtensionError('There is a job for this request already.');
          final plan = _plan(args, sources());
          final job = StudyJob(id: 'job-${DateTime.now().microsecondsSinceEpoch}', title: plan.title, steps: plan.steps, startedAt: DateTime.now(), chatNoteId: _openNote, drew: _wordsOf(answer));
          _planning = true;
          try {
            // (the steps read the note from the database)
            await saveOpenNote?.call();
            if (!await runner.start(job)) throw ExtensionError('The job could not be started.');
          } finally {
            _planning = false;
          }
          // (only now is there a job to point at; the answer draws on its notes: it is put away when one is locked)
          answer.job = job.id;
          _gave.addAll(job.noteIds);
          return 'The job runs by itself now. Say nothing more.';
        },
      );

  /// Whether the card with the steps is shown first: always when the model started on its own, else only for notes beyond the open one,
  /// by the rule for reading those.
  bool _jobNeedsLeave(_Turn turn, ExtensionPermission? permission) => !turn.directly || (permission == ExtensionPermission.notesReadAll && !_covered(permission!));
}
