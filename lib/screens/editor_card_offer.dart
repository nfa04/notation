part of 'fixed_page_note_editor.dart';

/// Studying from the pages: "Practise this page", and the offer of cards for what a lecture note has of definitions and formulas (see
/// `card_worthy.dart`). Nothing here reads the note or the database unless it is a lecture note (one written while its sound was
/// recorded) or the person asked for cards, and nothing is made without a tap.
extension _EditorCardOffer on _FixedPageNoteEditorState {
  /// Whether cards are offered and practised here.
  bool get _cardsOn => widget.cards != null && _on(Feature.flashcards);

  /// Whether the margin offers cards now: not during the recording, and nothing of a locked note.
  bool get _cardOfferOn => _cardsOn && !_infinite && _lockMode == LockMode.none && _lecture == null && (_soundMarks.isNotEmpty || _cardsAsked);

  String get _cardsAwayKey => 'card_offer_away:${widget.noteId}';

  Future<void> _practisePage(int page) async {
    final cards = widget.cards;
    if (cards == null) return;
    final provider = widget.ai?.provider;
    final QuizModel? model = provider == null || provider.state != ProviderState.ready ? null : (p, {maxTokens = 900, cancel}) => AiService.completeWhole(provider, p, maxTokens: maxTokens, cancel: cancel);
    await practisePage(context,
        noteId: widget.noteId,
        page: page,
        cards: cards,
        quizzes: QuizRepository(LearningRepository(widget.repository.database)),
        // (the evidence names the question: nothing of a locked note is written there)
        mastery: _lockMode == LockMode.none ? widget.masteryLog : null,
        noteTitle: _titleController.text,
        marker: quizMarker(model));
  }

  /// The blocks of the note that say something a card can be made of, from what is in memory: what was read of the handwriting, the text
  /// boxes and the written document.
  List<CardCandidate> _cardCandidates() {
    final out = <CardCandidate>[];
    final hidden = {for (var i = 0; i < _layers.layers.length; i++) if (!_layers.isShown(i)) _layers.layers[i].id};
    for (final r in _ink?.readings() ?? const []) {
      if (hidden.isNotEmpty && r.block.strokes.every((s) => hidden.contains(s.layer))) continue;
      final said = r.text ?? (r.latex == null ? null : '\$${r.latex}\$');
      final worthy = said == null ? null : _worthyRead(said);
      if (worthy != null) out.add(CardCandidate(worthy, r.block.page, bounds: r.block.bounds, strokeIds: [for (final s in r.block.strokes) s.id], inkKey: r.block.key));
    }
    for (final e in _textBoxesPerPage.entries) {
      for (final box in e.value) {
        out.addAll([for (final w in worthyTyped(box.controller.text)) CardCandidate(w, e.key)]);
      }
    }
    if (_hasDocument) {
      final text = _documentController.text;
      for (final b in parsedMarkdown(_documentController)) {
        // (headings, tables, code and tasks are no definitions)
        if (b.type != MdBlockType.paragraph && b.type != MdBlockType.bullet && b.type != MdBlockType.numbered && b.type != MdBlockType.quote && b.type != MdBlockType.math) continue;
        out.addAll([for (final w in worthyTyped(withoutParagraphFormats(text.substring(b.start, b.end)))) CardCandidate(w, _documentAt!)]);
      }
    }
    mergeSort(out, compare: (a, b) => a.page != b.page ? a.page.compareTo(b.page) : (a.bounds?.top ?? 0).compareTo(b.bounds?.top ?? 0)); // (stable)
    return out;
  }

  /// [worthyText] of a reading, worked out once for each text: the margin asks for every block again whenever something was written.
  Worthy? _worthyRead(String said) {
    if (_worthySeen.length > 4000) _worthySeen.clear();
    return _worthySeen.putIfAbsent(said, () => worthyText(said));
  }

  /// The cards of the note, the strokes cards were made from, and the blocks put away; null for a locked note.
  Future<({List<ReviewCard> cards, Set<String> anchored, Set<String> away})?> _cardsHeld() async {
    final cards = widget.cards, repository = widget.repository, note = widget.noteId, key = _cardsAwayKey;
    if (cards == null || await repository.locks.lockModeOf(note) != 0) return null;
    final kept = await cards.all(source: note);
    final anchored = {for (final r in await repository.cited.citing(note)) if (r.madeKind == CitedPlacesRepository.card) ...r.place.strokeIds};
    Set<String> away;
    try {
      away = {for (final k in jsonDecode(await repository.settings.get(key) ?? '[]') as List) '$k'};
    } on FormatException {
      away = {};
    }
    return (cards: kept, anchored: anchored, away: away);
  }

  /// Reads (again) what the offer is filtered by, and draws the margin anew.
  Future<void> _loadCardsHeld() async {
    if (_cardsHeldLoading) {
      _cardsHeldStale = true;
      return;
    }
    _cardsHeldLoading = true;
    _noteCardsSub ??= widget.cards?.changes.listen((_) => unawaited(_loadCardsHeld()));
    try {
      do {
        _cardsHeldStale = false;
        final held = await _cardsHeld();
        if (!mounted) return;
        final drawAgain = held != null || _heldCards != null; // (a locked note has nothing to draw: asking again would go round)
        _heldCards = held;
        if (drawAgain) _margin.refreshSoon();
      } while (_cardsHeldStale);
    } catch (e) {
      debugPrint('the cards of the note could not be read: $e');
    } finally {
      _cardsHeldLoading = false;
    }
  }

  /// What the margin offers now.
  List<CardCandidate> _offeredCards() {
    if (!_cardOfferOn) return const [];
    final held = _heldCards;
    if (held == null) {
      if (!_cardsHeldLoading) unawaited(_loadCardsHeld());
      return const [];
    }
    return worthOffering(_cardCandidates(), held.cards, away: held.away, anchored: held.anchored);
  }

  /// "Make cards" was chosen somewhere: from now on the margin offers what else looks worth a card.
  void _offerMoreCards() {
    _cardsAsked = true;
    _margin.refreshSoon();
  }

  /// "Cards from definitions and formulas": the list at once, also with what was put away before (the person asks for it).
  Future<void> _askForCards() async {
    _cardsAsked = true;
    final held = await _cardsHeld();
    if (!mounted || held == null) return;
    final found = worthOffering(_cardCandidates(), held.cards, anchored: held.anchored);
    if (found.isEmpty) {
      _showAdded(tr('No definition or formula without a card was found. A definition is written as "term: what it means".'));
      return;
    }
    _margin.refreshSoon();
    await _chooseCards(found);
  }

  Future<void> _putAwayCards(Iterable<CardCandidate> blocks) async {
    final settings = widget.repository.settings, key = _cardsAwayKey;
    final held = await _cardsHeld();
    if (held == null) return;
    final away = [...held.away, for (final c in blocks) ...[c.key, ?c.termKey]];
    // (the newest are kept: a note rewritten over and over does not grow the list without end)
    await settings.set(key, jsonEncode(away.toSet().toList().reversed.take(600).toList().reversed.toList()));
    if (mounted) await _loadCardsHeld();
  }

  /// Lets the person choose among [offered] and makes what they chose; what they took out is put away.
  Future<void> _chooseCards(List<CardCandidate> offered) async {
    final cards = widget.cards;
    if (cards == null || offered.isEmpty) return;
    final chosen = await showCardOffer(context, offered);
    if (chosen == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    var added = 0;
    try {
      for (final c in offered) {
        if (!chosen.contains(c)) continue;
        added += c.ink ? await _makeInkCard(cards, c) : await _makeTextCard(cards, c);
        if (!mounted) return;
      }
    } catch (e) {
      if (mounted) messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not make the picture: {error}', {'error': userMessage(e)}))));
      return;
    }
    await _putAwayCards([for (final c in offered) if (!chosen.contains(c)) c]);
    if (!mounted || chosen.isEmpty) return;
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('cards-made'),
      content: Text.verbatim(added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
    ));
  }

  /// A picture card of the person's own ink, linked to its place.
  Future<int> _makeInkCard(CardRepository cards, CardCandidate c) async {
    var area = c.bounds!.inflate(8);
    if (!_infinite) area = area.intersect(Offset.zero & Size(_paperWidth, _heightOf(c.page)));
    if (area.width < 4 || area.height < 4) return 0;
    // (as for "Make cards" of a selection)
    final scale = (1200 / area.width).clamp(1.0, 3.0);
    final width = (area.width * scale).round(), height = math.max(1, (area.height * scale).round());
    final png = await _picturePage(c.page, ImagePreset.screen, seeThrough: false, area: area, across: width.toDouble());
    if (!mounted) return 0;
    final picture = await cards.putPicture(png, width: width, height: height);
    return cards.addAll(widget.noteId, [c.inkCard(picture: picture, width: width, height: height, note: widget.noteId, area: area)], anchor: (c.strokeIds.toList()..sort()).join(','));
  }

  Future<int> _makeTextCard(CardRepository cards, CardCandidate c) async {
    var card = c.textCard();
    // (two formulas with the same left side ask the same: the later one is told apart by a number)
    for (var n = 2; n < 20; n++) {
      final same = (await cards.byIds([CardRepository.idOf(widget.noteId, card.identity)])).values.firstOrNull;
      if (same == null || same.card.back == card.back.trim()) break;
      card = Flashcard('${c.question} ($n)', card.back, page: c.page);
    }
    return cards.addAll(widget.noteId, [card]);
  }

  /// What is said when a lecture note is left (see [CardOfferOnLeave]): looked up after the note is gone from the screen.
  Future<String?> _worthyOnLeave(List<CardCandidate> candidates) async {
    final held = await _cardsHeld();
    if (held == null) return null;
    final offered = worthOffering(candidates, held.cards, away: held.away, anchored: held.anchored);
    // (said once for the same blocks while the note is kept)
    if (offered.every((c) => _cardsSaid.contains(c.key))) return null;
    _cardsSaid.addAll([for (final c in offered) c.key]);
    return worthySentence(offered);
  }
}
