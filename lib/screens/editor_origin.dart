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
      if (!_originShown || !_originRecords.values.any((r) => r.sources.any((s) => s.note == id || (id == widget.noteId && s.note == '')))) return;
      _originTimer?.cancel();
      _originTimer = Timer(const Duration(seconds: 2), () => unawaited(_loadOrigins()));
    });
  }

  void _disposeOrigin() {
    _originTimer?.cancel();
    _originSaves?.cancel();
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

  /// Reads the records of the spans in the note, and tells which are out of date.
  Future<void> _loadOrigins() async {
    if (!mounted || !_hasOriginSpans) return;
    if (_originLoading) {
      _originLoadAgain = true;
      return;
    }
    _originLoading = true;
    try {
      do {
        _originLoadAgain = false;
        final ids = {for (final p in _originPlaces()) p.run.id};
        _originAsked.addAll(ids);
        final records = <String, OriginRecord>{};
        for (final row in await widget.repository.ai.of(widget.noteId, kind: NoteAiRow.originKind)) {
          final record = OriginRecord.fromRow(row);
          if (record != null && ids.contains(record.id)) records[record.id] = record;
        }
        final names = await originNames(widget.repository);
        final stale = <String>{};
        for (final record in records.values) {
          if (await originStale(widget.repository, widget.noteId, record)) stale.add(record.id);
        }
        if (!mounted) return;
        _originRecords = records;
        _originNames = names;
        _originStaleIds = stale;
        _margin.refreshSoon();
      } while (_originLoadAgain && mounted);
    } catch (e) {
      debugPrint('where the text of the assistant came from could not be read: $e');
    } finally {
      _originLoading = false;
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

  bool _canOpenSource(OriginSource s) => s.note != null && (s.note!.isEmpty || s.note == widget.noteId ? s.page != null : _originNames.containsKey(s.note));

  Future<void> _openSource(OriginSource s) async {
    final note = s.note!.isEmpty ? widget.noteId : s.note!;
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
    final prompt = await originAgainPrompt(widget.repository, widget.noteId, record, old.substring(heading.length));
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
      answer = (await provider.complete(prompt, maxTokens: (old.length ~/ 2 + 400).clamp(450, 4000), cancel: cancel)).trim();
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
    await _saveNow();
    final sources = <OriginSource>[];
    final cites = <CitedPlace>[];
    for (final s in was.sources) {
      final of = s.note == null ? null : (s.note!.isEmpty ? widget.noteId : s.note!);
      if (of == null) {
        sources.add(s);
        continue;
      }
      final digest = await placeDigest(widget.repository, of, s.page, s.anchor);
      sources.add(OriginSource(s.n, s.note, page: s.page, anchor: s.anchor, quote: s.quote, digest: digest));
      cites.add(CitedPlace(of, page: s.page, anchor: s.anchor));
    }
    final record = OriginRecord(id: id, at: DateTime.now(), from: was.from, ask: was.ask, textHash: originTextHash(text), words: originWords(text), sources: sources);
    await widget.repository.keepAi(NoteAiRow(noteId: widget.noteId, kind: NoteAiRow.originKind, key: id, content: record.content, createdAt: record.at, cites: cites));
    await _adoptStamp();
    _originAsked.add(id);
    await _loadOrigins();
  }

  // ---- placing text

  /// What [text] of the assistant is put in the note as: the record it gets, the text with its citations leading to their sources,
  /// and what was asked.
  _Placing _placing(String text) {
    final id = NoteRepository.newId();
    final messages = _assistant?.messages ?? const <ChatMessage>[];
    final at = messages.lastIndexWhere((m) => !m.fromUser && m.text.trim() == text);
    final check = at < 0 ? null : messages[at].check;
    final cited = check != null && check.cited ? check.sources : null;
    final asked = at < 0 ? '' : messages.take(at).where((m) => m.fromUser).lastOrNull?.text ?? '';
    final others = at >= 0 && (messages[at].drew?.any((n) => n != widget.noteId) ?? false);
    return (id: id, raw: text, text: cited == null ? text : linkCitations(check!.display.trim(), cited.length, id), cited: cited, ask: asked, others: others, model: widget.ai?.provider?.id ?? '');
  }

  /// Keeps the record of a text that was just put in, or takes the mark off again when the person wrote it themselves.
  Future<void> _keepPlaced(_Placing placing, String placed, RichInlineTextController into) async {
    _flushMeta();
    final mark = _undoStack.mark; // (the text is the step before this)
    await _saveNow();
    final row = await originRow(widget.repository, widget.noteId, placing.id, placed, raw: placing.raw, cited: placing.cited, ask: placing.ask, others: placing.others, model: placing.model);
    if (!mounted) return;
    if (row == null) {
      into.attributes.removeWhere((a) => a.type == AttributeType.origin && a.value == placing.id);
      into.attributesChanged();
      _recordMeta();
      _undoStack.joinSince(mark - 1);
      return;
    }
    await widget.repository.keepAi(row);
    await _adoptStamp();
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
    unawaited(() async {
      await _saveNow();
      await keepAgentOrigin(widget.repository, widget.noteId, id, said, model: widget.ai?.provider?.id ?? '');
      if (!mounted) return;
      await _adoptStamp();
      _originAsked.add(id);
      await _loadOrigins();
    }());
    return result;
  }
}

/// A text of the assistant that is being put into the note.
typedef _Placing = ({String id, String raw, String text, List<CitedSource>? cited, String ask, bool others, String model});
