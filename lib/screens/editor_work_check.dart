part of 'fixed_page_note_editor.dart';

/// "Check my work" (see [WorkCheck] and [WorkMarks]): the handwritten lines of a page are checked when the person asks (the starter in
/// the conversation, or the assistant's tool), and marked in the margin.
extension _EditorWorkCheck on _FixedPageNoteEditorState {
  /// The lines of writing of [page] as they are now, by the key of their strokes: the same lines the maths check reads.
  Map<String, Rect> _workLines(int page) => {
        for (final c in _workClusters.of(page, _strokesPerPage[page] ?? const <DrawingStroke>[], rows: true)) c.key: c.bounds,
      };

  /// Checks the work on [page] (from 0), marks the lines in the margin and gives back what was found. A check that is still going is
  /// stopped.
  Future<WorkResult> checkMyWork(int page, {AiCancel? cancel}) async {
    await ready;
    cancel ??= AiCancel();
    // (two checks of one turn have the same, which is not to be stopped by the second)
    if (!identical(_workCancel, cancel)) _workCancel?.cancel();
    _workCancel = cancel;
    final check = WorkCheck(
      rows: _workRows,
      again: _workAgain,
      ai: widget.ai,
      picture: _workPicture,
      maySend: _workMaySend,
    );
    final result = await check.run(page: page, cancel: cancel);
    if (!mounted || cancel.cancelled) return result;
    _workMarks.show(page, result);
    return result;
  }

  /// The margin and the badges of the maths check are brought up to date (only one of the two marks a line).
  void _workChanged() {
    if (!mounted) return;
    _margin.refresh();
    _inkShows(() {});
  }

  /// Whether the margin marks the line [key] of the maths check now.
  bool _workCovers(String key) => _margin.marks.any((m) => m.kind == 'work' && m.block == key);

  Future<List<WorkRow>> _workRows(int page, Rect? area, AiCancel? cancel) async {
    if (page < 0 || page >= _pageCount) return const [];
    await _reader.restore(); // (what was read at an earlier time is not read again)
    if (!mounted) return const [];
    final rows = [
      for (final c in _workClusters.of(page, _strokesPerPage[page] ?? const <DrawingStroke>[], rows: true))
        if (area == null || area.contains(c.bounds.center)) c,
    ];
    final reader = widget.math;
    final canRead = reader != null && reader.status == HandwritingStatus.installed;
    final out = <WorkRow>[];
    for (final row in rows.take(WorkCheck.maxLines + 1)) {
      if (cancel?.cancelled ?? false) break;
      final text = _ink?.lookupText(row.strokes);
      var latex = _ink?.lookupMath(row.strokes) ?? _workRead[row.key];
      // (a line that was read as words is not given to the checker)
      final words = WorkCheck.readAsWords(row, text);
      if (latex == null && canRead && !words) {
        try {
          Future<String> read() => reader.recognize(row.strokes);
          latex = _workRead[row.key] = (await (_ink?.exclusive(read) ?? read())).trim();
        } catch (e) {
          debugPrint('a line could not be read to check it: $e');
        }
        if (!mounted) return const [];
        await Future<void>.delayed(const Duration(milliseconds: 40)); // (the screen gets a turn)
      }
      out.add(WorkRow(key: row.key, bounds: row.bounds, latex: words ? null : latex, text: text));
    }
    return out;
  }

  /// The other readings of a line, for a mistake that may be a misreading.
  Future<List<String>> _workAgain(WorkRow row) async {
    final reader = widget.math;
    final known = _ink?.othersOf(row.key) ?? const <String>[];
    if (known.isNotEmpty || reader == null || reader.status != HandwritingStatus.installed) return known;
    final cluster = _workClusters.of(_pageOfWorkRow(row.key), _strokesPerPage[_pageOfWorkRow(row.key)] ?? const <DrawingStroke>[], rows: true).where((c) => c.key == row.key).firstOrNull;
    if (cluster == null) return const [];
    try {
      Future<List<String>> read() => reader.recognizeAgain(cluster.strokes);
      return await (_ink?.exclusive(read) ?? read());
    } catch (e) {
      debugPrint('a line could not be read again: $e');
      return const [];
    }
  }

  int _pageOfWorkRow(String key) => _strokesPerPage.keys.where((p) => _workLines(p).containsKey(key)).firstOrNull ?? 0;

  Future<AiImage?> _workPicture(int page, Rect area) async {
    if (!mounted || _infinite) return null;
    final shown = area.intersect(Rect.fromLTWH(0, 0, _paperWidth, _heightOf(page)));
    if (shown.isEmpty) return null;
    final png = await _picturePage(page, ImagePreset.web, seeThrough: false, area: shown, across: (shown.width * 2).clamp(64.0, 1024.0));
    return prepareAiImage(png, label: tr('Page {n}', {'n': page + 1}));
  }

  /// The writing of a locked note does not go to a service somewhere else.
  Future<bool> _workMaySend() async {
    final provider = widget.ai?.provider;
    if (provider is! OffDevice || !(provider as OffDevice).sendsOffDevice) return true;
    return _lockMode == LockMode.none && await widget.repository.locks.lockModeOf(widget.noteId) == 0;
  }

  /// "Ask the tutor" about a line: the tutor is switched on for this note and asked with what the check found. The question holds what
  /// was written, so it changes nothing.
  Future<void> _askTutorAbout(String question, int page) async {
    if (!_assistantOpen || !_roomForSidePanel) _toggleAssistant();
    final chat = _assistant;
    if (chat == null || chat.busy) return;
    chat.tutor = true;
    await chat.ask(question, answerOnly: true, about: {widget.noteId});
  }

  /// A row of the list of a check was tapped: to the line, and its mark is opened (a list kept from before has no marks).
  void _showWorkLine(WorkLine line) {
    if (line.page >= _pageCount) return;
    _scrollTo(line.page, line.bounds.top);
    _margin.wanted.value = 'work:${line.page}:${line.block}';
  }

  /// What the conversation's "Check my work" runs: the check, and whether the model may then be asked about what it found.
  Future<({WorkResult result, bool mayAsk})> _checkForChat(int page, AiCancel cancel) async {
    final result = await checkMyWork(page, cancel: cancel);
    return (result: result, mayAsk: widget.ai?.provider?.state == ProviderState.ready && await _workMaySend());
  }
}

/// [_EditorAgentApi] can check the work on a page.
mixin _EditorWorkApi on ExtensionApi implements WorkCheckApi {
  _FixedPageNoteEditorState get _editor;

  @override
  Future<String> checkWork(int? page) async {
    final e = _editor;
    if (!e.mounted) throw ExtensionError('The note was closed.');
    if (e._infinite) throw ExtensionError('This note is an infinite canvas: its work cannot be checked page by page.');
    final i = (page ?? e._visiblePage().$1 + 1) - 1;
    if (i < 0 || i >= e._pageCount) throw ExtensionError('There is no page ${i + 1}: the note has ${e._pageCount} pages.');
    final result = await e.checkMyWork(i, cancel: e._assistant?.turnCancel);
    e._assistant?.showWork(result);
    return result.asText();
  }
}
