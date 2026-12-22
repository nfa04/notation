part of 'fixed_page_note_editor.dart';

/// Lights up the places of the lines that are being said at this moment of the sound.
class _FollowPainter extends CustomPainter {
  final List<Rect> rects;
  final Color color;
  const _FollowPainter(this.rects, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    // (one path, so that boxes that overlap are not darker where they do)
    final path = Path();
    for (final r in rects) {
      path.addRRect(RRect.fromRectAndRadius(r.inflate(2), const Radius.circular(6)));
    }
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.16));
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.7)..style = PaintingStyle.stroke..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(_FollowPainter old) => !listEquals(old.rects, rects) || old.color != color;
}

/// Recording the sound while the note is written, and playing it from the line that was being written (sound-synced notes). While the
/// recording goes on, every stroke and text box that appears is marked with the moment it appeared; the marks are kept with the sound.
extension _EditorLecture on _FixedPageNoteEditorState {
  /// The ids of the strokes and text boxes of every page.
  Map<int, List<String>> _elementIds() => {
        for (final e in _strokesPerPage.entries) e.key: [for (final s in e.value) s.id],
        for (final e in _textBoxesPerPage.entries) e.key: [for (final b in e.value) b.id],
      }..removeWhere((k, v) => v.isEmpty);

  Future<void> _loadSoundMarks() async {
    final audio = widget.audio;
    if (audio == null) return;
    final marks = await audio.marksOf(widget.noteId);
    if (!mounted) return;
    setState(() => _audio.marks = marks); // (the lit lines are worked out again from them)
    if (marks.isNotEmpty) _margin.refreshSoon(); // (a lecture note: the margin may offer cards)
    unawaited(_loadSaid()); // (the margin is told when it is there: nothing waits for it)
  }

  /// Reads what was said in the marked recordings, for the margin. A note without marks costs nothing here, a locked one gives nothing.
  Future<void> _loadSaid() async {
    final audio = widget.audio;
    if (audio == null) return;
    var heard = const <MarkedRecording>[];
    try {
      if (_soundMarks.isNotEmpty) heard = await audio.markedRecordingsOf(widget.noteId);
    } catch (e) {
      debugPrint('what was said could not be read: $e');
    }
    if (!mounted || (heard.isEmpty && _heard.isEmpty)) return;
    _heard = heard;
    _margin.refreshSoon();
  }

  /// The blocks of handwriting and the text boxes that have one of the elements [marked] (those written while a recording ran).
  List<SaidBlock> _saidBlocks(Set<String> marked) {
    final out = <SaidBlock>[];
    final hidden = {for (var i = 0; i < _layers.layers.length; i++) if (!_layers.isShown(i)) _layers.layers[i].id};
    for (final MapEntry(key: page, value: strokes) in _strokesPerPage.entries) {
      if (!strokes.any((s) => marked.contains(s.id))) continue;
      // (the writing is grouped again only when the page's strokes are others, or have been moved)
      final signature = Object.hashAll([for (final s in strokes) Object.hash(s.id, s.points.firstOrNull)]);
      var held = _saidClusters[page];
      if (held == null || held.signature != signature) held = _saidClusters[page] = (signature: signature, clusters: clusterStrokes(page, strokes));
      for (final c in held.clusters) {
        // (nothing stands beside writing that is not shown)
        if (hidden.isNotEmpty && c.strokes.every((s) => hidden.contains(s.layer))) continue;
        if (c.ids.any(marked.contains)) out.add((key: c.key, page: page, bounds: c.bounds, ids: c.ids.toSet()));
      }
    }
    for (final MapEntry(key: page, value: boxes) in _textBoxesPerPage.entries) {
      for (final b in boxes) {
        if (marked.contains(b.id) && !hidden.contains(b.layer)) out.add((key: 'box:${b.id}', page: page, bounds: _boxRect(b), ids: {b.id}));
      }
    }
    return out;
  }

  /// What was written around the moment [ms] of recording [audioId]: the page and the ids of the elements (null: nothing was).
  ({int page, List<String> ids})? _writtenAt(String audioId, int ms) {
    final near = <(int, String)>[
      for (final MapEntry(key: id, value: point) in _soundMarks.entries)
        if (point.audioId == audioId && point.offset.inMilliseconds >= ms - 5000 && point.offset.inMilliseconds <= ms + spokenPassageMs) (point.offset.inMilliseconds, id),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    if (near.isEmpty) return null;
    final ids = [for (final n in near) n.$2];
    final page = _pageOfElements({ids.first});
    return page == null ? null : (page: page, ids: ids);
  }

  /// Plays the recording [audioId] from [ms] (the margin, a citation of something that was said), with its lines in the sound panel.
  Future<void> _playMoment(String audioId, int ms) async {
    final audio = widget.audio;
    if (audio == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final sound = (await audio.list(widget.noteId)).where((a) => a.id == audioId).firstOrNull;
    final file = sound == null ? null : await audio.fileOf(sound);
    if (!mounted) return;
    if (file == null) {
      messenger.showSnackBar(SnackBar(content: Text(tr('This recording is not there any more'))));
      return;
    }
    if (!_audioOpen || !_roomForSidePanel) unawaited(_openAudio());
    try {
      await _sounds.play(file.path, from: Duration(milliseconds: ms), length: sound!.duration);
      if (mounted) setState(() {});
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    }
  }

  /// Which recording the file [path] is (null: not one of this note's).
  Future<String?> _recordingOfFile(String path) async {
    final audio = widget.audio;
    if (audio == null) return null;
    for (final a in await audio.list(widget.noteId)) {
      if ((await audio.fileOf(a))?.path == path) return a.id;
    }
    return null;
  }

  /// Other lines are lit: when they are on another page than before, that page is brought into view (not while they stay on one: a
  /// person who scrolls away meanwhile is left where they are).
  void _litChanged(Set<String> ids) {
    final page = _pageOfElements(ids);
    if (page != null && page != _followPage) {
      _followPage = page;
      if (!_infinite) _jumpToPage(page);
    }
  }

  /// The first page that has one of the elements [ids].
  int? _pageOfElements(Set<String> ids) {
    if (ids.isEmpty) return null;
    final pages = {..._strokesPerPage.keys, ..._textBoxesPerPage.keys}.toList()..sort();
    for (final page in pages) {
      if ((_strokesPerPage[page] ?? const <DrawingStroke>[]).any((s) => ids.contains(s.id)) ||
          (_textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]).any((b) => ids.contains(b.id))) {
        return page;
      }
    }
    return null;
  }

  /// Draws a glow around the lines that were being written at the moment of the sound that plays.
  Widget _followOverlay(int pageIndex) => ValueListenableBuilder<Set<String>>(
        valueListenable: _followIds,
        builder: (context, ids, _) {
          if (ids.isEmpty) return const SizedBox.shrink();
          final rects = <Rect>[
            for (final s in _strokesPerPage[pageIndex] ?? const <DrawingStroke>[])
              if (ids.contains(s.id) && s.points.isNotEmpty) _boundsOf(s),
            for (final b in _textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[])
              if (ids.contains(b.id)) _boxRect(b).inflate(2),
          ];
          if (rects.isEmpty) return const SizedBox.shrink();
          return Positioned.fill(child: IgnorePointer(child: CustomPaint(key: ValueKey('follow-$pageIndex'), painter: _FollowPainter(rects, Theme.of(context).colorScheme.primary))));
        },
      );

  /// A tap on a line that was written during the recording that plays: the sound goes to that moment (and goes on if it was paused).
  Future<void> _jumpSoundTo(String elementId) async {
    final player = _soundPlayer, timeline = _audio.timeline;
    if (player == null || player.path == null || timeline == null || !player.canSeek) return;
    final to = timeline.startFor(elementId);
    if (to == null) return;
    await player.seek(to);
    if (player.paused) await player.resume();
  }

  /// A lecture note opened from the timetable asks for the offer of a recording (a message with a button; the recording starts only when
  /// the button is pressed).
  void _listenForRecordingOffer() {
    final nav = widget.navigation;
    if (nav == null) return;
    _recordingOfferSub = nav.recordingOffers.listen((id) {
      if (id == widget.noteId) unawaited(_offerRecording());
    });
    if (nav.recordingOffered(widget.noteId)) unawaited(_offerRecording());
  }

  Future<void> _offerRecording() async {
    final nav = widget.navigation;
    await _ready.future;
    if (!mounted || nav == null || !nav.recordingOffered(widget.noteId)) return;
    nav.recordingOfferDone(widget.noteId);
    if (widget.audio == null || _lecture != null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: const ValueKey('record-offer'),
      content: Text(tr('Record this lecture? Each line you write is tied to the moment of the sound.')),
      duration: const Duration(seconds: 20),
      action: SnackBarAction(label: tr('Start recording'), onPressed: () => unawaited(_startLecture())),
    ));
  }

  Future<void> _startLecture() async {
    // (the recorder is taken at once, before the microphone is open: a second press meanwhile starts no second one, which would go
    // on recording unseen; _lecture is null again only when a recording is over)
    if (widget.audio == null || _lecture != null) return;
    final rec = _lecture = LectureRecorder(mic: widget.lectureMic?.call());
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (!await rec.start(_elementIds())) {
        _lecture = null;
        messenger.showSnackBar(SnackBar(content: Text(tr('The microphone is not allowed (see the settings of the system)'))));
        return;
      }
    } catch (e) {
      _lecture = null;
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not start recording: {error}', {'error': userMessage(e)}))));
      return;
    }
    if (!mounted) {
      // the note was closed while the microphone was being opened: it is closed again (a moment of sound is not kept)
      unawaited(rec.cancel());
      return;
    }
    _lectureCounts
      ..clear()
      ..addAll(_pageCounts());
    setState(() {});
  }

  Map<int, int> _pageCounts() => {
        for (final e in _strokesPerPage.entries) e.key: e.value.length,
        for (final e in _textBoxesPerPage.entries) e.key: (e.value.length) + 100000,
      };

  /// Called on every change: when the recording goes, the elements that came since get their moment. (A page whose number of strokes and
  /// text boxes has not changed is not looked through.)
  void _observeLecture() {
    final rec = _lecture;
    if (rec == null || !rec.recording) return;
    final now = _pageCounts();
    if (now.length == _lectureCounts.length && now.entries.every((e) => _lectureCounts[e.key] == e.value)) return;
    _lectureCounts
      ..clear()
      ..addAll(now);
    rec.observe(_elementIds());
  }

  Future<void> _stopLecture() async {
    final messenger = ScaffoldMessenger.of(context);
    final saved = await _finishLecture();
    if (!mounted) return;
    setState(() => _lecture = null);
    _margin.refreshSoon();
    if (saved == null) {
      messenger.showSnackBar(SnackBar(content: Text(tr('Nothing was recorded'))));
    } else {
      messenger.showSnackBar(SnackBar(content: Text(trCount(saved, 'Kept the sound with 1 line tied to its moment', 'Kept the sound with {n} lines tied to their moments'))));
    }
  }

  /// Ends the recording and keeps it with the note, with the marks; says how many elements were marked, null when nothing was kept.
  Future<int?> _finishLecture() async {
    final rec = _lecture, audio = widget.audio;
    if (rec == null || audio == null) return null;
    _observeLecture();
    final result = await rec.finish();
    if (result == null) return null;
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final kept = await audio.add(widget.noteId, result.wav,
        title: tr('Lecture {date}', {'date': '${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}:${two(now.minute)}'}), duration: result.length);
    await audio.saveMarks(widget.noteId, kept.id, result.marks);
    await _loadSoundMarks();
    // (written down by itself later, also when no line was written while it ran; not waited for, the recording is kept without it)
    unawaited(audio.wantTranscript(widget.noteId, kept.id).catchError((Object e) => debugPrint('the recording could not be marked to be written down: $e')));
    return result.marks.length;
  }

  /// A note that is left while the recording goes on keeps what was recorded.
  void _finishLectureOnClose() {
    final rec = _lecture;
    if (rec == null || !rec.recording) return;
    unawaited(_finishLecture().catchError((Object e) {
      debugPrint('keeping the lecture failed: $e');
      return null;
    }));
  }

  /// Where the first of the selected strokes was written, if the recordings know.
  SoundPoint? _soundPointOfSelection() {
    if (_soundMarks.isEmpty || _selection.isEmpty) return null;
    SoundPoint? first;
    for (final s in _selection) {
      final p = _soundMarks[s.id];
      if (p != null && (first == null || p.offsetMs < first.offsetMs)) first = p;
    }
    return first;
  }

  Widget _playFromHereButton() => IconButton(
        key: const ValueKey('play-from-here'),
        icon: const Icon(Symbols.play_circle),
        tooltip: tr('Play the sound from when this was written'),
        visualDensity: VisualDensity.compact,
        onPressed: _playFromSelection,
      );

  Future<void> _playFromSelection() async {
    final point = _soundPointOfSelection(), audio = widget.audio;
    if (point == null || audio == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final sound = (await audio.list(widget.noteId)).where((a) => a.id == point.audioId).firstOrNull;
    final file = sound == null ? null : await audio.fileOf(sound);
    if (file == null) {
      messenger.showSnackBar(SnackBar(content: Text(tr('The sound of this line is not there any more'))));
      return;
    }
    try {
      // a little before, so that the first words are not cut
      final from = point.offset - const Duration(seconds: 2);
      await _sounds.play(file.path, from: from.isNegative ? Duration.zero : from, length: sound!.duration);
      if (mounted) setState(() {});
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    }
  }
}
