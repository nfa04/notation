part of 'assistant_chat.dart';

/// The tutor: the switch, the question a turn asks, and what the person does with it on its card.
extension AssistantTutor on AssistantChat {
  /// Whether the tutor can be switched on here.
  bool get canTutor => tutorDesk != null;

  bool get tutor => _tutor;

  set tutor(bool on) {
    if (tutorDesk == null || on == _tutor) return;
    _tutor = on;
    _tutorChosen = true;
    unawaited(tutorDesk!.save(on).catchError((Object e) => debugPrint('whether the tutor is on could not be kept: $e')));
    _notify();
  }

  Future<void> _readTutor() async {
    final desk = tutorDesk;
    if (desk == null || _tutorChosen) return;
    try {
      final on = await desk.load();
      if (on != _tutor && !_tutorChosen) {
        _tutor = on;
        _notify();
      }
    } catch (e) {
      debugPrint('reading whether the tutor is on failed: $e');
    }
  }

  /// The message with the one question that can be answered now: the newest, unless it is over.
  ChatMessage? get openQuestion {
    final m = messages.where((m) => m.tutor != null).lastOrNull;
    return m == null || m.tutor!.over ? null : m;
  }

  /// Whether the answer under [m] is being judged.
  bool marking(ChatMessage m) => identical(_marking, m);

  bool _answerable(ChatMessage m) => identical(openQuestion, m) && !_busy && _marking == null;

  /// Judges the [choice] (from 0) or the [text] the person gave.
  Future<void> answerQuestion(ChatMessage m, {int? choice, String? text}) async {
    final q = m.tutor;
    if (q == null || !_answerable(m)) return;
    if (q.kind == TutorKind.choice) {
      if (choice == null || choice < 0 || choice >= q.options.length) return;
      q.judged(q.options[choice], right: choice == q.correct);
      await _afterAnswer(q);
      return;
    }
    final given = text?.trim() ?? '';
    if (given.isEmpty) return;
    final sure = tutorAppVerdict(given, q.answer);
    if (sure != null) {
      q.judged(given, right: sure);
      await _afterAnswer(q);
      return;
    }
    _marking = m;
    final cancel = _markCancel = AiCancel();
    _notify();
    TutorVerdict? verdict;
    try {
      verdict = parseTutorVerdict(await ai.generate(tutorMarkPrompt(q, given), maxTokens: 300, cancel: cancel, whole: false));
    } catch (e) {
      debugPrint('the answer could not be judged: $e');
    }
    if (identical(_markCancel, cancel)) {
      _marking = null;
      _markCancel = null;
    }
    // (stopped, revealed, cleared or put away while the model thought)
    if (_disposed || cancel.cancelled || q.over || !messages.contains(m)) {
      _notify();
      return;
    }
    if (verdict == null) {
      q
        ..said = given
        ..selfCheck = true;
      await _afterAnswer(q);
      return;
    }
    q.judged(given, right: verdict.right, partly: verdict.partly, feedback: verdict.sentence);
    await _afterAnswer(q);
  }

  /// The person compares for themselves (writing that cannot be read).
  void compareMyself(ChatMessage m) {
    final q = m.tutor;
    if (q == null || !_answerable(m)) return;
    q
      ..said = ''
      ..selfCheck = true;
    _afterAnswer(q);
  }

  /// What the person says of their own answer, once the expected one is shown: the answer was seen, so "wrong" ends it.
  Future<void> selfMark(ChatMessage m, bool right) async {
    final q = m.tutor;
    if (q == null || !q.selfCheck || !_answerable(m)) return;
    q.judged(q.said, right: right);
    if (!right) q.state = TutorState.revealed;
    await _afterAnswer(q);
  }

  void hintQuestion(ChatMessage m) {
    final q = m.tutor;
    if (q == null || !_answerable(m)) return;
    q.showHint();
    _afterAnswer(q);
  }

  void stepQuestion(ChatMessage m) {
    final q = m.tutor;
    if (q == null || !_answerable(m)) return;
    q.showStep();
    _afterAnswer(q);
  }

  /// Gives the answer: the question then counts as not known.
  Future<void> revealQuestion(ChatMessage m) async {
    final q = m.tutor;
    if (q == null || !identical(openQuestion, m) || _busy) return;
    stopMarking();
    q.reveal();
    await _afterAnswer(q);
  }

  void stopMarking() {
    if (_marking == null) return;
    _markCancel?.cancel();
    _marking = null;
    _markCancel = null;
    _notify();
  }

  /// Keeps what changed; a question that is over is written down, once.
  Future<void> _afterAnswer(TutorQuestion q) async {
    final log = q.over && !q.logged && q.noteId.isNotEmpty;
    if (q.over) q.logged = true;
    _keepChat();
    _notify();
    if (!log || tutorDesk == null) return;
    try {
      if (await tutorDesk!.log(q)) {
        q.counted = true;
        _keepChat();
        _notify();
      }
    } catch (e) {
      debugPrint('what the answer showed could not be kept: $e');
    }
  }

  /// A message typed in the field that is an answer to the open question, or asks for it: what the card then does; null when it is
  /// a message like any other. Known at once, without waiting: a message is added, and the chat busy, before [AssistantChat.ask] returns.
  Future<void>? _takenAsAnswer(String raw) {
    final m = openQuestion;
    if (!_tutor || m == null || !_answerable(m)) return null;
    final q = m.tutor!;
    if (asksForTheAnswer(raw)) {
      return revealQuestion(m);
    }
    if (q.kind == TutorKind.choice) {
      final number = int.tryParse(raw);
      final at = number != null ? number - 1 : q.options.indexWhere((o) => normalizeAnswer(o) == normalizeAnswer(raw));
      if (at < 0 || at >= q.options.length) return null;
      return answerQuestion(m, choice: at);
    }
    if (normalizeAnswer(raw) != normalizeAnswer(q.answer)) return null;
    return answerQuestion(m, text: raw);
  }

  // ---- the turn

  /// The tool that asks; it is not run as the others are (see [_askQuestion]).
  AgentTool _askTool({required bool choiceOnly}) => AgentTool(
        name: 'tutor.ask',
        usage: choiceOnly
            ? 'tutor.ask {"prompt","kind":"choice","options","correct","hint","step","explanation","page"?} : ${AiTexts.tutorAskDoes.fill()}'
            : 'tutor.ask {"prompt","kind","options"?,"correct"?,"answer"?,"hint","step","explanation","page"?,"note"?} : ${AiTexts.tutorAskDoes.fill()}',
        parameters: tutorAskArguments,
        describe: (args) => AgentAction(tr('Ask a question')),
        run: (api, args) async => '',
      );

  /// Puts the question of a call under [answer]; what the model is told when it cannot be asked, else null. [seen]: what else was
  /// read for this turn (results of tools), where its marks count as given.
  String? _askQuestion(ChatMessage answer, Map<String, Object?> args, {required bool choiceOnly, String seen = ''}) {
    if (answer.tutor != null) return 'A question is asked already: wait for the person.';
    _notePlaces(answer, seen);
    try {
      final source = tutorSource(args, [..._places], openNote: tutorDesk?.noteId, marks: answer.known);
      answer.tutor = tutorQuestionFrom(args, source: source, openNote: tutorDesk?.noteId, choiceOnly: choiceOnly);
    } on ExtensionError catch (e) {
      return e.message;
    }
    _notify();
    return null;
  }

  /// The places whose text the model was given: the marks that stand in what was read.
  void _notePlaces(ChatMessage answer, [String seen = '']) {
    final read = '${answer.given}\n$seen';
    final here = tutorDesk?.noteId;
    for (final k in answer.known) {
      if (!read.contains('[${k.mark}]') && !read.contains('[${k.mark} image]')) continue;
      final id = k.noteId.isEmpty ? here : k.noteId;
      if (id == null || id.isEmpty) continue;
      _places.add((noteId: id, title: k.noteId.isEmpty ? (whereAmI?.call().title ?? '') : k.title, page: k.page));
    }
  }

  /// What the person's tutor knows of them, for this request; empty when there is nothing or it cannot be read. The notes it names
  /// count as drawn on: the answer is put away when one of them is locked.
  Future<String> _studentNote() async {
    try {
      final known = await studentContext?.call();
      if (known == null || known.text.trim().isEmpty) return '';
      _gave.addAll(known.noteIds);
      return known.text.trim();
    } catch (e) {
      debugPrint('what the tutor knows could not be read: $e');
      return '';
    }
  }

  /// [passages] with what is known of the student after them.
  String _withStudent(String passages) => _studentText.isEmpty ? passages : '$passages\n\n$_studentText';

  /// For a model that is given no tools: the tutor and how to ask, after the standing instructions.
  AiPrompt _tutorPrompt(AiPrompt prompt) => !_tutoring
      ? prompt
      : AiPrompt(
          system: [
            prompt.system,
            AiTexts.tutorRole.fill(),
            '${AiTexts.askCall.fill({'example': '{"name":"tutor.ask","args":{"prompt":"...","kind":"choice","options":["...","..."],"correct":1,"hint":"...","step":"...","explanation":"...","page":1}}'})}\n\nTools:\n- ${_askTool(choiceOnly: true).usage}',
          ].join('\n\n'),
          user: prompt.user,
          history: prompt.history,
          images: prompt.images,
          exact: prompt.exact,
        );

  /// Takes the question out of an answer that was written as text.
  void _takeWrittenQuestion(ChatMessage answer) {
    if (!_tutoring || answer.failed) return;
    final calls = parseToolCalls(answer.text);
    if (calls.isEmpty) return;
    final call = calls.where((c) => c.name == 'tutor.ask').firstOrNull;
    final refused = call == null ? '' : _askQuestion(answer, call.args, choiceOnly: true);
    answer.text = visibleAnswer(answer.text.replaceAll('```', ''));
    if (answer.text.startsWith('{')) answer.text = '';
    if (answer.text.isEmpty && (call == null || refused != null)) {
      answer.text = tr('The model gave no answer.');
      answer.failed = true;
    }
  }
}
