part of 'fixed_page_note_editor.dart';

/// The assistant for the whole document.
extension _EditorAssistant on _FixedPageNoteEditorState {
  /// Everything written in the note, in chunks: the PDF's text, the written
  /// document, the text boxes and the handwriting that was read. Read again for every question.
  Future<DocumentIndex> _documentIndex() async {
    await ready;
    // the handwriting as far as it was read, and the formulas read in it, in the order they are on the page (what was read just now
    // is kept first; a note that is locked keeps none)
    var ink = const <int, List<String>>{};
    if (_lockMode == LockMode.none) {
      try {
        await _reader.saveReadings();
        ink = await inkLinesOf(widget.repository, widget.noteId);
      } catch (e) {
        debugPrint('the handwriting could not be read for the assistant: $e');
      }
    }

    await _readPdfPageTexts();
    final pages = <int, PageText>{};
    for (var i = 0; i < _pageCount; i++) {
      final page = pages[i] = PageText();
      if (_pdfPageTexts != null && i < _pdfPageTexts!.length) page.pdf = _pdfPageTexts![i];
      if (_isDocumentPage(i)) page.document = _documentController.text;
      page.boxes.addAll([for (final box in _textBoxesPerPage[i] ?? const <TextBoxWidgetModel>[]) box.controller.text]);
      page.ink.addAll(ink[i] ?? const []);
    }
    return DocumentIndex(passagesOfPages(_titleController.text, pages));
  }

  /// The text of each page of the PDF, line by line (read once); null for a note without a PDF.
  Future<List<String>?> _readPdfPageTexts() async {
    await ready;
    final doc = _pdfDocument;
    if (doc != null && _pdfPageTexts == null) {
      final texts = <String>[];
      for (var i = 0; i < doc.pages.length && mounted && identical(doc, _pdfDocument); i++) {
        try {
          final text = await doc.pages[i].loadStructuredText();
          final lines = linesOf(text.fragments.map((f) => PdfFragment(f.text, [for (final r in f.charRects) r.toRect(page: doc.pages[i])])));
          texts.add(lines.map((l) => l.text).join('\n'));
        } catch (e) {
          debugPrint('reading the text of page $i failed: $e');
          texts.add('');
        }
      }
      if (identical(doc, _pdfDocument)) _pdfPageTexts = texts;
    }
    return _pdfPageTexts;
  }

  /// What the jobs are shown with beside this note; [close] leaves a full screen the panel is in, before another note is opened.
  JobDesk? _jobDesk({VoidCallback? close}) {
    final app = context.getInheritedWidgetOfExactType<AppScope>()?.services;
    if (app == null) return null;
    return JobDesk.of(app, openNote: (id, page) {
      close?.call();
      if (id == widget.noteId) {
        if (page != null) _jumpToPage(page);
      } else if (widget.onOpenNoteAt != null) {
        widget.onOpenNoteAt!(id, page);
      } else {
        widget.onOpenNote?.call(id);
      }
    });
  }

  /// The conversation about this note; the flashcards made in it are kept with the note.
  AssistantChat _newAssistant() {
    final id = widget.noteId;
    final repo = widget.repository;
    final webSettings = context.getInheritedWidgetOfExactType<AppScope>()?.services.webSearch;
    final chat = AssistantChat(
      ai: widget.ai!,
      // (with what was said in the recordings: the assistant reads it, reading aloud and exports do not)
      index: () async => DocumentIndex([...(await _documentIndex()).chunks, ...await spokenChunks(repo, id)]),
      lookup: NoteLookup.of(repo, except: id),
      makers: widget.makers,
      openNote: id,
      saveOpenNote: _saveNow,
      scoping: widget.knowledge == null ? null : ScopeSource(repo, widget.knowledge!, ScopeItem(ScopeKind.here, id: id), save: _saveNow),
      whereAmI: () => NoteContext(title: _titleController.text.trim(), page: _visiblePage().$1, pageCount: _pageCount, selected: _currentSelectedText?.trim()),
      visualPages: _visualPages,
      pageImages: _pageImagesForAi,
      imageById: _imageByIdForAi,
      embed: widget.knowledge?.embed,
      keptVectors: widget.knowledge == null ? null : () => widget.knowledge!.keptVectors(id),
      loadCards: () async => (await repo.ai.get(id, 'flashcards'))?.content,
      saveCards: (json) => repo.ai.put(NoteAiRow(noteId: id, kind: 'flashcards', content: json, createdAt: DateTime.now())),
      dropCards: () => repo.ai.delete(id, 'flashcards'),
      // (kept on this device, apart from the note; a locked note keeps none, its text must not lie about in the open)
      loadChat: () async => _lockMode == LockMode.none ? await repo.locks.hidden.loadChat('$_chatSetting$id') : null,
      saveChat: (json) => repo.locks.hidden.saveChat('$_chatSetting$id', _lockMode != LockMode.none ? null : json),
      seal: repo.locks.hidden.seal('$_chatSetting$id'),
      agent: NoteAgent(api: _EditorAgentApi(this), more: widget.extensions == null ? null : () => extensionAgentTools(widget.extensions!), selected: () => _currentSelectedText, copies: () => [for (final c in _agentTexts()) scratchCopy(c)],
        beforeChange: (what) async {
          await _keepVersion(VersionReason.assistantBefore, what);
          _beginAgentStep();
        },
        afterChange: (what) {
          _endAgentStep(what); // (what it changed is marked on the page, to keep or take back)
          return _keepVersion(VersionReason.assistant, what);
        },
      ),
      // (whether it may edit is kept, for every note alike)
      settings: repo.settings,
      tutorDesk: TutorDesk.of(repo, widget.masteryLog, 'tutor_on:$id', noteId: id),
    )
      // (not a dependency: the services never change, and this is also made from initState)
      ..jobs = context.getInheritedWidgetOfExactType<AppScope>()?.services.jobs
      ..web = webSettings == null ? null : (() => webSettings.current)
      ..restoreCards()
      ..restoreChat();
    if (widget.student case final student?) tellTutor(chat, student, noteId: id);
    chat.checker = _math.checkForChat;
    return chat;
  }

  /// The page shown, zero-based.
  int _pageShownNow() => _pageScroll.hasClients ? _visiblePage().$1 : _currentPage ?? 0;

  /// The starters of an empty conversation with the tutor; [close] leaves the full screen it is in first.
  Widget _tutorStarters(BuildContext context, AssistantChat chat, StudentContextSource student) {
    final cards = _on(Feature.flashcards) ? widget.cards : null;
    return ValueListenableBuilder(
      valueListenable: _tutorPage,
      builder: (context, _, _) => TutorStartersHere(
        source: student,
        chat: chat,
        noteId: widget.noteId,
        page: _infinite ? null : _pageShownNow(),
        canCheckWork: !_infinite,
        canReview: cards != null,
        onPick: (starter, known, within) => pickStarter(chat, starter, review: () => unawaited(reviewDueCards(context, cards: cards!, notes: widget.repository, noteId: widget.noteId, known: known, within: within))),
      ),
    );
  }

  Widget _tutorKnows(BuildContext context, AssistantChat chat, StudentContextSource student, VoidCallback onBack, {VoidCallback? close}) {
    final hub = widget.onOpenLearning;
    return TutorKnowsHere(
      source: student,
      chat: chat,
      noteId: widget.noteId,
      onBack: onBack,
      onOpenHub: hub == null
          ? null
          : () {
              close?.call();
              hub();
            },
    );
  }

  bool _pageHasVisuals(int i) => !_isBlank && !_nativePages.contains(i) || _pageHasAdditions(i);

  /// Whether something was put on page [i] (the page of a PDF itself does not count).
  bool _pageHasAdditions(int i) {
    if ((_imagesPerPage[i] ?? const []).isNotEmpty) return true;
    if ((_strokesPerPage[i] ?? const []).isNotEmpty) return true;
    if (_isDocumentPage(i) && documentImageTargets(_documentController.text).isNotEmpty) return true;
    for (final b in _textBoxesPerPage[i] ?? const <TextBoxWidgetModel>[]) {
      if (documentImageTargets(b.controller.text).isNotEmpty) return true;
    }
    return false;
  }

  Set<int> _visualPages() => {
        for (var i = 0; i < _pageCount; i++)
          if (_pageHasVisuals(i)) i,
      };

  Future<List<AiImage>> _pageImagesForAi(int page) async {
    if (!mounted || page < 0 || page >= _pageCount) return const [];
    final out = <AiImage>[];
    final label = tr('Page {n}', {'n': page + 1});
    final hasCanvas = (!_isBlank && !_nativePages.contains(page)) ||
        (_imagesPerPage[page] ?? const []).isNotEmpty ||
        (_strokesPerPage[page] ?? const []).isNotEmpty;
    if (hasCanvas) {
      try {
        final png = await _picturePage(page, ImagePreset.web, seeThrough: false, across: 1024);
        out.add(prepareAiImage(png, label: label));
      } catch (e) {
        debugPrint('rendering page $page for assistant failed: $e');
        for (final m in _imagesPerPage[page] ?? const <ImageItem>[]) {
          if (out.length >= 3) break;
          try {
            final file = File(m.path);
            if (await file.exists()) {
              out.add(prepareAiImage(await file.readAsBytes(), label: label));
            }
          } catch (_) {}
        }
      }
    }
    if (out.length < 3) {
      final targets = <String>[
        if (_isDocumentPage(page)) ...documentImageTargets(_documentController.text),
        for (final b in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[])
          ...documentImageTargets(b.controller.text),
      ];
      for (final target in targets) {
        if (out.length >= 3) break;
        try {
          final bytes = await DocumentImages.read(target);
          if (bytes != null) out.add(prepareAiImage(bytes, label: label));
        } catch (e) {
          debugPrint('reading inline image $target failed: $e');
        }
      }
    }
    return out;
  }

  Future<AiImage?> _imageByIdForAi(String id) async {
    for (final entry in _imagesPerPage.entries) {
      for (final m in entry.value) {
        if (m.id == id) {
          final file = File(m.path);
          if (!await file.exists()) return null;
          return prepareAiImage(await file.readAsBytes(), label: 'Image $id (Page ${entry.key + 1})', maxSide: 1600);
        }
      }
    }
    return null;
  }

  /// Where the conversation about a note is kept (with its id after it).
  static const _chatSetting = 'assistant_chat:';

  /// Keeps the note as it is now as a version, with [what] the assistant does or did. A version that cannot be made does not hold up
  /// the assistant (the note may be one that keeps no versions, as an encrypted one).
  Future<void> _keepVersion(VersionReason reason, String what) async {
    final history = widget.history;
    if (history == null) return;
    try {
      await _saveNow();
      await history.snapshot(widget.noteId, reason: reason, label: what);
    } catch (e) {
      debugPrint('could not keep a version for the assistant: $e');
    }
  }

  /// The text of the note that the assistant can change: the written document and the text boxes on layers that can be changed (not
  /// the comments beside the page, nor the text of a PDF).
  List<RichInlineTextController> _agentTexts() => [for (final part in _agentParts()) part.text];

  /// The same, each with what to call it.
  List<({String label, RichInlineTextController text})> _agentParts() => [
        (label: tr('The written document'), text: _documentController),
        for (final page in _textBoxesPerPage.keys.toList()..sort())
          for (final box in _textBoxesPerPage[page]!)
            if (!_inGutter(box) && _layers.byId(box.layer).editable) (label: tr('Text box on page {n} (size {size})', {'n': page + 1, 'size': box.fontSize.round()}), text: box.controller),
      ];

  /// Does what the assistant does to the note as one step, to be taken back with the undo button of the note.
  T _agentEdit<T>(T Function() change) {
    if (!mounted) throw ExtensionError('The note was closed.');
    if (_documentController.readingView) throw ExtensionError('The note is shown for reading: it cannot be changed now.');
    _flushMeta();
    final result = change();
    setState(() {});
    _recordMeta();
    _scheduleSave();
    return result;
  }

  /// Text from the assistant: at the end of the written document, or where there is none and the page has other things on it, in a
  /// text box on the page in view. In a note from a PDF the written document is on the pages after it (see [_documentPageAfterPdf]).
  Future<void> _agentInsertAnywhere(String text) async {
    if (!_isBlank && !_infinite) {
      if (_documentController.readingView) throw ExtensionError('The note is shown for reading: it cannot be changed now.');
      _flushMeta();
      final mark = _undoStack.mark;
      if (await _documentPageAfterPdf()) {
        _appendToDocument(text, AddTarget.document);
        _undoStack.joinSince(mark);
        return;
      }
    }
    _agentInsert(text);
  }

  void _agentInsert(String text) => _agentEdit(() {
        final inDocument = _isBlank && !_infinite && (_hasDocument || _mode == CanvasInteractionMode.document || !_blankPageHasContent(0));
        if (inDocument) {
          final now = _documentController.text;
          final gap = gapAtEnd(now, text);
          final all = '$now$gap$text';
          _documentController.value = TextEditingValue(text: all, selection: TextSelection.collapsed(offset: all.length));
          return;
        }
        if (!_drawingLayer.editable) throw ExtensionError('The layer in use is hidden or locked: nothing can be added to it.');
        final (page, scrolled) = _visiblePage();
        _addTextBoxAt(page, Offset(_visibleLeft + 40, scrolled + 40), initialText: text);
      });

  /// Records speech and puts what was said on the page in view as a text box.
  Future<void> _dictate() async {
    final speech = widget.speech;
    if (speech == null) return;
    final recording = await showSpeechRecording(context, speech: speech, title: tr('Dictate'), offerKeep: widget.audio != null, keepByDefault: false);
    final text = recording?.text;
    if (text == null || text.trim().isEmpty || !mounted) return;
    if (recording!.audio != null) {
      final now = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      await widget.audio?.add(widget.noteId, recording.audio!, title: tr('Dictation {date}', {'date': '${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}:${two(now.minute)}'}), duration: recording.length);
    }
    // writing a document with a cursor in it: what was said goes in at the cursor
    final cursor = _documentController.selection;
    if (_mode == CanvasInteractionMode.document && cursor.isValid) {
      _documentController.value = insertSpoken(_documentController.value, text.trim());
      return;
    }
    final (page, scrolled) = _visiblePage();
    _addTextBoxAt(page, Offset(_visibleLeft + 40, scrolled + 40), initialText: text.trim());
  }

  /// Reads the selected text, or else the whole note (its title, written document, text boxes and the text of its PDF), aloud;
  /// pressed again while reading, it stops.
  Future<void> _readAloud() async {
    final reader = widget.readAloud;
    if (reader == null) return;
    if (reader.speaking) {
      await reader.stop();
      return;
    }
    final selected = _currentSelectedText?.trim() ?? '';
    String text;
    if (selected.isNotEmpty) {
      text = selected;
    } else {
      final index = await _documentIndex();
      text = index.chunks.map((c) => c.text).join('\n');
    }
    text = speakableText(text); // (no footnote marks, citations, links or formulas)
    if (text.trim().isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('There is nothing to read yet.'))));
      return;
    }
    try {
      if (!await reader.available) throw StateError(tr('This device has no speech program (install speech-dispatcher or espeak-ng).'));
      await reader.speak(text, language: AppLanguage.instance.code);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    }
  }

  /// The list of what the AI can make of this note (summary, presentation, quiz...), kept with the note; with [kind], that one is
  /// shown (or made, when it has not been) at once.
  Future<void> _openNoteAi([NoteAiKind? kind, bool makeNow = false]) async {
    final ai = widget.ai;
    if (ai == null) return;
    await showNoteAiSheet(
      context,
      noteAi: NoteAi(widget.repository, ai),
      noteId: widget.noteId,
      initial: kind,
      makeNow: makeNow,
      title: _titleController.text,
      // the note as it is now is in the database, with the text of its PDF
      prepare: () async {
        await _saveNow();
        final texts = await _readPdfPageTexts();
        if (texts != null && texts.isNotEmpty) await widget.repository.text.savePdfText(widget.noteId, texts);
      },
      onAddText: _addGenerated,
      onAddTask: widget.onAddTask,
      onEdited: () => unawaited(_saveCtrl.enqueue(_refreshDbStamp)),
      cards: widget.cards,
      unread: _unreadInk(),
    );
    if (!mounted) return;
    _generatedTick.value++; // (something may have been made, or made again)
  }

  /// What the line "N handwritten parts not read yet - Read now" is told by: the handwriting of this note that the reader has not
  /// read, and a way to read it first. Null for a locked note (nothing of it is read in the open).
  UnreadInk? _unreadInk() => _lockMode != LockMode.none ? null : UnreadInk(count: _reader.unreadCount, readNow: _reader.readNow, changes: _reader.pending);

  /// What the AI made of the note: the "Made" tab of the assistant, opened at once.
  void _showMade() {
    _assistantMade.value = true;
    if (!_assistantOpen || !_panelActions.roomForSidePanel) _toggleAssistant();
  }

  /// The "Made" tab of the assistant: what the AI made of the note and kept with it, and what it can make.
  Widget _generatedPanel({AddToNote? onAdd, void Function(String noteId, String audioId, int ms)? onPlay}) => GeneratedPanel(
        header: false,
        store: widget.repository.ai,
        noteAi: widget.ai == null ? null : NoteAi(widget.repository, widget.ai!),
        noteId: widget.noteId,
        changed: _generatedTick,
        onAdd: onAdd ?? _addGenerated,
        onAddOwn: (text, target, {title}) {
          if (onAdd != null) Navigator.pop(context); // (the assistant is over the note)
          _addGenerated(text, target, title: title, ai: false);
        },
        top: widget.ai == null || _assistant == null ? null : SourcesMadeList(chat: _assistant!, noteAi: NoteAi(widget.repository, widget.ai!), noteId: widget.noteId, onAdd: onAdd ?? _addGenerated, onPlayMoment: onPlay ?? _openCitedMoment),
        onOpen: (kind) => _openNoteAi(kind),
        onEdited: () => unawaited(_saveCtrl.enqueue(_refreshDbStamp)),
        onFlashcards: _on(Feature.flashcards) && _assistant != null
            ? () {
                _assistantMade.value = false;
                _assistant!.openFlashcards(true);
              }
            : null,
      );

  /// Goes to [page] and lights up [quote], a few words of an answer's source, there (the assistant stays open).
  void _showPassage(int page, String quote) => unawaited(_showCitation(page, quote));

  /// A source an answer drew on: here, or in another note.
  void _openCitedSource(String noteId, int? page, {String? quote}) {
    if (noteId == widget.noteId) {
      unawaited(_showCitation(page, quote ?? ''));
    } else if (widget.onOpenCited != null) {
      widget.onOpenCited!(noteId, page, quote: quote);
    } else {
      widget.onOpenNote?.call(noteId);
    }
  }

  /// Plays a cited moment of a recording of this note ([noteId] null or its own), or opens the note it is in.
  void _openCitedMoment(String? noteId, String audioId, int ms) {
    if (noteId == null || noteId == widget.noteId) {
      unawaited(_media.playMoment(audioId, ms));
    } else if (widget.onOpenMoment != null) {
      widget.onOpenMoment!(noteId, audioId, ms);
    } else {
      widget.onOpenNote?.call(noteId);
    }
  }

  void _toggleAssistant() {
    final chat = _assistant;
    if (chat == null) return;
    if (_panelActions.roomForSidePanel) {
      _panelActions.toggleSidePanel(SidePanel.assistant);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => Scaffold(
        body: SafeArea(
          child: AssistantPanel(
            ai: widget.ai!,
            chat: chat,
            desk: _jobDesk(close: () => Navigator.pop(context)),
            onClose: () => Navigator.pop(context),
            onJumpToPage: (p) {
              Navigator.pop(context);
              _jumpToPage(p);
            },
            onShowPassage: (p, quote) {
              Navigator.pop(context);
              _showPassage(p, quote);
            },
            onShowReading: (id, page, quote) {
              // (a passage of another note is shown after this is closed: Edit opens that note)
              if (id != null && id != widget.noteId) Navigator.pop(context);
              unawaited(_showReading(id, page, quote));
            },
            onAnswerCards: widget.cards == null || !_on(Feature.flashcards) ? null : (r) => unawaited(_cardsFromText(r)),
            onAnswerLink: (r) => unawaited(_linkText(r)),
            onOpenSource: (id, page, {quote}) {
              Navigator.pop(context);
              _openCitedSource(id, page, quote: quote);
            },
            onPlayMoment: (id, audioId, ms) {
              Navigator.pop(context);
              _openCitedMoment(id, audioId, ms);
            },
            onShowChange: (step) {
              Navigator.pop(context);
              // (once the note is laid out again under it)
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _showAgentChange(summary: step.action.summary);
              });
            },
            onAddToNote: (text, target, {title}) {
              Navigator.pop(context);
              _addGenerated(text, target, title: title);
            },
            flashcards: _on(Feature.flashcards),
            unread: _unreadInk(),
            onKeepCards: widget.cards == null ? null : (cards) => widget.cards!.addAll(widget.noteId, cards),
            showMade: _assistantMade,
            onCoach: _canCoach
                ? () {
                    Navigator.pop(context);
                    unawaited(_openCoach());
                  }
                : null,
            quote: _assistantQuote,
            tutorEmpty: widget.student == null ? null : (context) => _tutorStarters(context, chat, widget.student!),
            tutorKnows: widget.student == null ? null : (context, onBack) => _tutorKnows(context, chat, widget.student!, onBack, close: () => Navigator.pop(context)),
            onShowWork: (line) {
              Navigator.pop(context);
              // (once the note is laid out again under it)
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _math.showWorkLine(line);
              });
            },
            made: (_) => _generatedPanel(onAdd: (text, target, {title}) {
              Navigator.pop(context);
              _addGenerated(text, target, title: title);
            }, onPlay: (noteId, audioId, ms) {
              Navigator.pop(context);
              _openCitedMoment(noteId, audioId, ms);
            }),
          ),
        ),
      ),
    ));
  }

  /// Text the AI made, put in the note where the person chose: a text box, the end of the written document, or after a page break so
  /// that it has a page of its own. A note without a written document (a PDF, a canvas) takes it as a text box. The text keeps where it
  /// came from (see editor_origin.dart), unless it is not the assistant's ([ai] false).
  void _addGenerated(String text, AddTarget target, {String? title, bool ai = true}) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    if (target == AddTarget.keep) {
      unawaited(_keepWithNote(clean, title));
      return;
    }
    final placing = ai ? _placing(clean) : null;
    if (target == AddTarget.textBox || _infinite) return _addAnswerToNote(clean, placing: placing);
    if (_documentController.readingView) {
      _showAdded(tr('The note is shown for reading: it cannot be changed now.'));
      return;
    }
    if (!_isBlank) {
      // a note from a PDF: the written document is on the pages after the PDF (one is added when there is none)
      unawaited(() async {
        // (the page added for it and the text are one step to take back)
        _flushMeta();
        final mark = _undoStack.mark;
        if (!await _documentPageAfterPdf()) return _addAnswerToNote(clean, placing: placing);
        _appendToDocument(clean, target, title: title, placing: placing);
        _undoStack.joinSince(mark);
        final at = _documentAt;
        if (at != null) WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToPage(at));
      }());
      return;
    }
    _appendToDocument(clean, target, title: title, placing: placing);
  }

  /// Puts [text] at the end of the written document ([AddTarget.page]: after a page break), under [title] as a heading when there is one.
  void _appendToDocument(String text, AddTarget target, {String? title, _Placing? placing}) {
    _flushMeta();
    final now = _documentController.text;
    final gap = target == AddTarget.document && title == null ? gapAtEnd(now, placing?.text ?? text) : gapAtEnd(now, '');
    final pageBreak = target == AddTarget.page && now.trim().isNotEmpty ? '\\pagebreak\n\n' : '';
    final heading = title == null || title.trim().isEmpty ? '' : '## ${title.trim()}\n\n';
    final body = '$heading${placing?.text ?? text}';
    final all = '${now.trim().isEmpty ? '' : now}$gap$pageBreak$body\n';
    setState(() {
      _documentController.value = TextEditingValue(text: all, selection: TextSelection.collapsed(offset: all.length));
      if (placing != null) {
        _documentController.attributes.add(TextSpanAttribute(start: all.length - 1 - body.length, end: all.length - 1, type: AttributeType.origin, value: placing.id));
        _documentController.attributesChanged();
      }
    });
    _recordMeta();
    _scheduleSave();
    // (in a note from a PDF a document that was empty starts on a page of its own, after the PDF)
    _showAdded(target == AddTarget.page && pageBreak.isNotEmpty || !_isBlank && now.trim().isEmpty ? tr('Added on a page of its own') : tr('Added to the written document'));
    if (placing != null) unawaited(_keepPlaced(placing, body, _documentController));
  }

  /// In a note from a PDF: makes sure there is a page for the written document (adds one at the end when there is none, or when the
  /// document is empty and its page already has something on it, which the text would cover). False when the pages cannot be changed here.
  Future<bool> _documentPageAfterPdf() async {
    final at = _documentAt;
    if (at != null && (_documentController.text.trim().isNotEmpty || !_blankPageHasContent(at))) return true;
    if (!_canShapePages || _pdfEditBusy) return false;
    await _insertPage(_pageCount, document: true);
    return mounted && _documentAt != null && _documentAt != at;
  }

  /// Keeps [text] with the note and apart from it: not on a page and not in the written document, but in the store of what the AI made,
  /// which goes with the note (also in its file) and shows in the "Made by the AI" panel.
  Future<void> _keepWithNote(String text, String? title) async {
    final kept = title == null || title.trim().isEmpty ? text : '${title.trim()}\n\n$text';
    // (an answer of the assistant cites what it named; anything else, the handwriting it takes its words from)
    final answer = _assistant?.messages.where((m) => !m.fromUser && webWritten(m.text, m.web).trim() == text).lastOrNull;
    final cites = await citedPlacesOf(widget.repository, widget.noteId, text, sources: answer?.check?.sources ?? const []);
    final others = {for (final c in cites) c.noteId, ...?answer?.drew}..remove(widget.noteId);
    await _saveCtrl.enqueue(() async {
      if (others.isEmpty) {
        await widget.repository.keepAi(NoteAiRow(noteId: widget.noteId, kind: keptKind, key: DateTime.now().microsecondsSinceEpoch.toString(), content: kept, createdAt: DateTime.now(), cites: cites));
      } else {
        // (it may say what is in another note, and has to go into the block of that one if it is locked)
        final drawn = {...others, widget.noteId}..removeAll([for (final c in cites) c.noteId]);
        await keepMade(widget.repository, keptKind, kept, [...cites, for (final id in drawn) CitedPlace(id)], noteId: widget.noteId);
      }
      await _refreshDbStamp();
    });
    if (!mounted) return;
    _generatedTick.value++;
    final wide = MediaQuery.of(context).size.width >= _sidePanelFrom;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text.verbatim(tr('Kept with the note')),
        action: !(_assistantOpen && wide && _assistantMade.value) ? SnackBarAction(label: tr('Show'), onPressed: _showMade) : null,
      ));
  }

  void _showAdded(String message) => ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text.verbatim(message)));

  /// An answer of the assistant, as a text box near the top of the page on screen.
  void _addAnswerToNote(String text, {_Placing? placing}) {
    final (page, scrolled) = _visiblePage();
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final body = placing?.text ?? text;
    _addTextBoxAt(page, Offset(_visibleLeft + 40, scrolled + 40), initialText: body, id: id);
    final box = _textBoxesPerPage[page]?.where((b) => b.id == id).firstOrNull;
    if (placing != null && box != null) {
      box.controller.attributes.add(TextSpanAttribute(start: 0, end: body.length, type: AttributeType.origin, value: placing.id));
      box.controller.attributesChanged();
      unawaited(_keepPlaced(placing, body, box.controller));
    }
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text.verbatim(_infinite ? tr('Added to the canvas') : tr('Added to page {n}', {'n': page + 1}))));
  }
}

/// What the assistant can do with the note that is open. It is the API of the extensions, for the whole note instead of a selection.
class _EditorAgentApi extends ExtensionApi with LibraryApi, NotesReadApi, ManageNotesApi, _EditorWideApi, StudyPlansApi implements WorkCheckApi, UndoApi, PlacingApi {
  @override
  final _FixedPageNoteEditorState _editor;

  _EditorAgentApi(this._editor);

  @override
  StudyPlanner? get studyPlans => _editor.widget.planner;

  @override
  Future<String> checkWork(int? page) => _editor._math.checkWork(page);

  @override
  bool get writesAreAi => true;

  @override
  Future<String> undoAssistant({bool all = false}) async {
    if (!_editor.mounted) throw ExtensionError('The note was closed.');
    if (!_editor._agentCanUndo) throw ExtensionError('The note is shown for reading only: nothing can be changed in it now.');
    return toldUndone(_editor._undoLastAgentTurn(all: all), all: all);
  }

  @override
  Future<Map<String, Object?>> note() async {
    await _editor._saveNow();
    final id = _editor.widget.noteId;
    return {'id': id, 'title': _editor._titleController.text, 'text': await _editor.widget.repository.text.noteText(id, limit: 20000)};
  }

  @override
  Future<void> insertText(String text) => _wrote(() => _editor._agentInsertAnywhere(text));

  @override
  Future<int> replaceText(String find, String replacement, {bool all = false}) =>
      _wrote(() async => _editor._agentEdit(() => replaceNoteText(_editor._agentTexts(), find, replacement, all: all, keepNumbers: true)));

  /// (not marked as written by the AI: the words are the person's, they only stand elsewhere)
  @override
  Future<bool> moveText(String text, {String? after, String? before, bool atStart = false, bool atEnd = false}) async =>
      _editor._agentEdit(() => moveNoteText(_editor._agentTexts(), text, after: after, before: before, atStart: atStart, atEnd: atEnd));

  /// (not marked as written by the AI either, for the same reason)
  @override
  Future<({bool changed, List<String> apart})> arrangeText(String text) async => _editor._agentEdit(() => arrangeNoteText(_editor._agentTexts(), text));

  @override
  Future<String?> sectionOf(String heading) async => _editor.mounted ? sectionOfNoteText(_editor._agentTexts(), heading) : null;

  @override
  Future<String> placeOfText(String text) async => _editor.mounted ? placeOfNoteText(_editor._agentTexts(), text) : '';

  @override
  Future<String> formatText(Map<String, Object?> options) async {
    final format = NoteFormat.fromJson(options);
    return _editor._agentEdit(() => formatNoteText(_editor._agentTexts(), format));
  }

  @override
  Future<void> setTitle(String title) async => _editor._agentEdit(() => _editor._titleController.text = title);

  @override
  Future<void> addTask(String title, {String? due}) async {
    final add = _editor.widget.onAddTask;
    if (add == null) throw ExtensionError('Tasks cannot be added here.');
    await add(title, due == null ? null : DateTime.parse(due));
  }

  @override
  Future<void> copy(String text) => Clipboard.setData(ClipboardData(text: text));
}

/// The calls of the extension API that reach past the selection: they work the same for the assistant and for the tools of extensions.
mixin _EditorWideApi on ExtensionApi, LibraryApi, NotesReadApi, ManageNotesApi {
  _FixedPageNoteEditorState get _editor;

  /// Does a write of text, marked as the assistant's where it is ([writesAreAi]).
  Future<T> _wrote<T>(Future<T> Function() change) => writesAreAi ? _editor._aiWrite(change) : change();

  @override
  NoteRepository get managedNotes => _editor.widget.repository;

  @override
  TagRepository? get managedTags => _editor.widget.tags;

  @override
  bool isOpenNote(String id) => id == _editor.widget.noteId || managedEditor(id) != null;

  @override
  NoteHistory? get managedHistory => _editor.widget.history;

  @override
  NoteEditorHandle? managedEditor(String id) =>
      id == _editor.widget.noteId || !_editor.mounted ? null : _editor.context.getInheritedWidgetOfExactType<AppScope>()?.services.navigation.editorOf(id);

  @override
  NoteRepository get notesRepository => _editor.widget.repository;

  @override
  TaskRepository? get libraryTasks => _editor.widget.tasks;

  @override
  ReminderService? get libraryReminders => _editor.widget.reminders;

  @override
  CalendarAccess? get libraryCalendar => _editor.widget.calendar;

  @override
  String? get libraryNoteId => _editor.widget.noteId;

  @override
  Future<void> insertTextAt(String text, {String? after, String? before, bool atStart = false}) async {
    if (atStart && _editor._documentController.text.trim().isEmpty) {
      // (a page with its text in text boxes starts with the topmost one; without any text there is nothing to be at the start of: the
      // text goes where text goes in the note)
      final first = _editor._isBlank && !_editor._infinite ? topTextBox((_editor._textBoxesPerPage[0] ?? const []).where((b) => !_editor._inGutter(b) && _editor._layers.byId(b.layer).editable)) : null;
      return _wrote(() async => first == null ? _editor._agentInsert(text) : _editor._agentEdit(() => insertNoteText([first.controller], text, atStart: true)));
    }
    await _wrote(() async => _editor._agentEdit(() => insertNoteText(_editor._agentTexts(), text, after: after, before: before, atStart: atStart)));
  }

  @override
  Future<String> inspectText(String target) async {
    final parts = _editor._agentParts();
    return describeNoteFormatting([for (final p in parts) p.text], [for (final p in parts) p.label], target: target);
  }

  @override
  Future<void> addTags(List<String> tags) async {
    final repository = _editor.widget.tags;
    if (repository == null) throw ExtensionError('Tags cannot be set here.');
    final id = _editor.widget.noteId;
    await repository.setTags(id, {...await repository.tagsOf(id), ...tags});
  }

  @override
  Future<void> moveToFolder(String? folder) async =>
      _editor.widget.repository.moveNote(_editor.widget.noteId, folder == null ? null : (await folderNamed(folder)).id);

  // ---- pages

  @override
  Future<List<Map<String, Object?>>> pages() async {
    final e = _editor;
    if (e._infinite) throw ExtensionError('This note is an infinite canvas: it has no pages.');
    return [
      for (var i = 0; i < e._pageCount; i++)
        {
          'page': i + 1,
          'kind': e._isDocumentPage(i) ? 'written' : (e._isBlank ? 'notebook' : 'pdf'),
          'strokes': (e._strokesPerPage[i] ?? const []).length,
          'textBoxes': (e._textBoxesPerPage[i] ?? const []).length,
          'images': (e._imagesPerPage[i] ?? const []).length,
          'width': e._paperWidth.round(),
          'height': e._heightOf(i).round(),
        },
    ];
  }

  @override
  Future<List<Map<String, Object?>>> inkStrokes({int? page, List<double>? box}) async {
    final e = _editor;
    if (e._infinite) throw ExtensionError('This note is an infinite canvas: it has no pages.');
    final i = (page ?? e._visiblePage().$1 + 1) - 1;
    if (i < 0 || i >= e._pageCount) throw ExtensionError('There is no page ${i + 1}: the note has ${e._pageCount} pages.');
    double r(double v) => (v * 10).roundToDouble() / 10;
    return [
      for (final s in (e._strokesPerPage[i] ?? const []).where((s) => box == null || s.points.any((p) => p.dx >= box[0] && p.dx <= box[2] && p.dy >= box[1] && p.dy <= box[3])).take(300))
        {
          'points': [for (final p in s.points.take(500)) [r(p.dx), r(p.dy)]],
          'color': colorToHex(s.color),
          'width': s.width,
        },
    ];
  }

  /// Makes sure the pages of the note can be shaped at all, and the page number [page] (from 1; one past the last when [end]) is one.
  void _shapable(int page, {bool end = false}) {
    final e = _editor;
    if (!e.mounted) throw ExtensionError('The note was closed.');
    if (!e._canShapePages) throw ExtensionError('The pages of this note cannot be changed (it is a canvas, or a PDF that cannot be rewritten).');
    if (page < 1 || page > e._pageCount + (end ? 1 : 0)) throw ExtensionError('There is no page $page: the note has ${e._pageCount} pages.');
  }

  @override
  Future<int> addPage({int? at}) async {
    final e = _editor;
    _shapable(at ?? 1, end: true);
    // (a notebook always ends with a blank page: adding one at its end is having it)
    if (at == null && e._isBlank) return e._pageCount;
    final index = at == null ? e._pageCount : at - 1;
    if (e._isBlank && e._isDocumentPage(index)) throw ExtensionError('Page 1 holds the written document: add the page after it.');
    e._agentPages = true;
    await e._insertPage(index);
    e._scheduleSave();
    return index + 1;
  }

  @override
  Future<void> deletePage(int page) async {
    final e = _editor;
    _shapable(page);
    if (e._isDocumentPage(page - 1)) throw ExtensionError('Page $page holds the written document: it cannot be deleted. Take the text out instead.');
    if (!e._isBlank && e._pageCount < 2) throw ExtensionError('A PDF cannot have no pages.');
    e._agentPages = true;
    await e._deletePage(page - 1);
    e._scheduleSave();
  }

  @override
  Future<void> movePage(int page, int to) async {
    final e = _editor;
    _shapable(page);
    _shapable(to);
    // (in a note from a PDF the written document goes with its page)
    if (e._isBlank && (e._isDocumentPage(page - 1) || e._isDocumentPage(to - 1))) throw ExtensionError('Page 1 holds the written document: it stays where it is.');
    e._agentPages = true;
    await e._movePageTo(page - 1, to - 1);
    e._scheduleSave();
  }

  // ---- folders and the library

  // ---- flashcards

  @override
  Future<int> addCards(List<Map<String, String>> cards) async {
    final repository = _editor.widget.cards;
    if (repository == null) throw ExtensionError('Flashcards cannot be made here.');
    final validated = <Flashcard>[];
    for (final c in cards) {
      final front = c['front'];
      final back = c['back'];
      if (front == null || back == null) {
        throw ExtensionError('Each flashcard needs "front" and "back" strings.');
      }
      validated.add(Flashcard(front, back));
    }
    return repository.addAll(_editor.widget.noteId, validated);
  }

  // ---- text boxes, pictures, drawing and the paper

  /// The page number [page] (from 1) as an index; the page in view when null.
  int _pageIndexOf(int? page) {
    final e = _editor;
    if (!e.mounted) throw ExtensionError('The note was closed.');
    if (page == null) return e._visiblePage().$1.clamp(0, e._pageCount - 1);
    if (page < 1 || page > e._pageCount) throw ExtensionError('There is no page $page: the note has ${e._pageCount} pages.');
    return page - 1;
  }

  double _round(double v) => (v * 10).roundToDouble() / 10;

  TextBoxWidgetModel _boxOf(String id) {
    for (final boxes in _editor._textBoxesPerPage.values) {
      for (final b in boxes) {
        if (b.id == id && !_editor._inGutter(b)) return b;
      }
    }
    throw ExtensionError('There is no text box with the id "$id". textBoxes.list has the ids.');
  }

  @override
  Future<List<Map<String, Object?>>> textBoxes() async => [
        for (final page in _editor._textBoxesPerPage.keys.toList()..sort())
          for (final b in _editor._textBoxesPerPage[page]!)
            if (!_editor._inGutter(b))
              {
                'id': b.id,
                'page': page + 1,
                'x': _round(b.position.dx),
                'y': _round(b.position.dy),
                'width': _round(b.size.width),
                'text': b.controller.text.length > 200 ? '${b.controller.text.substring(0, 200)}...' : b.controller.text,
              },
      ];

  @override
  Future<String> addTextBox(String text, {int? page, double? x, double? y, double? width}) async {
    final e = _editor;
    final index = _pageIndexOf(page);
    if (!e._drawingLayer.editable) throw ExtensionError('The layer in use is hidden or locked: nothing can be added to it.');
    if (e._infinite && index != 0) throw ExtensionError('A canvas has one page.');
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final at = page == null && x == null && y == null ? Offset(e._visibleLeft + 40, e._visiblePage().$2 + 40) : Offset(x ?? 40, y ?? 40);
    await _wrote(() async => e._agentEdit(() => e._addTextBoxAt(index, at, initialText: text, id: id, width: width ?? 260)));
    return id;
  }

  @override
  Future<void> moveTextBox(String id, {int? page, double? x, double? y, double? width}) async {
    final e = _editor;
    final box = _boxOf(id);
    final to = page == null ? null : _pageIndexOf(page);
    e._agentEdit(() {
      if (width != null) box.size = Size(width, box.size.height);
      box.position = Offset(math.max(0, x ?? box.position.dx), math.max(0, y ?? box.position.dy));
      if (to != null) {
        for (final boxes in e._textBoxesPerPage.values) {
          boxes.remove(box);
        }
        e._textBoxesPerPage.putIfAbsent(to, () => []).add(box);
      }
    });
  }

  @override
  Future<void> deleteTextBox(String id) async {
    final e = _editor;
    final box = _boxOf(id);
    e._agentEdit(() {
      for (final boxes in e._textBoxesPerPage.values) {
        boxes.remove(box);
      }
      if (e._activeSelectedBox == box) e._activeSelectedBox = null;
    });
  }

  ({int page, ImageItem image}) _imageOf(String id) {
    for (final entry in _editor._imagesPerPage.entries) {
      for (final m in entry.value) {
        if (m.id == id) return (page: entry.key, image: m);
      }
    }
    throw ExtensionError('There is no picture with the id "$id". images.list has the ids.');
  }

  @override
  Future<List<Map<String, Object?>>> images() async => [
        for (final page in _editor._imagesPerPage.keys.toList()..sort())
          for (final m in _editor._imagesPerPage[page]!)
            {'id': m.id, 'page': page + 1, 'x': _round(m.position.dx), 'y': _round(m.position.dy), 'width': _round(m.size.width), 'height': _round(m.size.height)},
      ];

  @override
  Future<void> moveImage(String id, {int? page, double? x, double? y, double? width}) async {
    final e = _editor;
    final found = _imageOf(id);
    final to = page == null ? null : _pageIndexOf(page);
    e._agentEdit(() {
      final m = found.image;
      if (width != null) {
        final w = math.max(ImageItemWidget.minWidth, width);
        m.size = Size(w, w / m.aspect);
      }
      m.position = Offset(math.max(0, x ?? m.position.dx), math.max(0, y ?? m.position.dy));
      if (to != null && to != found.page) {
        e._imagesPerPage[found.page]?.remove(m);
        e._imagesPerPage.putIfAbsent(to, () => []).add(m);
      }
    });
  }

  @override
  Future<void> deleteImage(String id) async {
    final e = _editor;
    final found = _imageOf(id);
    e._agentEdit(() => e._imagesPerPage[found.page]?.remove(found.image));
  }

  @override
  Future<int> drawStrokes(List<Map<String, Object?>> strokes, {int? page}) async {
    final e = _editor;
    final index = _pageIndexOf(page);
    if (!e._drawingLayer.editable) throw ExtensionError('The layer in use is hidden or locked: nothing can be drawn on it.');
    final drawn = parseDrawnStrokes(strokes, color: e._selectedPenColor, width: e._strokeWidth);
    for (final s in drawn) {
      s.author = e._authorship.current;
    }
    if (drawn.isEmpty) return 0;
    e._agentEdit(() {
      e._strokesPerPage.putIfAbsent(index, () => []).addAll(drawn);
      e._undoStack.push(UndoStep(
        () => e._strokesPerPage[index]?.removeWhere(drawn.contains),
        () => e._strokesPerPage.putIfAbsent(index, () => []).addAll(drawn),
      ));
    });
    return drawn.length;
  }

  @override
  Future<String> setupPage(Map<String, Object?> options) async {
    final e = _editor;
    if (!e.mounted) throw ExtensionError('The note was closed.');
    if (!e._isBlank || e._infinite) throw ExtensionError('The paper of this note cannot be set up (it is a PDF or a canvas).');
    final said = <String>[];
    PageFormat? format;
    bool? landscape;
    PageBackground? background;
    final paper = options['paper'];
    if (paper != null) {
      format = PageFormat.papers.where((f) => f.name == '$paper'.toLowerCase().trim()).firstOrNull ??
          (throw ExtensionError('"paper" has to be one of: ${PageFormat.papers.map((f) => f.name).join(', ')}.'));
    }
    final orientation = options['orientation'];
    if (orientation != null) {
      if (orientation != 'portrait' && orientation != 'landscape') throw ExtensionError('"orientation" has to be portrait or landscape.');
      landscape = orientation == 'landscape';
    }
    final back = options['background'];
    if (back != null) {
      background = PageBackground.values.where((b) => b.name == '$back'.toLowerCase().trim()).firstOrNull ??
          (throw ExtensionError('"background" has to be one of: ${PageBackground.values.map((b) => b.name).join(', ')}.'));
    }
    final margins = options['margins'];
    final units = <String, double>{};
    if (margins != null) {
      if (margins is! Map) throw ExtensionError('"margins" has to be {left, right, top, bottom} in millimetres.');
      for (final entry in margins.entries) {
        final side = entry.key, mm = entry.value;
        if (!const ['left', 'right', 'top', 'bottom'].contains(side) || mm is! num || !mm.isFinite || mm < 0 || mm > 80) {
          throw ExtensionError('"margins" has to be {left, right, top, bottom}, each a number of millimetres from 0 to 80.');
        }
        units[side as String] = mm * PageFormat.a4Units / 210;
      }
    }
    if (format == null && landscape == null && background == null && units.isEmpty) throw ExtensionError('Say at least one of "paper", "orientation", "background" and "margins".');
    e._agentEdit(() {
      if (format != null) e._pageFormat = format;
      if (landscape != null) e._landscape = landscape;
      if (background != null) e._background = background;
      if (units['left'] != null) e._marginLeft = units['left']!;
      if (units['right'] != null) e._marginRight = units['right']!;
      if (units['top'] != null) e._marginTop = units['top']!;
      if (units['bottom'] != null) e._marginBottom = units['bottom']!;
    });
    if (format != null) said.add('paper ${format.label}');
    if (landscape != null) said.add(landscape ? 'landscape' : 'portrait');
    if (background != null) said.add('${background.label} paper');
    if (units.isNotEmpty) said.add('margins');
    return said.join(', ');
  }

  // ---- tracked changes and stars

  @override
  Future<int> resolveChanges({required bool accept}) async {
    final e = _editor;
    return e._agentEdit(() {
      var settled = 0;
      for (final text in e._agentTexts()) {
        final edits = decideChanges(text.text, accept: accept);
        if (edits.isEmpty) continue;
        text.replaceRanges(edits);
        settled += edits.length;
      }
      if (settled == 0) throw ExtensionError('The note has no tracked changes ({++put in++} or {--taken out--}).');
      return settled;
    });
  }

  // ---- the text of PDFs

  /// The page texts of the PDF of this note ([id] null: the open one, as it is shown; else as the app read it), or fails.
  Future<List<String>> _pdfPages(String? id) async {
    final e = _editor;
    if (!(notesScope?.contains(id ?? e.widget.noteId) ?? true)) throw ExtensionError('That note is not one of the sources chosen for this conversation.');
    if (id != null && id != e.widget.noteId) {
      final pages = await e.widget.repository.text.pdfPages(id);
      if (pages != null) onNoteGiven?.call(id);
      return pages ?? (throw ExtensionError('There is no PDF to read in that note (it is not a PDF note, it is locked, or the app has not read its text yet).'));
    }
    final pages = await e._readPdfPageTexts();
    if (pages != null && pages.isNotEmpty) return pages;
    final stored = await e.widget.repository.text.pdfPages(e.widget.noteId);
    return stored ?? (throw ExtensionError('This note has no PDF.'));
  }

  @override
  Future<String> readPdf({String? id, int? from, int? to}) async => readPdfPages(await _pdfPages(id), from: from, to: to);

  @override
  Future<List<Map<String, Object?>>> searchPdf(String query, {String? id}) async => searchPdfPages(await _pdfPages(id), query);
}
