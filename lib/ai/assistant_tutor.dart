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

  /// [passages] with what is known of the student after them, and that the message goes on from what was said, when something was, and
  /// in which language to answer (said last, since a model tends to take that of the note it has just read).
  /// [note] is the text of the note that may be written into: its language is named too when it is another one.
  String _withStudent(String passages, {String note = ''}) => [passages, if (_studentText.isNotEmpty) _studentText, if (_followsChat) AiTexts.chatAbove.fill(), ?_latestAnswer, ?_aboutMyQuestion, if (_ofChatOnly && !onlyHere(messages.where((m) => m.fromUser).lastOrNull?.text ?? '') && !disagrees(messages.where((m) => m.fromUser).lastOrNull?.text ?? '') && !notUnderstood(messages.where((m) => m.fromUser).lastOrNull?.text ?? '') && !hadThat(messages.where((m) => m.fromUser).lastOrNull?.text ?? '')) AiTexts.otherFormHere.fill(), if (messages.where((m) => m.fromUser).lastOrNull?.text case final said? when _followsChat && !_tutoring && notUnderstood(said)) AiTexts.notClear.fill(), if ((messages.where((m) => m.fromUser).lastOrNull?.text, _lastQuestion) case (final said?, final asked?) when yesBut(said) && acceptsChange(said, asked)) AiTexts.yesBut.fill(), if (messages.where((m) => m.fromUser).lastOrNull?.text case final said? when _followsChat && !_lastChangedNote && hadThat(said)) AiTexts.hadThat.fill(), if (messages.where((m) => m.fromUser).lastOrNull?.text case final said? when _followsChat && _aboutMyQuestion == null && goesFurther(said) && !asksOwnDate(said)) AiTexts.askedFurther.fill(), if (asksIfStillTrue(messages.where((m) => m.fromUser).lastOrNull?.text ?? '')) AiTexts.beyondNote.fill(), if (messages.where((m) => m.fromUser).lastOrNull?.text case final said? when _followsChat && !_lastChangedNote && disagrees(said)) AiTexts.disagreed.fill(), if (messages.where((m) => m.fromUser).lastOrNull?.text case final said? when asksOtherWay(said)) AiTexts.otherWay.fill(), if (messages.where((m) => m.fromUser).lastOrNull?.text case final said? when asksOwnDate(said)) AiTexts.ownDate.fill(), if (messages.where((m) => m.fromUser).lastOrNull?.text case final said? when !_tutoring && asksWhy(said)) AiTexts.theReason.fill(), if (note.isEmpty && mayEdit && !_tutoring && !_justAsked && !_ofChatOnly && tellsFact(messages.where((m) => m.fromUser).lastOrNull?.text ?? '')) AiTexts.toldFact.fill(), if (messages.where((m) => m.fromUser).lastOrNull?.text case final said? when asksToCalculate(said) || asksToCheck(said)) AiTexts.rightFormula.fill(), if (_lastChangedNote) AiTexts.noteChanged.fill(), ..._aboutRequest(note), ..._aboutApp, _answerIn, ?_writeIn(note)].join('\n\n');

  /// How the answer before this request begins, when the request points back to it ("write that down"): after a change of subject a model
  /// may take an older one. Null when there is none, or none that may be shown.
  String? get _latestAnswer {
    if (!_followsChat) return null;
    final said = messages.where((m) => m.fromUser).lastOrNull?.text ?? '';
    final answers = [for (final m in messages) if (!m.fromUser) m];
    if (answers.length < 2 || !pointsBack(said)) return null;
    final last = answers[answers.length - 2];
    if (last.hidden != null || last.failed) return null;
    final text = last.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length < 20 ? null : AiTexts.latestAnswer.fill({'answer': text.length > 160 ? '${text.substring(0, 160)}...' : text});
  }

  /// Which tool knows what is asked for, where models answer without it.
  List<String> get _aboutApp {
    final said = messages.where((m) => m.fromUser).lastOrNull?.text ?? '';
    if (agent == null || !ai.canCallTools || _textCalls) return const [];
    return [
      if (makers != null && asksOwnWeakness(said)) AiTexts.ownWeak.fill(),
      if (_reading == null && !_tutoring && wantsBack(said))
        if ([for (final m in messages.reversed.where((m) => !m.fromUser).skip(1).take(1)) for (final s in m.steps) if (s.state == AgentStepState.done && s.tool?.name == 'notes.trash') '${s.action.summary} (id ${s.args['id']})'] case final away when away.isNotEmpty)
          AiTexts.bringBack.fill({'notes': away.join('; ')}),
      // (only in a turn that has these tools)
      if (_reading == null && !_tutoring && messages.last.edit != null)
        if (toLookUp(said, const {}) case final about?) AiTexts.lookUp.fill({'what': about.what, 'tools': about.tools.join(', ')}),
      if (_reading == null && !_tutoring && asksHowInApp(said)) AiTexts.howInApp.fill(),
      if (openNote != null && _reading == null && asksToCheckWork(said)) AiTexts.checkOwnWork.fill(),
    ];
  }

  /// What this very request needs to be done right, where models go wrong without it. Only about a note that may be written into ([note]).
  List<String> _aboutRequest(String note) {
    final said = messages.where((m) => m.fromUser).lastOrNull?.text ?? '';
    if (note.isEmpty) return const [];
    return [
      if (_aboutLastChange case final about?) about else if (asksForOrder(said)) AiTexts.inOrder.fill(),
      if (_lastChangedNote && asksForOtherForm(said)) AiTexts.otherForm.fill(),
      if (namesBetween(said)) AiTexts.betweenTwo.fill(),
      if (asksForSpelling(said)) AiTexts.everyWord.fill(),
      if (saysMixedUp(said)) AiTexts.bothWays.fill(),
      if (rescales(said)) AiTexts.rescale.fill(),
      if (openResult(said, note) case final line?) AiTexts.openResult.fill({'line': line}),
      if (tellsFact(said) && taskReported(said, note) == null) AiTexts.asItsLines.fill(),
      if (taskReported(said, note) case final task?) AiTexts.taskDone.fill({'task': task}),
      if (leavesSection(said)) if (_headingsOf(note) case final headings when headings.length > 1) AiTexts.rightSection.fill({'headings': headings.take(30).map((h) => '"$h"').join(', ')}),
      if (exceptedLine(said, note) case final line?) AiTexts.exceptionLine.fill({'line': line.length > 120 ? line.substring(0, 120) : line}) else if (namesException(said)) AiTexts.exception.fill(),
      if (note.contains(handwritingMark.trim()) && namesHandwriting(said)) AiTexts.inkStays.fill(),
    ];
  }

  static List<String> _headingsOf(String note) => [for (final m in RegExp(r'^#{2,6} +(.+)$', multiLine: true).allMatches(note)) m[1]!.trim()];

  /// What is to be done about the change the last answer made, when the person says that it was not wanted or meant for something else.
  String? get _aboutLastChange {
    final said = messages.where((m) => m.fromUser).lastOrNull?.text ?? '';
    if (!_lastChangedNote) {
      if (!meansOther(said)) return null;
      final asked = messages.lastIndexWhere((m) => m.fromUser), last = asked < 1 ? null : messages[asked - 1];
      const ones = {'notes.favorite', 'notes.move', 'notes.tag', 'notes.trash', 'tasks.complete', 'tasks.update', 'tasks.remove', 'reminders.update', 'reminders.remove'};
      final did = [for (final s in last?.steps ?? const <AgentStep>[]) if (s.state == AgentStepState.done && ones.contains(s.tool?.name)) '${s.action.summary} (${s.tool!.name} ${jsonEncode(s.args)})'];
      return did.isEmpty || last!.fromUser ? null : AiTexts.meantOtherOne.fill({'done': did.join('; ')});
    }
    if (_toMove(said) case final text?) return AiTexts.placeMeant.fill({'text': text});
    return rejectsChange(said) ? AiTexts.changeRejected.fill() : (meansOther(said) ? AiTexts.meantOther.fill() : keepsOld(said) && !_lastTookBack ? AiTexts.keepOld.fill() : (wantsBack(said) ? (_lastTookBack ? AiTexts.putBackMore : AiTexts.putBack).fill() : null));
  }

  /// Whether the answer before ended with a question: what the person says now answers it, and is no news for the note.
  bool get _justAsked => _lastQuestion != null;

  /// The question that the answer before ended with, null when it ended with none.
  String? get _lastQuestion {
    final answers = [for (final m in messages) if (!m.fromUser) m];
    if (answers.length < 2 || answers[answers.length - 2].failed || answers[answers.length - 2].hidden != null) return null;
    final text = answers[answers.length - 2].text.trimRight();
    if (!RegExp(r'\?\W*$').hasMatch(text)) return null;
    final question = text.split(RegExp(r'\n|(?<=[.!?:]) +(?=\S)')).lastWhere((s) => s.contains('?'), orElse: () => text).trim();
    return question.length > 300 ? question.substring(question.length - 300) : question;
  }

  /// What is said to a message that answers the assistant's own question, and asks or orders nothing itself.
  String? get _aboutMyQuestion {
    final said = messages.where((m) => m.fromUser).lastOrNull?.text ?? '';
    if (!_followsChat || _tutoring) return null;
    if (wantsNext(said)) {
      final asked = [for (final m in messages) if (!m.fromUser && !m.failed && m.hidden == null) for (final part in m.text.split(RegExp(r'\n|(?<=[.!?:]) +(?=\S)'))) if (part.trim().endsWith('?')) '"${part.trim()}"'];
      return asked.isEmpty ? null : AiTexts.quizNext.fill({'asked': asked.reversed.take(12).toList().reversed.join(', ')});
    }
    if (_lastQuestion case final question? when wantsHint(said)) return AiTexts.quizHint.fill({'question': question});
    return switch (_lastQuestion) { final question? when answersIt(said, question) => AiTexts.answersYou.fill({'question': question}), _ => null };
  }

  /// [user] with [request] at its end called what it is when it answers the assistant's own question: a model explains what is called a
  /// question, and does not say whether it is right.
  String _asAnswer(String user, String request) {
    if (_aboutMyQuestion == null || wantsNext(request) || wantsHint(request)) return user;
    for (final label in const ['Question: ', 'Request: ']) {
      if (user.endsWith('$label$request')) return '${user.substring(0, user.length - label.length - request.length)}Answer of the user: $request';
    }
    return user;
  }

  AiPrompt _named(AiPrompt p, String request) => AiPrompt(system: p.system, user: _asAnswer(p.user, request), history: p.history, exact: p.exact, noThinking: p.noThinking, images: p.images);

  /// Whether another form ("a bit friendlier") or one more ("another example") is wanted of an answer that stands in the conversation only.
  bool get _ofChatOnly {
    final answers = [for (final m in messages) if (!m.fromUser) m], said = messages.where((m) => m.fromUser).lastOrNull?.text ?? '';
    if (onlyHere(said)) return true;
    if (_lastQuestion case final asked? when acceptsChange(said, asked)) return false;
    if (answers.length > 1 && !_lastChangedNote && (disagrees(said) || notUnderstood(said) || hadThat(said))) return true;
    if (answers.length > 1 && !answers[answers.length - 2].acted && !answers[answers.length - 2].failed && !_lastChangedNote && aboutLastAnswer(said, answers[answers.length - 2].text)) return true;
    return answers.length > 1 && !answers[answers.length - 2].acted && !_lastChangedNote && !said.contains('?') && !asksForChange(said) && (asksForOtherForm(said) || wantsAnother(said));
  }

  /// Whether the open note has an open task that [said] reports as done, or a line left open for what [said] wants worked out.
  Future<bool> _hasTask(NoteAgent agent, String said) async {
    try {
      final note = '${(await agent.api.note())['text']}';
      return taskReported(said, note) != null || openResult(said, note) != null;
    } on ExtensionError {
      return false; // (no note is open)
    }
  }

  /// Whether all that the answer before did to the note was to take a request back.
  bool get _lastTookBack {
    final answers = [for (final m in messages) if (!m.fromUser) m];
    final did = answers.length < 2 ? const <AgentStep>[] : [for (final s in answers[answers.length - 2].steps) if (s.state == AgentStepState.done && (s.tool?.changesNote ?? false)) s];
    return did.isNotEmpty && did.every((s) => s.tool!.name == 'note.undo');
  }

  /// Whether the answer before the one that is being written changed the open note.
  bool get _lastChangedNote {
    final answers = [for (final m in messages) if (!m.fromUser) m];
    return answers.length > 1 && answers[answers.length - 2].steps.any((s) => s.state == AgentStepState.done && (s.tool?.changesNote ?? false));
  }

  /// What the answer before changed in the note, call by call.
  List<(String, Map<String, Object?>)> get _lastCalls {
    final answers = [for (final m in messages) if (!m.fromUser) m];
    return answers.length < 2 ? const [] : [for (final s in answers[answers.length - 2].steps) if (s.state == AgentStepState.done && (s.tool?.changesNote ?? false)) (s.tool!.name, s.args)];
  }

  /// The one text the answer before added to the note, when [said] names another place for it. Null when it did more than that, or none.
  String? _toMove(String said) {
    if (!namesOtherPlace(said)) return null;
    final answers = [for (final m in messages) if (!m.fromUser) m];
    if (answers.length < 2) return null;
    final did = [for (final s in answers[answers.length - 2].steps) if (s.state == AgentStepState.done && (s.tool?.changesNote ?? false)) s];
    final text = did.length == 1 && did.single.tool!.name == 'note.insertText' ? '${did.single.args['text'] ?? ''}'.trim() : '';
    return text.isEmpty || text.length > 1500 ? null : text;
  }

  /// What the answer before put into the note.
  List<String> get _lastAdded {
    final answers = [for (final m in messages) if (!m.fromUser) m];
    if (answers.length < 2) return const [];
    return [for (final s in answers[answers.length - 2].steps) if (s.state == AgentStepState.done && (s.tool?.changesNote ?? false)) for (final k in const ['text', 'replacement']) if (s.tool!.name != 'note.deleteText' && s.args[k] is String) s.args[k] as String];
  }

  String? _writeIn(String note) {
    final language = noteLanguage(note.length > 6000 ? note.substring(0, 6000) : note);
    return language == null || language == _messageLanguage ? null : AiTexts.writeIn.fill({'language': language});
  }

  String? get _messageLanguage {
    final mine = [for (final m in messages.reversed) if (m.fromUser) m.text];
    // (the answer to a question about another language is in that one, the conversation is not)
    if (mine.isNotEmpty && _aboutMyQuestion != null && mine.first.split(RegExp(r'\s+')).length <= 6) {
      if (requestLanguage([...mine.skip(1).take(4), ?_lastQuestion]) case final language?) return language;
    }
    return _languageOfMessages;
  }

  String? get _languageOfMessages => requestLanguage([for (final m in messages.reversed) if (m.fromUser) m.text].take(4));

  String get _answerIn {
    final language = _messageLanguage;
    return language == null ? AiTexts.answerSame.fill() : AiTexts.answerIn.fill({'language': language});
  }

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
