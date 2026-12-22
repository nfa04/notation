part of 'fixed_page_note_editor.dart';

/// Presenting the note: its pages one at a time, full screen.
extension _EditorPresent on _FixedPageNoteEditorState {
  /// The one Play pages button: the pages as slides (full screen, with a laser), or as an animation (a flipbook that plays round and round,
  /// with the onion skin as a drawing aid for its frames).
  Widget _playPagesButton() => ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        child: PopupMenuButton<String>(
          key: const ValueKey('play-pages-button'),
          tooltip: tr('Play pages'),
          position: PopupMenuPosition.under,
          icon: Icon(Symbols.slideshow, size: 20, color: _onionBack > 0 || _onionNext ? Theme.of(context).colorScheme.primary : null),
          onSelected: (v) {
            if (v == 'slides') {
              unawaited(_present());
            } else if (v == 'presenter') {
              unawaited(_present(presenter: true));
            } else if (v == 'animation') {
              unawaited(_present(flipbook: true));
            } else {
              _onionSelected(v);
            }
          },
          itemBuilder: (context) => [
            PopupMenuItem<String>(
              key: const ValueKey('play-mode-slides'),
              value: 'slides',
              child: Row(children: [const Icon(Symbols.slideshow, size: 20), const SizedBox(width: 12), Text(tr('As slides'))]),
            ),
            PopupMenuItem<String>(
              key: const ValueKey('play-mode-presenter'),
              value: 'presenter',
              child: Row(children: [const Icon(Symbols.co_present, size: 20), const SizedBox(width: 12), Text(tr('Presenter view'))]),
            ),
            PopupMenuItem<String>(
              key: const ValueKey('play-mode-animation'),
              value: 'animation',
              child: Row(children: [const Icon(Symbols.movie_filter, size: 20), const SizedBox(width: 12), Text(tr('As animation'))]),
            ),
            const PopupMenuDivider(),
            ..._onionItems(),
          ],
        ),
      );

  /// Page [index] as it is shown in a presentation: the page itself, whatever the editor is doing.
  Widget _presentedPage(int index) {
    if (_isBlank || _nativePages.contains(index)) return _isDocumentPage(index) ? _buildDocumentEditorPage(index) : _buildPageTile(index, null);
    return _BuiltPage(
      index: index,
      onShown: _pageBuilt,
      child: FutureBuilder<PdfPageData>(
        future: _getOrLoadPage(index),
        builder: (context, snapshot) => snapshot.hasData
            ? _buildPageTile(index, snapshot.data!)
            : SizedBox(width: _paperWidth, height: _heightOf(index), child: const _PageSpinner()),
      ),
    );
  }

  Future<void> _present({bool flipbook = false, bool presenter = false}) async {
    await ready;
    if (!mounted || _pageCount == 0 || _presenting) return;
    final from = _visiblePage().$1.clamp(0, _pageCount - 1);
    var last = from;
    _clearSelection();
    // the pages of the editor are taken away first: the page widgets hold keys that only one place may use
    setState(() {
      _activeSelectedBox = null;
      _presenting = true;
      _lookPeek = null; // (slides show the page as it is kept: text where the writing is shown as text)
    });
    final immersive = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    if (immersive) await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    try {
      await Navigator.of(context).push(PageRouteBuilder<void>(
        opaque: true,
        // no fade: the pages must be gone from this route before the editor draws its own again (they use the same keys)
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (route, _, _) => PresentationView(
          pageCount: _pageCount,
          initialPage: from,
          pageSize: (i) => Size(_paperWidth, _heightOf(i)),
          pageBuilder: (context, i) => _presentedPage(i),
          onPageChanged: (i) => last = i,
          onClose: () => Navigator.of(route).pop(),
          flipbook: flipbook,
          startInPresenter: presenter,
          speakerNotes: (i) => parseSpeakerNotes(_documentController.text)[i + 1] ?? '',
          onSpeakerNotes: (i, text) => _setSpeakerNotes(i, text),
        ),
      ));
      // the presentation is out of the tree after a frame or two
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
    } finally {
      if (immersive) await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      if (mounted) {
        setState(() => _presenting = false);
        // the editor comes back at the page that was shown last
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _jumpToPage(last);
        });
      }
    }
  }

  /// The speaker notes of page [index] (zero-based) are set to [text] in the written document, as one step to take back (see `speaker_notes.dart`).
  void _setSpeakerNotes(int index, String text) {
    if (!mounted) return;
    final now = _documentController.text;
    final next = withSpeakerNotes(now, index + 1, text, heading: '## ${tr('Slide {n}', {'n': index + 1})}');
    if (next == now) return;
    _flushMeta();
    setState(() => _documentController.value = TextEditingValue(text: next, selection: TextSelection.collapsed(offset: math.min(_documentController.selection.baseOffset.clamp(0, next.length), next.length))));
    _recordMeta();
    _scheduleSave();
  }
}
