part of 'fixed_page_note_editor.dart';

/// Text the assistant put into the note keeps where it came from: the span in the text names a record kept with the note (see
/// `lib/ai/origin.dart`), the margin shows it (see `lib/margin/margin_ai.dart`), and from there it can be made again or taken as the
/// person's own. Nothing is read or worked out for a note that has no such span.

/// A stretch of text of the open note that the assistant made.
typedef _OriginPlace = ({RichInlineTextController text, TextBoxWidgetModel? box, int page, OriginRun run});

extension _EditorOrigin on _FixedPageNoteEditorState {
  void _initOrigin() {
    _documentController.originMemory = _originMemory;
    _documentController.addListener(_originChanged);
    // (a passage a text was made from may be in any note: looked at a moment after a save)
    _originSaves = widget.repository.saved.listen((id) {
      if (!_originShown || !_originRecords.values.any((r) => r.sources.any((s) => _sourceNote(s) == id))) return;
      _originDue.add(id);
      _originWait();
    });
    // (a source that is locked is no longer named; locking is no save)
    _originLocks = RepoChanges.shared.stream.listen((c) {
      if (c.kind != RepoKind.note || !_originShown || !_originRecords.values.any((r) => r.sources.any((s) => c.ids.contains(s.note)))) return;
      unawaited(_loadOrigins());
    });
  }

  String? _sourceNote(OriginSource s) => s.note == '' ? widget.noteId : s.note;

  /// The check waits until the person has left the note alone for a while.
  void _originWait() {
    _originTimer?.cancel();
    _originTimer = Timer(const Duration(seconds: 8), () => _penDown ? _originWait() : unawaited(_loadOrigins()));
  }

  /// Something was written: a check that is waiting waits anew.
  void _originHeld() {
    if (_originTimer?.isActive ?? false) _originWait();
  }

  /// A reader of notes that takes the open one from memory.
  OriginReader _originReader() {
    final noteId = widget.noteId;
    return OriginReader(widget.repository, open: (id) => mounted && id == noteId && _loaded ? _liveNote() : null);
  }

  void _disposeOrigin() {
    _originTimer?.cancel();
    _originSaves?.cancel();
    _originLocks?.cancel();
  }

  Iterable<({String text, List<TextSpanAttribute> attributes})> _originTexts() => [
        (text: _documentController.text, attributes: _documentController.attributes),
        for (final boxes in _textBoxesPerPage.values)
          for (final b in boxes) (text: b.text, attributes: b.attributes),
      ];

  bool get _hasOriginSpans => hasOrigin(_documentController.attributes) || _textBoxesPerPage.values.any((l) => l.any((b) => hasOrigin(b.attributes)));

  List<_OriginPlace> _originPlaces() => [
        if (_documentAt case final page? when hasOrigin(_documentController.attributes))
          for (final run in originRuns(_documentController.text, _documentController.attributes)) (text: _documentController, box: null, page: page, run: run),
        for (final e in _textBoxesPerPage.entries)
          for (final b in e.value)
            if (hasOrigin(b.attributes))
              for (final run in originRuns(b.text, b.attributes)) (text: b.controller, box: b, page: e.key, run: run),
      ];

  /// A text changed: the margin is made again when there is, or was, a mark to move.
  void _originChanged() {
    final has = _hasOriginSpans;
    if (!has && !_originShown) return;
    _originShown = has;
    _margin.refreshSoon();
  }

  /// Reads the records of the spans in the note, and tells which are out of date: those not looked at yet, and those with a source
  /// in a note that was saved since. What is known of the others is kept.
  Future<void> _loadOrigins() async {
    if (!mounted || !_hasOriginSpans) return;
    if (_originLoading) {
      _originLoadAgain = true;
      return;
    }
    _originLoading = true;
    final reader = _originReader();
    try {
      do {
        _originLoadAgain = false;
        final due = {..._originDue};
        _originDue.clear();
        final ids = {for (final p in _originPlaces()) p.run.id};
        _originAsked.addAll(ids);
        final records = {..._originRecords};
        for (final row in await widget.repository.ai.of(widget.noteId, kind: NoteAiRow.originKind)) {
          final record = OriginRecord.fromRow(row);
          if (record != null && ids.contains(record.id)) records[record.id] = record;
        }
        bool touched(OriginRecord r) => r.sources.any((s) => due.contains(_sourceNote(s)));
        // (a record whose text is not in the note now is looked at again when its text comes back)
        for (final r in records.values.where((r) => !ids.contains(r.id) && touched(r))) {
          _originChecked.remove(r.id);
          _originAsked.remove(r.id);
        }
        final check = [for (final r in records.values) if (ids.contains(r.id) && (!_originChecked.contains(r.id) || touched(r))) r];
        final stale = {..._originStaleIds}..removeAll([for (final r in check) r.id]);
        if (check.isNotEmpty) stale.addAll(await originStaleOf(reader, widget.noteId, check));
        _originChecked.addAll([for (final r in check) r.id]);
        final key = await originNamesKey(widget.repository, records.values);
        final names = key == _originNamesFor ? _originNames : await originNames(widget.repository);
        if (!mounted) return;
        _originRecords = records;
        _originNames = names;
        _originNamesFor = key;
        _originStaleIds = stale;
        _margin.refreshSoon();
      } while (_originLoadAgain && mounted);
    } catch (e) {
      debugPrint('where the text of the assistant came from could not be read: $e');
    } finally {
      _originLoading = false;
      await reader.dispose();
    }
  }

  List<AiSpan> _aiSpans() {
    final places = _originPlaces();
    if (places.isEmpty) return const [];
    _originShown = true;
    // (a span that is new here: its record is read)
    if (places.any((p) => !_originAsked.contains(p.run.id))) unawaited(Future.microtask(_loadOrigins));
    final canChange = !_documentController.readingView;
    final all = <String, StringBuffer>{};
    for (final p in places) {
      (all[p.run.id] ??= StringBuffer()).write('${p.text.text.substring(p.run.start, p.run.end)}\n');
    }
    final seen = <String, int>{};
    return [
      for (final p in places)
        () {
          final record = _originRecords[p.run.id];
          final text = p.text.text.substring(p.run.start, p.run.end);
          final share = record == null ? 0.0 : originEdited(record, text, '${all[p.run.id]}');
          final n = seen[p.run.id] = (seen[p.run.id] ?? -1) + 1;
          final box = p.box;
          return AiSpan(
            key: '${p.run.id}:$n',
            page: p.page,
            doc: box == null ? DocBlock.at(p.run.start) : null,
            block: box == null ? null : 'ai:${box.id}',
            bounds: box == null ? null : Rect.fromLTWH(box.position.dx, box.position.dy, box.size.width, math.max(box.size.height, 32)),
            at: record?.at,
            outOfDate: record != null && _originStaleIds.contains(p.run.id),
            edited: record != null && record.textHash.isNotEmpty && originTextHash(text) != record.textHash,
            mostly: share > 0.5,
            sources: [
              for (final s in record?.sources ?? const <OriginSource>[])
                (n: s.n, name: originSourceName(s, widget.noteId, _originNames), open: _canOpenSource(s) ? () => unawaited(_openSource(s)) : null),
            ],
            makeAgain: canChange && record != null && record.sources.isNotEmpty && widget.ai != null ? () => unawaited(_makeAgain(p.run.id, p.box, p.run.start)) : null,
            makeMine: canChange ? () => _makeMine(p.box, p.run.id, p.run.start) : null,
          );
        }(),
    ];
  }

  bool _canOpenSource(OriginSource s) => s.note != null && (s.note!.isEmpty || s.note == widget.noteId ? s.page != null || CitedPlace('', anchor: s.anchor).moment != null : _originNames.containsKey(s.note));

  Future<void> _openSource(OriginSource s) async {
    final note = s.note!.isEmpty ? widget.noteId : s.note!;
    if (CitedPlace(note, anchor: s.anchor).moment case final at?) {
      _openCitedMoment(note, at.audioId, at.ms);
      return;
    }
    _openCitedSource(note, s.page, quote: s.quote.isEmpty ? null : s.quote);
  }

  /// A tapped citation of a text the assistant made (`ai:<record>/<n>`).
  Future<void> _openOriginLink(String id, int n) async {
    if (!_originRecords.containsKey(id)) {
      _originAsked.add(id);
      await _loadOrigins();
    }
    if (!mounted) return;
    final source = _originRecords[id]?.sources.where((s) => s.n == n).firstOrNull;
    if (source == null || !_canOpenSource(source)) {
      _showAdded(tr('This source cannot be opened here.'));
      return;
    }
    await _openSource(source);
  }

  /// The stretch of record [id] in [box] (null: the written document) nearest to where it was.
  _OriginPlace? _originPlace(String id, TextBoxWidgetModel? box, int near) {
    final found = _originPlaces().where((p) => p.run.id == id && identical(p.box, box)).toList()..sort((a, b) => (a.run.start - near).abs().compareTo((b.run.start - near).abs()));
    return found.firstOrNull;
  }

  /// Goes to the page with the text of record [id].
  void _showOrigin(String id) {
    final place = _originPlaces().where((p) => p.run.id == id).firstOrNull;
    if (place != null && !_infinite) _jumpToPage(place.page);
  }

  /// Takes the mark off a stretch: the words are the person's. One step to take back.
  void _makeMine(TextBoxWidgetModel? box, String id, int near) {
    final place = _originPlace(id, box, near);
    if (place == null || _documentController.readingView) return;
    _flushMeta();
    final run = place.run;
    place.text.attributes.removeWhere((a) => a.type == AttributeType.origin && a.value == id && a.start < run.end && a.end > run.start);
    place.text.attributesChanged();
    _recordMeta();
    _scheduleSave();
    _margin.refresh();
  }

  /// Writes a stretch anew from its passages as they are now, in its place, as one step to take back.
  Future<void> _makeAgain(String id, TextBoxWidgetModel? box, int near) async {
    final record = _originRecords[id];
    var place = _originPlace(id, box, near);
    final provider = widget.ai?.provider;
    if (record == null || place == null || _documentController.readingView) return;
    if (provider == null || provider.state != ProviderState.ready) {
      _showAdded(tr('To ask about it, set up the AI in the settings.'));
      return;
    }
    var old = place.text.text.substring(place.run.start, place.run.end);
    if (record.textHash.isNotEmpty && originTextHash(old) != record.textHash) {
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => PlatformAlertDialog(
          key: const ValueKey('make-again-ask'),
          title: Text(tr('Make again?')),
          content: Text(tr('You have changed this text. Making it again replaces your changes; undo brings them back.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
            FilledButton(key: const ValueKey('make-again-yes'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Make again'))),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    await _saveNow(); // (the passages are read as they are now)
    // (a heading the app put above it stays)
    final heading = RegExp(r'^#{1,6} [^\n]*\n+').firstMatch(old)?[0] ?? '';
    final reader = _originReader();
    final prompt = await originAgainPrompt(widget.repository, widget.noteId, record, old.substring(heading.length), reader: reader);
    await reader.dispose();
    if (!mounted) return;
    if (prompt == null) {
      _showAdded(tr('The passages it was made from cannot be read here.'));
      return;
    }
    final cancel = AiCancel();
    var waiting = true;
    final navigator = Navigator.of(context, rootNavigator: true);
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PlatformAlertDialog(
        key: const ValueKey('make-again-busy'),
        title: Text(tr('Making it again...')),
        content: const SizedBox(height: 4, child: LinearProgressIndicator()),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel')))],
      ),
    ).then((_) {
      if (waiting) cancel.cancel();
      waiting = false;
    }));
    var answer = '';
    String? problem;
    try {
      answer = (await AiService.completeWhole(provider, prompt, maxTokens: (old.length ~/ 2 + 600).clamp(800, 4000), cancel: cancel)).trim();
    } catch (e) {
      problem = userMessage(e);
    }
    if (waiting && mounted) {
      waiting = false;
      navigator.pop();
    }
    if (!mounted || cancel.cancelled) return;
    // (the note may have been changed while the answer was written)
    place = _originPlace(id, box, near);
    if (place == null || place.text.text.substring(place.run.start, place.run.end) != old) {
      _showAdded(tr('The text changed meanwhile: nothing was replaced.'));
      return;
    }
    if (problem != null || answer.isEmpty) {
      _showAdded(problem ?? tr('The model gave no answer.'));
      return;
    }
    final next = NoteRepository.newId();
    final count = record.sources.fold(0, (n, s) => math.max(n, s.n));
    final text = '$heading${linkCitations(answer, count, next)}';
    final c = place.text;
    final start = place.run.start, end = place.run.end;
    _flushMeta();
    c.replaceRanges([(start: start, end: end, text: text)]);
    c.attributes.removeWhere((a) => a.start >= start && a.end <= start + text.length);
    c.attributes.add(TextSpanAttribute(start: start, end: start + text.length, type: AttributeType.origin, value: next));
    c.attributesChanged();
    _recordMeta();
    _scheduleSave();
    // (a new record: undo brings back the old text with the old one)
    await _writeAgainOrigin(record, next, text);
  }

  Future<void> _writeAgainOrigin(OriginRecord was, String id, String text) async {
    // (as in _keepPlaced: closing the note does not lose the record)
    final repository = widget.repository, noteId = widget.noteId, reader = _originReader();
    await _saveNow();
    final sources = <OriginSource>[];
    final cites = <CitedPlace>[];
    for (final s in was.sources) {
      final of = s.note == null ? null : (s.note!.isEmpty ? noteId : s.note!);
      if (of == null) {
        sources.add(s);
        continue;
      }
      final digest = await placeDigest(repository, of, s.page, s.anchor, reader: reader);
      sources.add(OriginSource(s.n, s.note, page: s.page, anchor: s.anchor, quote: s.quote, digest: digest));
      cites.add(CitedPlace(of, page: s.page, anchor: s.anchor));
    }
    await reader.dispose();
    final record = OriginRecord(id: id, at: DateTime.now(), from: was.from, ask: was.ask, textHash: originTextHash(text), words: originWords(text), sources: sources);
    Future<void> keep() async {
      await repository.keepAi(NoteAiRow(noteId: noteId, kind: NoteAiRow.originKind, key: id, content: record.content, createdAt: record.at, cites: cites));
      if (mounted) await _refreshDbStamp();
    }
    if (mounted) {
      await _saveCtrl.enqueue(keep);
    } else {
      await keep();
    }
    if (!mounted) return;
    _originAsked.add(id);
    await _loadOrigins();
  }

  // ---- placing text

  /// What [text] of the assistant is put in the note as: the record it gets, the text with its citations leading to their sources,
  /// and what was asked.
  _Placing _placing(String text) {
    final id = NoteRepository.newId();
    final messages = _assistant?.messages ?? const <ChatMessage>[];
    // (an answer arrives as it is written outside the chat, see [webWritten])
    final at = messages.lastIndexWhere((m) => !m.fromUser && webWritten(m.text, m.web).trim() == text);
    final check = at < 0 ? null : messages[at].check;
    final cited = check != null && check.cited ? check.sources : null;
    final asked = at < 0 ? '' : messages.take(at).where((m) => m.fromUser).lastOrNull?.text ?? '';
    final others = at >= 0 && (messages[at].drew?.any((n) => n != widget.noteId) ?? false);
    return (id: id, raw: text, text: cited == null ? text : linkCitations(webWritten(check!.display, messages[at].web).trim(), cited.length, id), cited: cited, ask: asked, others: others, model: widget.ai?.provider?.id ?? '');
  }

  /// Keeps the record of a text that was just put in, or takes the mark off again when the person wrote it themselves.
  Future<void> _keepPlaced(_Placing placing, String placed, RichInlineTextController into) async {
    _flushMeta();
    final mark = _undoStack.mark; // (the text is the step before this)
    // (the record is kept also when the note is closed meanwhile: its text is saved with the mark)
    final repository = widget.repository, noteId = widget.noteId, reader = _originReader();
    await _saveNow();
    final row = await originRow(repository, noteId, placing.id, placed, raw: placing.raw, cited: placing.cited, ask: placing.ask, others: placing.others, model: placing.model, reader: reader);
    await reader.dispose();
    if (row != null) {
      Future<void> keep() async {
        await repository.keepAi(row);
        if (mounted) await _refreshDbStamp();
      }
      if (mounted) {
        await _saveCtrl.enqueue(keep);
      } else {
        await keep();
      }
    }
    if (!mounted) return;
    if (row == null) {
      into.attributes.removeWhere((a) => a.type == AttributeType.origin && a.value == placing.id);
      into.attributesChanged();
      _recordMeta();
      _undoStack.joinSince(mark - 1);
      return;
    }
    _originAsked.add(placing.id);
    await _loadOrigins();
  }

  /// Does [change], a write of the agent or of another program through MCP, and marks what it wrote; one step to take back.
  Future<T> _aiWrite<T>(Future<T> Function() change) async {
    _flushMeta();
    final mark = _undoStack.mark;
    final before = {for (final c in _agentTexts()) c: c.text};
    final result = await change();
    if (!mounted) return result;
    final id = NoteRepository.newId();
    final said = markOrigin([for (final c in _agentTexts()) (c, addedRanges(before[c] ?? '', c.text))], id);
    if (said.isEmpty) return result;
    _recordMeta();
    _scheduleSave();
    _undoStack.joinSince(mark);
    final repository = widget.repository, noteId = widget.noteId, model = widget.ai?.provider?.id ?? '';
    unawaited(() async {
      await _saveNow();
      Future<void> keep() async {
        await keepAgentOrigin(repository, noteId, id, said, model: model);
        if (mounted) await _refreshDbStamp();
      }
      if (mounted) {
        await _saveCtrl.enqueue(keep);
      } else {
        await keep();
      }
      if (!mounted) return;
      _originAsked.add(id);
      await _loadOrigins();
    }());
    return result;
  }
}

/// A text of the assistant that is being put into the note.
typedef _Placing = ({String id, String raw, String text, List<CitedSource>? cited, String ask, bool others, String model});
