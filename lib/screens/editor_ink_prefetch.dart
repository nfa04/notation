part of 'fixed_page_note_editor.dart';

/// Reading the writing ahead of time: see [NoteInkReader] (which does the work) and [InkPrefetcher]. It is started by the automation
/// "Read the writing and formulas ahead of time" when the note is opened, and used when a selection is converted.
extension _EditorInkPrefetch on _FixedPageNoteEditorState {
  /// The background reader, once something asked for it.
  InkPrefetcher? get _ink => _reader.prefetcher;

  /// Whether worked maths is being checked line by line.
  bool get _checkOn => _reader.checkOn;
  set _checkOn(bool on) => _reader.checkOn = on;

  Future<String?> _startInk() => _reader.start();

  /// A good moment to read in the background: the person is not drawing and the app is on screen. The host of a live session reads
  /// also while its window is hidden or the app is in the background: the guests take what it reads and read nothing themselves.
  bool _inkQuiet() {
    if (!mounted || _currentActiveStroke != null) return false;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != AppLifecycleState.paused && life != AppLifecycleState.hidden) return true;
    final live = _live;
    return live != null && live.role == SessionRole.host && live.state == SessionState.live;
  }

  /// [icon] of a conversion button, with a green dot when what is selected has been read already (the result is
  /// there at once).
  Widget _readyDot(IconData icon, {required bool math}) => ListenableBuilder(
        listenable: _inkView,
        builder: (context, _) {
          final ready = _ink?.isReady(_selection, math: math) ?? false;
          return Badge(
            key: ValueKey('ink-ready-${math ? 'math' : 'text'}-$ready'),
            isLabelVisible: ready,
            smallSize: 8,
            backgroundColor: Colors.green,
            child: Icon(icon),
          );
        },
      );

  /// Readings arrived: the marks, the underlines and the buttons are brought up to date once, at the next frame, however many
  /// arrived before it.
  void _inkProgressed() {
    if (_inkRefreshDue) return;
    _inkRefreshDue = true;
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      _inkRefreshDue = false;
      if (!mounted) return;
      if (_checkOn) {
        _marks = _currentMarks();
      } else if (_reader.checksForOthers) {
        _currentMarks(); // (the lines that look wrong are read again here, for the guests that check: see [_currentMarks])
      }
      _refreshInkSpelling();
      _followCorrections(); // (text shown over the ink says what the person corrected)
      _inkShows(() {}); // (the buttons over a selection show whether it is ready)
    });
  }

  /// Makes [change] to what is shown of the readings (marks, underlines) and shows it: the page tiles and the buttons over a selection
  /// listen and are built, the editor is not (the pages of a written document and a presentation do not listen, so they take a build).
  void _inkShows(VoidCallback change) {
    change();
    if (!mounted) return;
    if (_mode == CanvasInteractionMode.document || _presenting) {
      setState(() {});
    } else {
      _inkView.changed();
    }
  }

  /// Says that the writing is being read and how many blocks are left; disappears when there are none. A tap on the cross hides it
  /// until the note is opened again.
  Widget _inkProgressChip() => ValueListenableBuilder<int>(
        valueListenable: _reader.pending,
        builder: (context, waiting, _) {
          // (a guest of a live session reads nothing: the host does, and its chip says so)
          if (waiting <= 0 || !_reader.readsNow) return const SizedBox.shrink();
          final scheme = Theme.of(context).colorScheme;
          return Material(
            key: const ValueKey('ink-progress'),
            elevation: 2,
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.onSecondaryContainer)),
                const SizedBox(width: 8),
                Text(trCount(waiting, 'Reading the handwriting: 1 left', 'Reading the handwriting: {n} left'), style: TextStyle(fontSize: 12, color: scheme.onSecondaryContainer)),
                // (where it runs now: the graphics card, the processor or both)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6),
                  child: OnnxPlaces(since: DateTime.now(), compact: true, style: TextStyle(fontSize: 11, color: scheme.onSecondaryContainer.withValues(alpha: 0.75))),
                ),
                IconButton(
                  key: const ValueKey('ink-progress-hide'),
                  tooltip: tr('Hide'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  icon: Icon(Symbols.close, color: scheme.onSecondaryContainer),
                  onPressed: () => setState(() => _inkChipHidden = true),
                ),
              ]),
            ),
          );
        },
      );
}
