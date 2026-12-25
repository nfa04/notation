part of 'fixed_page_note_editor.dart';

/// Coach mode (see `lib/coach/`): the walk through the pages in a panel beside them (a dock below on a narrow screen), the quoted
/// lines lit on the page in front, and what the panel asks of the editor.
extension _EditorCoach on _FixedPageNoteEditorState {
  bool get _coachOpen => _coach != null && _panels.isOpen(SidePanel.coach);

  bool get _canCoach => !_infinite && _on(Feature.coach);

  /// Opens the coach (the pages [range] only, when a study session asks for them; [back] then leads back to it). [autoSkip] overrides the
  /// kept setting (a study plan says whether title and reference slides are skipped).
  Future<void> _openCoach({(int, int)? range, String? focusTopic, bool? autoSkip, void Function(BuildContext context, bool finished)? back}) async {
    await ready;
    if (!mounted || !_on(Feature.coach)) return;
    if (_infinite) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('The coach goes through pages, so it is not there on an infinite canvas.'))));
      return;
    }
    _endCoach();
    final locked = await widget.repository.locks.lockModeOf(widget.noteId) != 0;
    final skip = autoSkip ?? (await widget.repository.settings.get('coach_auto_skip')) != 'false';
    final depthName = await widget.repository.settings.get('coach_depth');
    final depth = CoachDepth.values.where((d) => d.name == depthName).firstOrNull ?? CoachDepth.standard;
    final topics = await _coachTopics();
    if (!mounted) return;
    final store = locked ? CoachStore.memory(widget.noteId) : CoachStore(LearningRepository(widget.repository.database), widget.noteId);
    final coach = CoachController(
      CoachSource(
        pages: _coachPageTexts,
        model: _coachModel,
        images: _coachImages,
        hasVisuals: (p) async => _pageHasVisuals(p),
        hasAdditions: (p) async => _pageHasAdditions(p),
      ),
      store,
      range: range,
      autoSkip: skip,
      focusTopic: focusTopic,
      depth: depth,
      topics: topics,
      onCheckAnswered: locked || widget.masteryLog == null
          ? null
          : (page, correct) async {
              if (await widget.repository.locks.lockModeOf(widget.noteId) != 0) return;
              await widget.masteryLog!.add(
                MasteryEntry.now(
                  widget.noteId,
                  correct ? 1.0 : 0.0,
                  page: page,
                  kind: MasteryEntry.quiz,
                  ref: 'coach',
                ),
              );
            },
    );
    _closeFindForPanel();
    setState(() {
      _endPictureEdit(null);
      _coach = coach;
      _coachBack = back;
      _coachSkipGiven = autoSkip != null;
      _panels.show(SidePanel.coach);
    });
    await coach.load();
  }

  /// Headings from the PDF outline or markdown document for focusing and jumping in the coach.
  Future<List<CoachTopicOption>> _coachTopics() async {
    try {
      final doc = _pdfDocument;
      if (doc != null) {
        final outline = await doc.outline();
        final maxPage = math.max(0, (_isBlank ? math.max(1, _pageCount - 1) : _pageCount) - 1);
        final out = <CoachTopicOption>[];
        for (var i = 0; i < outline.length; i++) {
          final h = outline[i];
          final title = h.title.trim();
          if (title.isEmpty) continue;
          final from = h.page.clamp(0, maxPage);
          var to = maxPage;
          for (var j = i + 1; j < outline.length; j++) {
            if (outline[j].level <= h.level) {
              final next = outline[j].page.clamp(0, maxPage);
              to = next > from ? next - 1 : from;
              break;
            }
          }
          out.add(CoachTopicOption(title: title, fromPage: from, toPage: to));
        }
        return out;
      }
      final text = _documentController.text;
      if (text.isNotEmpty) {
        final headingRe = RegExp(r'^#{1,3}\s+(.+?)\s*#*$', multiLine: true);
        return [
          for (final m in headingRe.allMatches(text))
            if ((m.group(1)?.trim() ?? '').isNotEmpty) CoachTopicOption(title: m.group(1)!.trim()),
        ];
      }
    } catch (_) {
      return const [];
    }
    return const [];
  }

  Future<bool> _makeCoachCard(int page, String front, String back) async {
    final locked = await widget.repository.locks.lockModeOf(widget.noteId) != 0;
    if (locked || widget.cards == null || front.trim().isEmpty || back.trim().isEmpty) return false;
    await widget.cards!.addAll(widget.noteId, [Flashcard(front.trim(), back.trim(), page: page)]);
    return true;
  }

  /// The coach was shut (or another panel took its place).
  void _endCoach() {
    final coach = _coach;
    if (coach == null) return;
    _coach = null;
    _coachBack = null;
    _coachLit = null;
    unawaited(widget.readAloud?.stop() ?? Future<void>.value());
    // (the panel that listens to it is still in this frame)
    WidgetsBinding.instance.addPostFrameCallback((_) => coach.dispose());
  }

  /// The text of each page: of the PDF, of the handwriting as far as it was read, of the text boxes and of the written document.
  Future<List<String>> _coachPageTexts() async {
    final pdf = await _readPdfPageTexts();
    final ink = await widget.repository.text.inkTexts(widget.noteId);
    var documentTaken = false;
    // (a blank note always has an empty page to write on after the last used one: there is nothing to teach there)
    final count = _isBlank ? math.max(1, _pageCount - 1) : _pageCount;
    return [
      for (var page = 0; page < count; page++)
        [
          if (pdf != null && page < pdf.length) pdf[page],
          for (final t in ink) if (t.page == page) t.text,
          for (final box in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]) if (!_inGutter(box)) box.controller.text,
          if (!documentTaken && _isDocumentPage(page) && (documentTaken = true)) _documentController.text,
        ].where((t) => t.trim().isNotEmpty).join('\n'),
    ];
  }

  CoachModel? _coachModel() {
    final ai = widget.ai;
    if (ai == null || ai.provider?.state != ProviderState.ready) return null;
    return (prompt, {cancel}) => ai.generate(prompt, cancel: cancel, maxTokens: 1200);
  }

  Future<List<AiImage>> _coachImages(int page) async => (widget.ai?.canSeeImages ?? false) && _pageHasVisuals(page) ? _pageImagesForAi(page) : const [];

  /// Turns to [page] (when the coach came to it) and lights the lines its lesson quotes, on every page taught with it.
  Future<void> _showCoachPage(int page) async {
    final coach = _coach;
    if (coach == null || page >= _pageCount) return;
    if (_coachLit?.page != page) _jumpToPage(page);
    final pages = coach.groupOf(page);
    final quotes = coach.lessonOf(page)?.quotes ?? const <String>[];
    final ink = quotes.isEmpty ? const <InkText>[] : await widget.repository.text.inkTexts(widget.noteId);
    if (!mounted || _coach != coach || coach.viewed != page) return;
    setState(() => _coachLit = (page: page, quotes: quotes, ink: {for (final p in pages) p: [for (final q in quotes) ?citedInk(ink, p, q)?.bounds]}));
  }

  Widget _coachGlow(List<Rect> rects) {
    final color = Theme.of(context).colorScheme.primary;
    return Positioned.fill(
      child: IgnorePointer(child: CustomPaint(key: const ValueKey('coach-lit'), painter: _CoachPainter(rects, color))),
    );
  }

  /// The lit lines that are words of the PDF.
  Widget _coachPdfOverlay(int pageIndex, PdfPageWords words) {
    final lit = _coachLit;
    if (lit == null || !lit.ink.containsKey(pageIndex)) return const SizedBox.shrink();
    final k = basePageWidth / words.pageWidth;
    final rects = [for (final q in lit.quotes) for (final r in quoteRects(words, q)) Rect.fromLTRB(r.left * k, r.top * k, r.right * k, r.bottom * k)];
    return rects.isEmpty ? const SizedBox.shrink() : Stack(children: [_coachGlow(rects)]);
  }

  /// The lit lines that are handwriting.
  Widget _coachInkOverlay(int pageIndex) {
    final rects = _coachLit?.ink[pageIndex];
    return rects == null || rects.isEmpty ? const SizedBox.shrink() : _coachGlow(rects);
  }

  /// Writes the lit lines of [page] (and of the pages taught with it) into the note as highlights, as one step to take back. False: none
  /// of them was found.
  Future<bool> _keepCoachHighlights(int page) async {
    final lit = _coachLit;
    if (lit == null || !lit.ink.containsKey(page)) return false;
    final found = <int, List<Rect>>{};
    for (final p in lit.ink.keys) {
      if (p >= _pageCount || _isDocumentPage(p)) continue;
      final rects = [...lit.ink[p]!];
      if (_pdfDocument != null && !_nativePages.contains(p) && !_isBlank) {
        try {
          final words = await _pageWords(p, urgent: true);
          final k = basePageWidth / words.pageWidth;
          rects.addAll([for (final q in lit.quotes) for (final r in quoteRects(words, q)) Rect.fromLTRB(r.left * k, r.top * k, r.right * k, r.bottom * k)]);
        } catch (e) {
          debugPrint('the words of page $p could not be read for the coach: $e');
        }
      }
      if (rects.isNotEmpty) found[p] = rects;
    }
    if (!mounted || found.isEmpty) return false;
    final made = {
      for (final MapEntry(key: p, value: rects) in found.entries)
        p: [
          for (final r in rects)
            if (!(_highlightsPerPage[p] ?? const <PdfHighlight>[]).any((h) => h.rect == r)) PdfHighlight(rect: r, color: _highlightColor, author: _authorship.current),
        ],
    }..removeWhere((_, list) => list.isEmpty);
    if (made.isEmpty) return true;
    _flushMeta();
    setState(() {
      for (final MapEntry(key: p, value: list) in made.entries) {
        _highlightsPerPage.putIfAbsent(p, () => []).addAll(list);
      }
    });
    _recordMeta();
    _scheduleSave();
    return true;
  }

  /// How a question to the coach is answered: by the assistant of the note, told which page it is about. Null: there is none to ask.
  Future<String> Function(String question, int page)? _coachAsk() {
    final chat = _assistant, coach = _coach;
    if (chat == null || coach == null || _coachModel() == null) return null;
    return (question, page) async {
      final text = coach.groupText(page);
      await chat.ask(question,
          plain: true,
          quote: text.trim().isEmpty ? null : SelectionReading(kind: SelectionKind.pdfText, text: text.length > 1500 ? text.substring(0, 1500) : text, noteId: widget.noteId, page: page));
      final last = chat.messages.lastOrNull;
      return last == null || last.fromUser || last.failed ? '' : last.text;
    };
  }

  String _coachAnswerSoFar() {
    final last = _assistant?.messages.lastOrNull;
    return last == null || last.fromUser ? '' : last.text;
  }

  Future<void> _coachReadAloud(String text) async {
    final reader = widget.readAloud;
    if (reader == null) return;
    reader.speaking ? await reader.stop() : await reader.speak(text, language: AppLanguage.instance.code);
  }

  /// The quiz at the end: questions on what was gone through, kept like any quiz (made once for the same pages and questions).
  Future<void> _coachQuiz() async {
    final coach = _coach;
    if (coach == null) return;
    final facts = coach.facts(widget.noteId);
    final db = widget.repository.database;
    final quizzes = QuizRepository(LearningRepository(db));
    final title = _titleController.text.trim().isEmpty ? tr('Coach') : _titleController.text.trim();
    final ai = widget.ai;
    final QuizModel? model = _coachModel() == null ? null : (p, {maxTokens = 900, cancel}) => ai!.generate(p, maxTokens: maxTokens, cancel: cancel);
    var locked = await widget.repository.locks.lockModeOf(widget.noteId) != 0;
    if (!mounted) return;
    // (a locked note leaves nothing behind: no card, no evidence, no kept quiz)
    final about = locked ? null : widget.noteId;
    QuizItem check(int p, CoachCheck c) => QuizItem(id: 'coach$p', type: QuizType.choice, prompt: c.question, options: c.options, correct: [c.answer], explanation: c.why, noteId: about, page: p);
    final checks = [
      for (final p in coach.taught)
        if (coach.lessonOf(p)?.check case final c?) check(p, c),
    ];
    // (the person's own questions and the checks they missed are asked whatever the model writes)
    final certain = [
      for (final p in coach.taught) ...[
        for (final q in coach.stateOf(p).questions)
          if (q.answer.isNotEmpty) QuizItem(type: QuizType.free, prompt: q.question, answer: q.answer, noteId: about, page: p),
        if (coach.stateOf(p).missed) check(p, coach.lessonOf(p)!.check!),
      ],
    ];
    final source = QuestionSource(quizzes: quizzes, notes: widget.repository, model: () => model, noteTitles: () async => {widget.noteId: title}, parallel: parallelOf(ai?.provider));
    String? id;
    if (model != null && !locked && facts.isNotEmpty) {
      final key = 'coach:${widget.noteId}:${NoteSorter.hashOf(facts.map((f) => '${f.page} ${f.line}').join('\n'))}';
      // ('' when there was nothing to make it of; null when it was stopped or failed, which the dialog has said)
      id = await runQuizWork<String>(
          context,
          (cancel) async =>
              await makeKeptQuiz(source,
                  key: key,
                  name: '${tr('Coach')}: $title',
                  count: (facts.length + certain.length).clamp(4, 12),
                  facts: () async => facts,
                  cards: () async => await widget.cards?.all(source: widget.noteId, suspended: false) ?? const [],
                  extra: certain,
                  cancel: cancel) ??
              '');
      if (!mounted || id == null) return;
      if (id.isEmpty) id = null;
      // (it takes a while to write, and the note can be locked meanwhile: then nothing of it stays)
      if (await widget.repository.locks.lockModeOf(widget.noteId) != 0) {
        if (id != null) await quizzes.delete(id);
        id = null;
        locked = true;
      }
      if (!mounted) return;
    }
    final unsaved = [...certain.where((q) => q.type == QuizType.free), ...checks];
    if (id == null && unsaved.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('There are no questions to ask yet.'))));
      return;
    }
    await pushQuizRunner(context,
        quizzes: quizzes,
        quizId: id ?? '',
        // (without a model, or for a locked note: the checks of the pages, asked again and not kept)
        unsaved: id == null
            ? SavedQuiz(Quiz(id: '', name: title, origin: Quiz.fromNote), [for (final (i, q) in unsaved.indexed) q.copyWith(id: 'coach-$i')], const [])
            : null,
        cards: locked ? null : widget.cards,
        mastery: locked || widget.cards == null ? null : MasteryRepository(db),
        noteTitles: locked ? const {} : {widget.noteId: title},
        marker: quizMarker(model));
  }

  Widget _coachPanel() => CoachPanel(
        key: const ValueKey('coach'),
        coach: _coach!,
        onClose: () => _panels.close(SidePanel.coach),
        onShowPage: (p) => unawaited(_showCoachPage(p)),
        onKeep: _keepCoachHighlights,
        canKeep: (p) => !_isDocumentPage(p),
        busy: () => _assistant?.busy ?? false,
        ask: _coachAsk,
        answering: _assistant,
        answerSoFar: _coachAnswerSoFar,
        onReadAloud: widget.readAloud == null ? null : (t) => unawaited(_coachReadAloud(t)),
        onQuiz: _coachBack == null ? _coachQuiz : null,
        onBackToSession: _coachBack == null ? null : () => _coachBack!(context, _coach?.reachedEnd ?? false),
        onMakeCard: widget.cards == null ? null : _makeCoachCard,
        // (a plan's choice is for its walk only: it is not kept as the person's)
        onAutoSkipChanged: _coachSkipGiven ? null : (v) => unawaited(widget.repository.settings.set('coach_auto_skip', v ? 'true' : 'false')),
        onDepthChanged: (d) => unawaited(widget.repository.settings.set('coach_depth', d.name)),
        reader: padReaderOf(context),
        settings: widget.repository.settings,
      );

  /// The coach below the pages, on a screen with no room beside them.
  Widget _coachDock() {
    final size = MediaQuery.sizeOf(context), keyboard = MediaQuery.viewInsetsOf(context).bottom;
    // (with the keyboard up there is less to share, and the page must stay in sight)
    final height = math.max(160.0, math.min(size.height * _coachShare, size.height - keyboard - 260));
    final divider = Theme.of(context).dividerColor;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      GestureDetector(
        key: const ValueKey('coach-resize'),
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: (d) => setState(() => _coachShare = (_coachShare - d.delta.dy / size.height).clamp(0.25, 0.7)),
        child: Container(
          height: 16,
          decoration: BoxDecoration(border: Border(top: BorderSide(color: divider))),
          alignment: Alignment.center,
          child: Container(width: 48, height: 4, decoration: BoxDecoration(color: divider, borderRadius: BorderRadius.circular(2))),
        ),
      ),
      SizedBox(height: height, child: _coachPanel()),
    ]);
  }
}

class _CoachPainter extends CustomPainter {
  final List<Rect> rects;
  final Color color;
  const _CoachPainter(this.rects, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = color.withValues(alpha: 0.16);
    final line = Paint()
      ..color = color.withValues(alpha: 0.8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final r in rects) {
      final box = RRect.fromRectAndRadius(r.inflate(2), const Radius.circular(3));
      canvas
        ..drawRRect(box, fill)
        ..drawRRect(box, line);
    }
  }

  @override
  bool shouldRepaint(_CoachPainter old) => old.color != color || !listEquals(old.rects, rects);
}
