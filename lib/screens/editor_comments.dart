part of 'fixed_page_note_editor.dart';

const _commentInk = Color(0xFF3B3200);
const _commentText = TextStyle(fontSize: 13, height: 1.35, color: _commentInk);

/// Comments shown as speech bubbles beside the page, each with the replies under it and a way to settle it.
extension _EditorComments on _FixedPageNoteEditorState {
  /// How wide the strip to the right of the pages is for the boxes of comments: 0 when
  /// there are none, or the window is too narrow to leave room (they stay on the page then).
  double get _commentGutterWidth {
    if (_infinite || _commentBoxIds().isEmpty) return 0;
    final room = _contentWidth - (_pagesLeft + _paperWidth * _pageScale) - 16;
    return room >= 150 ? math.min(240.0, room) : 0;
  }

  /// Whether [box] is a comment shown beside the page instead of on it.
  bool _inGutter(TextBoxWidgetModel box) => _commentGutterWidth > 0 && _commentBoxIds().contains(box.id);

  /// [page] with the boxes of its comments beside it, each level with the text it is about.
  Widget _pageWithComments(int index, Widget page) {
    final width = _commentGutterWidth;
    if (width == 0) return page;
    final boxes = [
      for (final b in _textBoxesPerPage[index] ?? const <TextBoxWidgetModel>[])
        if (_inGutter(b)) b,
    ];
    if (boxes.isEmpty) return page;
    final scale = _pageScale;
    final pageRight = _pagesLeft + _paperWidth * scale;
    double wantedTop(TextBoxWidgetModel b) {
      final marks = [for (final h in _highlightsPerPage[index] ?? const <PdfHighlight>[]) if (h.commentBox == b.id) h.rect.top];
      return (marks.isEmpty ? b.position.dy : marks.reduce(math.min)) * scale;
    }

    boxes.sort((a, b) => wantedTop(a).compareTo(wantedTop(b)));
    final settled = boxes.where(_isResolved).length;
    final cards = <Widget>[];
    var free = 0.0; // where the card above ends: the next one starts below that
    if (settled > 0) {
      // (the switch for the comments that are settled sits at the head of the strip, on the pages that have some)
      cards.add(Positioned(left: pageRight + 4, top: 0, width: width - 4, height: _resolvedSwitchHeight, child: _resolvedSwitch(settled)));
      free = _resolvedSwitchHeight + 4;
    }
    for (final b in boxes) {
      if (_isResolved(b) && !_showResolved) continue;
      final top = math.max(wantedTop(b), free);
      free = top + _commentHeight(b, width) + 8;
      cards.add(Positioned(left: pageRight + 4, top: top, width: width - 4, child: _commentCard(b)));
    }
    return Stack(children: [page, ...cards]);
  }

  /// Whether the comment in [box] is settled.
  bool _isResolved(TextBoxWidgetModel box) => box.style.thread?.resolved ?? false;

  /// How tall the switch for settled comments is (a touch target).
  static const double _resolvedSwitchHeight = 44;

  Widget _resolvedSwitch(int count) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: const ValueKey('comment-show-resolved'),
        style: TextButton.styleFrom(minimumSize: const Size(44, 44), foregroundColor: _commentInk),
        icon: Icon(_showResolved ? Symbols.visibility_off : Symbols.visibility, size: 18),
        label: Text.verbatim(_showResolved ? tr('Hide resolved comments') : tr('Show {n} resolved', {'n': count})),
        onPressed: () => setState(() => _showResolved = !_showResolved),
      ),
    );
  }

  /// The name to show for an author string of the note (null if nothing is known of who it was).
  String? _nameOfAuthor(String? author) {
    final name = Author.parse(author)?.name.trim() ?? '';
    return name.isEmpty ? null : name;
  }

  String _whenText(DateTime at) {
    final now = DateTime.now();
    final sameDay = at.year == now.year && at.month == now.month && at.day == now.day;
    return sameDay ? dateFormat('jm').format(at) : dateFormat('MMMd').add_jm().format(at);
  }

  double _textHeight(String text, double width) {
    final painter = TextPainter(text: TextSpan(text: text.isEmpty ? ' ' : text, style: _commentText), textDirection: TextDirection.ltr)..layout(maxWidth: width);
    final h = painter.height;
    painter.dispose();
    return h;
  }

  /// About how tall the card of [b] is: its text, who wrote it, the replies, the box to reply in and the buttons.
  double _commentHeight(TextBoxWidgetModel b, double width) {
    final inner = math.max(40.0, width - 56);
    var h = 22 + _textHeight(b.controller.text, inner);
    if (_nameOfAuthor(b.author) != null) h += 18;
    for (final r in b.style.thread?.replies ?? const <CommentReply>[]) {
      h += 18 + 6 + _textHeight(r.text, inner);
    }
    if (_replyingTo == b.id) h += 52;
    return h + (width >= 210 ? 44 : 88); // (the buttons under it sit side by side, or one over the other in a narrow card)
  }

  Widget _commentCard(TextBoxWidgetModel box) {
    final thread = box.style.thread;
    final resolved = thread?.resolved ?? false;
    final name = _nameOfAuthor(box.author);
    final dim = resolved ? 0.6 : 1.0;
    return Opacity(
      opacity: dim,
      child: CustomPaint(
        key: ValueKey('comment-card-${box.id}'),
        painter: const _SpeechBubble(color: Color(0xFFFFFAD9), edge: Color(0xFFF0C419)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 10, 10, 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Stack(children: [
              Padding(
                padding: const EdgeInsets.only(right: 14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  if (name != null) Text.verbatim(name, key: ValueKey('comment-author-${box.id}'), maxLines: 1, overflow: TextOverflow.ellipsis, style: _commentMeta(bold: true)),
                  TextField(
                    key: ValueKey('comment-text-${box.id}'),
                    enableIMEPersonalizedLearning: _keyboardLearns,
                    controller: box.controller,
                    focusNode: box.focusNode,
                    maxLines: null,
                    style: _commentText,
                    cursorColor: _commentInk,
                    decoration: InputDecoration(filled: false, border: InputBorder.none, isDense: true, contentPadding: EdgeInsets.zero, hintText: tr('Write the comment...'), hintStyle: const TextStyle(color: Color(0x803B3200))),
                    onChanged: (_) => setState(() {}), // the bubble grows with the text, and the ones below move
                  ),
                ]),
              ),
              Positioned(
                right: -12,
                top: -12,
                child: InkWell(
                  key: ValueKey('comment-delete-${box.id}'),
                  onTap: () => _deleteComment(box),
                  child: SizedBox(width: 44, height: 44, child: Tooltip(message: tr('Delete the comment'), child: const Icon(Symbols.close_rounded, size: 14, color: Color(0x803B3200)))),
                ),
              ),
            ]),
            for (final r in thread?.replies ?? const <CommentReply>[]) _replyRow(box, r),
            if (resolved) Padding(padding: const EdgeInsets.only(top: 4), child: Text.verbatim(_resolvedLine(thread!), key: ValueKey('comment-resolved-${box.id}'), style: _commentMeta())),
            if (_replyingTo == box.id) _replyComposer(box),
            _commentActions(box, resolved),
          ]),
        ),
      ),
    );
  }

  String _resolvedLine(CommentThread thread) {
    final who = _nameOfAuthor(thread.resolvedBy);
    return who == null ? tr('Resolved') : tr('Resolved by {name}', {'name': who});
  }

  TextStyle _commentMeta({bool bold = false}) => _commentText.copyWith(color: _commentInk.withValues(alpha: 0.65), fontWeight: bold ? FontWeight.w600 : null);

  Widget _replyRow(TextBoxWidgetModel box, CommentReply r) {
    final who = _nameOfAuthor(r.author) ?? tr('Someone');
    return Padding(
      key: ValueKey('comment-reply-${box.id}-${r.id}'),
      padding: const EdgeInsets.only(top: 6, right: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text.verbatim('$who  ${_whenText(r.at)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: _commentMeta(bold: true)),
        Text.verbatim(r.text, style: _commentText),
      ]),
    );
  }

  Widget _replyComposer(TextBoxWidgetModel box) {
    return Row(children: [
      Expanded(
        child: TextField(
          key: ValueKey('comment-reply-field-${box.id}'),
          enableIMEPersonalizedLearning: _keyboardLearns,
          controller: _replyController,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          style: _commentText,
          cursorColor: _commentInk,
          decoration: InputDecoration(filled: false, isDense: true, hintText: tr('Write a reply...'), hintStyle: const TextStyle(color: Color(0x803B3200))),
          onSubmitted: (_) => _sendReply(box),
        ),
      ),
      IconButton(
        key: ValueKey('comment-reply-send-${box.id}'),
        tooltip: tr('Send the reply'),
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        icon: const Icon(Symbols.send, size: 18, color: _commentInk),
        onPressed: () => _sendReply(box),
      ),
    ]);
  }

  Widget _commentActions(TextBoxWidgetModel box, bool resolved) {
    final style = TextButton.styleFrom(minimumSize: const Size(44, 44), padding: const EdgeInsets.symmetric(horizontal: 8), foregroundColor: _commentInk);
    return Wrap(children: [
      if (!resolved)
        TextButton(
          key: ValueKey('comment-reply-${box.id}'),
          style: style,
          onPressed: () => setState(() {
            _replyingTo = _replyingTo == box.id ? null : box.id;
            _replyController.clear();
          }),
          child: const Text('Reply'),
        ),
      TextButton(
        key: ValueKey('comment-resolve-${box.id}'),
        style: style,
        onPressed: () => _resolveComment(box, !resolved),
        child: Text(resolved ? 'Reopen' : 'Resolve'),
      ),
    ]);
  }

  /// Changes the thread of [box] as one step to take back (and so one change for the sync and the live session, which see the box's look).
  void _editThread(TextBoxWidgetModel box, CommentThread Function(CommentThread thread) change) {
    _flushMeta(); // (what was typed before is a step of its own)
    setState(() => box.style = box.style.withThread(change(box.style.thread ?? const CommentThread())));
    _recordMeta();
    _scheduleSave();
  }

  /// Adds what was typed in the reply box as a reply under [box].
  void _sendReply(TextBoxWidgetModel box) {
    final text = _replyController.text.trim();
    if (text.isEmpty) return;
    final now = DateTime.now();
    final reply = CommentReply(id: '${now.microsecondsSinceEpoch}', at: now, text: text, author: _authorship.current);
    _replyController.clear();
    _replyingTo = null;
    _editThread(box, (t) => t.withReply(reply));
  }

  /// Settles the comment, or opens it again.
  void _resolveComment(TextBoxWidgetModel box, bool resolved) {
    if (resolved && _replyingTo == box.id) _replyingTo = null;
    _editThread(box, (t) => t.withResolved(resolved, by: _authorship.current, at: DateTime.now()));
  }

  /// Takes a comment away: its box and the marks on the text; one step to take back.
  void _deleteComment(TextBoxWidgetModel box) {
    _flushMeta();
    setState(() {
      for (final list in _highlightsPerPage.values) {
        list.removeWhere((h) => h.commentBox == box.id);
      }
      for (final list in _textBoxesPerPage.values) {
        list.remove(box);
      }
      if (_activeSelectedBox == box) _activeSelectedBox = null;
      if (_replyingTo == box.id) _replyingTo = null;
    });
    _recordMeta();
    _scheduleSave();
  }

  // ---- the assistant for the whole document
}

/// A rounded speech bubble whose curved tail, at the top left, points at the text it is about.
class _SpeechBubble extends CustomPainter {
  final Color color, edge;
  const _SpeechBubble({required this.color, required this.edge});

  @override
  void paint(Canvas canvas, Size size) {
    const tail = 11.0, radius = 14.0;
    final body = RRect.fromLTRBR(tail, 0, size.width, size.height, const Radius.circular(radius));
    final path = Path()
      ..addRRect(body)
      ..moveTo(tail + 1, 8)
      ..quadraticBezierTo(tail - 3, 13, 0, 17)
      ..quadraticBezierTo(tail + 4, 18, tail + 1, 24)
      ..close();
    canvas.drawShadow(path.shift(const Offset(0, 1)), const Color(0xFF6B5A00), 4, true);
    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [color, Color.lerp(color, edge, 0.35)!])
            .createShader(Offset.zero & size),
    );
    canvas.drawPath(path, Paint()..color = edge.withValues(alpha: 0.7)..style = PaintingStyle.stroke..strokeWidth = 0.8);
  }

  @override
  bool shouldRepaint(_SpeechBubble old) => old.color != color || old.edge != edge;
}
