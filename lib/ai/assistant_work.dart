part of 'assistant_chat.dart';

/// Checks the writing of [page] (from 0) and marks it; [mayAsk]: whether the model may be asked about what was found.
typedef WorkChecker = Future<({WorkResult result, bool mayAsk})> Function(int page, AiCancel cancel);

/// "Check my work" in the conversation: the list of what was found, and with the tutor on, a question about the first mistake.
extension AssistantWork on AssistantChat {
  /// The cancel of the turn that is being answered, for what a tool of it starts; null between turns.
  AiCancel? get turnCancel => _busy ? _cancel : null;

  /// Checks [page] as the person asked. The list is there with or without a model; the model is only asked when a line is wrong.
  Future<void> checkWork(int page) async {
    final check = checker;
    if (check == null || _busy) return;
    stopMarking();
    messages.add(ChatMessage(true, tr('Check my work on this page')));
    final answer = ChatMessage(false, '');
    messages.add(answer);
    _busy = true;
    status = tr('Reading the lines...');
    final cancel = _cancel = AiCancel();
    final locksBefore = _lockEvents;
    _notify();
    try {
      await _sifting;
      await _readTutor();
      final found = await check(page, cancel);
      if (cancel.cancelled) {
        answer.text = tr('(stopped)');
        return;
      }
      answer.work = found.result;
      // (the lines say what the note says: they are put away with it)
      if (tutorDesk?.noteId case final note?) answer.drew = {note};
      final mistake = found.result.judged.where((l) => l.verdict == WorkVerdict.wrong).firstOrNull;
      if (mistake != null && tutor && found.mayAsk) {
        status = tr('Writing...');
        _notify();
        await _askAboutMistake(answer, found.result, mistake, cancel);
      }
    } catch (e) {
      answer.text = cancel.cancelled ? tr('(stopped)') : userMessage(e);
      answer.failed = !cancel.cancelled;
    } finally {
      _busy = false;
      status = '';
      if (!_disposed) {
        _keepChat();
        if (_lockEvents != locksBefore) _sifting = _locksChanged();
      }
      _notify();
    }
  }

  /// The tutor's question about [line], put under the list. When it cannot be had, the list stands alone.
  Future<void> _askAboutMistake(ChatMessage answer, WorkResult result, WorkLine line, AiCancel cancel) async {
    final note = tutorDesk?.noteId;
    if (note != null) _places.add((noteId: note, title: whereAmI?.call().title ?? '', page: line.page));
    _tutoring = true;
    try {
      // (the instruction is the person's to edit; what is in the note goes apart from it, as what is asked about)
      final prompt = _tutorPrompt(AiPrompt(system: AiTexts.tutorWork.fill({'line': '${line.number}'}), user: result.asText()));
      final said = await ai.generate(prompt, maxTokens: 700, cancel: cancel, whole: false);
      final call = parseToolCalls(said).where((c) => c.name == 'tutor.ask').firstOrNull;
      if (cancel.cancelled || call == null) return;
      _askQuestion(answer, {...call.args, 'note': ?note, 'page': line.page + 1}, choiceOnly: true);
      final words = visibleAnswer(said.replaceAll('```', ''));
      if (answer.tutor != null && !words.startsWith('{')) answer.text = words;
    } catch (e) {
      debugPrint('no question could be asked about the mistake: $e');
    } finally {
      _tutoring = false;
    }
  }

  /// The list of a check the model asked for itself (`work.check`) goes with the answer being written.
  void showWork(WorkResult result) {
    if (!_busy || messages.isEmpty || messages.last.fromUser) return;
    messages.last.work = result;
    if (tutorDesk?.noteId case final note?) _gave.add(note);
    _notify();
  }
}
