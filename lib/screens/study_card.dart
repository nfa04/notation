import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../editor/rich_text_controller.dart';
import '../ink/pad_reading.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../markdown/markdown_view.dart';
import '../style/motion.dart';

/// One way to answer a card: a button, and the key 1, 2, ... in the order of the list.
class StudyRating {
  final Key key;
  final String label;

  /// A line under the label (when the card comes back).
  final String? hint;

  /// Drawn filled: the answer that is expected most often.
  final bool primary;

  const StudyRating({required this.key, required this.label, this.hint, this.primary = false});
}

/// An answer written by hand on a card: the pad shown under the card, and what was written on it.
class StudyWriting {
  final Widget pad;
  final PadAnswer answer;

  const StudyWriting({required this.pad, required this.answer});
}

/// The one card of every study screen (the assistant's and the graph's decks, the spaced-repetition review): a bar of how far
/// the round is, the card that turns over and back, and the buttons to answer. The screens keep what is studied and what an
/// answer does; this keeps what is seen and the keys: space turns the card, the arrows put it off and bring it back, 1, 2, ...
/// answer once the answer is showing.
class StudyCard extends StatefulWidget {
  /// Changes with every card in front (also when a skipped card puts another at the same place); the next one slides in.
  final Object cardKey;
  final String front, back;
  final bool flipped;
  final VoidCallback onFlip;

  /// The arrows: 1 to put the card off, -1 to bring it back. Null: no arrows.
  final ValueChanged<int>? onMove;
  final List<StudyRating> ratings;
  final ValueChanged<int> onRate;

  /// How far the round is, 0 to 1.
  final double progress;

  /// The row above the bar.
  final Widget header;

  /// A chip in the corner of the card (the page it is from).
  final Widget? corner;

  /// A picture above the text of a side (true: the question); null: none.
  final Widget? Function(bool front)? picture;

  /// Takes the keyboard at once (the review does; beside a chat box the typing field keeps it until the card is clicked).
  final bool autofocus;

  /// Set for a card that is answered by typing: says whether what was typed is right. The question has a field to type in and the
  /// answer says whether it was right; null: the card is turned over as usual.
  final bool Function(String typed)? typedCheck;

  /// Set when the card is answered by hand: the pad is shown under the card (on both sides, so that what was written stands beside the
  /// answer), and what [typedCheck] checks is what was read of it.
  final StudyWriting? writing;

  /// Something under the text of a side (true: the question); null: none.
  final Widget? Function(bool front)? under;

  const StudyCard({
    super.key,
    required this.cardKey,
    required this.front,
    required this.back,
    required this.flipped,
    required this.onFlip,
    required this.ratings,
    required this.onRate,
    required this.progress,
    required this.header,
    this.onMove,
    this.corner,
    this.picture,
    this.autofocus = false,
    this.typedCheck,
    this.writing,
    this.under,
  });

  @override
  State<StudyCard> createState() => _StudyCardState();
}

class _StudyCardState extends State<StudyCard> {
  final _focus = FocusNode(debugLabel: 'study card');
  final _typed = TextEditingController();
  final _typedFocus = FocusNode(debugLabel: 'typed answer');

  /// What was typed for the card that is shown, and whether it was right (null: nothing was checked yet).
  String _typedText = '';
  bool? _typedRight;

  @override
  void didUpdateWidget(StudyCard old) {
    super.didUpdateWidget(old);
    if (old.cardKey != widget.cardKey) {
      _typed.clear();
      _typedText = '';
      _typedRight = null;
    }
  }

  /// Checks what was typed and shows the answer.
  void _checkTyped() {
    final check = widget.typedCheck;
    final writing = widget.writing;
    if (check == null || widget.flipped || (writing != null && (writing.answer.unread || writing.answer.ink.isEmpty))) return;
    setState(() {
      _typedText = writing != null ? writing.answer.text.trim() : _typed.text.trim();
      _typedRight = check(_typedText);
    });
    widget.onFlip();
    _focus.requestFocus();
  }

  /// Which way the last change of card went: the next card comes in from that side.
  int _dir = 1;

  static const _digits = [
    [LogicalKeyboardKey.digit1, LogicalKeyboardKey.numpad1],
    [LogicalKeyboardKey.digit2, LogicalKeyboardKey.numpad2],
    [LogicalKeyboardKey.digit3, LogicalKeyboardKey.numpad3],
    [LogicalKeyboardKey.digit4, LogicalKeyboardKey.numpad4],
    [LogicalKeyboardKey.digit5, LogicalKeyboardKey.numpad5],
  ];

  @override
  void dispose() {
    _typed.dispose();
    _typedFocus.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    if (kb.isControlPressed || kb.isMetaPressed || kb.isAltPressed) return KeyEventResult.ignored;
    final key = e.logicalKey;
    if (widget.typedCheck != null && !widget.flipped && _typedFocus.hasFocus) return KeyEventResult.ignored; // (the keys are for the field)
    final at = widget.writing == null ? null : FocusManager.instance.primaryFocus?.context;
    if (at != null && (at.widget is EditableText || at.findAncestorWidgetOfExactType<EditableText>() != null)) return KeyEventResult.ignored; // (the reading is being corrected)
    if (key == LogicalKeyboardKey.space) {
      if (!node.hasPrimaryFocus) return KeyEventResult.ignored; // (a focused button takes the space itself)
      widget.onFlip();
    } else if (widget.onMove != null && (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowLeft)) {
      _dir = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
      widget.onMove!(_dir);
    } else {
      final i = _digits.indexWhere((d) => d.contains(key));
      if (i < 0 || i >= widget.ratings.length) return KeyEventResult.ignored;
      // (a rating is only given once the answer has been seen)
      if (widget.flipped) {
        _dir = 1;
        widget.onRate(i);
      }
    }
    return KeyEventResult.handled;
  }

  String _rateKeys() => widget.ratings.length < 2 ? '1' : '1-${widget.ratings.length}';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final front = !widget.flipped;
    return Focus(
      focusNode: _focus,
      autofocus: widget.autofocus,
      onKeyEvent: _key,
      child: LayoutBuilder(builder: (context, box) {
        // a wide window: the card is about a page wide and as tall as a card needs, centred; a phone's screen is filled as before
        final writing = widget.writing;
        final wide = box.maxWidth > _pageWidth + 32 && box.maxHeight.isFinite;
        // (with a pad under it the card keeps a height of its own and the whole scrolls: there is not room for both on a small screen)
        final cardHeight = writing != null ? (box.maxHeight * 0.38).clamp(220.0, 420.0) : (wide ? (box.maxHeight * 0.5).clamp(320.0, 480.0) : null);
        Widget card(Widget child) => cardHeight != null ? SizedBox(height: cardHeight, child: child) : Expanded(child: child);
        final content = Align(
          alignment: wide ? Alignment.center : Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wide ? _pageWidth + 32 : double.infinity),
            child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: wide || writing != null ? MainAxisSize.min : MainAxisSize.max, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          widget.header,
          const SizedBox(height: 4),
          TweenAnimationBuilder<double>(
            tween: Tween(end: widget.progress),
            duration: Motion.of(context, Motion.medium),
            curve: Motion.curveIn,
            builder: (context, v, _) => LinearProgressIndicator(value: v),
          ),
          const SizedBox(height: 12),
          card(
            GestureDetector(
              key: const ValueKey('flashcard'),
              onTap: () {
                _focus.requestFocus();
                widget.onFlip();
              },
              // the next card comes in from the right while the one before leaves to the left; turning the same card over is the flip inside
              child: AnimatedSwitcher(
                duration: Motion.of(context, Motion.medium),
                switchInCurve: Motion.curveIn,
                switchOutCurve: Motion.curveOut,
                transitionBuilder: (child, animation) {
                  final side = (child.key == ValueKey(widget.cardKey) ? 0.12 : -0.12) * _dir;
                  return FadeTransition(opacity: animation, child: SlideTransition(position: Tween(begin: Offset(side, 0), end: Offset.zero).animate(animation), child: child));
                },
                child: FlipCard(
                  key: ValueKey(widget.cardKey),
                  front: front,
                  face: (front) => CardFace(
                    front: front,
                    text: front ? widget.front : widget.back,
                    picture: widget.picture?.call(front),
                    under: widget.under?.call(front),
                    corner: widget.corner,
                    hint: front ? 'Tap to see the answer' : null,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (writing != null) ...[writing.pad, const SizedBox(height: 8)],
          if (front && writing != null && widget.typedCheck != null && writing.answer.reader.canRead)
            ListenableBuilder(
              listenable: writing.answer,
              builder: (context, _) => Row(children: [
                Expanded(
                    child: FilledButton(
                        key: const ValueKey('typed-check'), onPressed: writing.answer.unread || writing.answer.ink.isEmpty ? null : _checkTyped, child: Text(tr(writing.answer.busy ? 'Reading...' : 'Check')))),
                const SizedBox(width: 8),
                OutlinedButton(key: const ValueKey('flashcard-flip'), onPressed: widget.onFlip, child: Text(tr('Show the answer'))),
              ]),
            )
          else if (front && widget.typedCheck != null && writing == null) ...[
            TextField(
              key: const ValueKey('typed-answer'),
              controller: _typed,
              focusNode: _typedFocus,
              autofocus: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _checkTyped(),
              decoration: InputDecoration(hintText: tr('Type the answer'), border: const OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: FilledButton(key: const ValueKey('typed-check'), onPressed: _checkTyped, child: Text(tr('Check')))),
              const SizedBox(width: 8),
              OutlinedButton(key: const ValueKey('flashcard-flip'), onPressed: widget.onFlip, child: Text(tr('Show the answer'))),
            ]),
          ] else if (front)
            FilledButton(
              key: const ValueKey('flashcard-flip'),
              onPressed: widget.onFlip,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Text('Show the answer'),
                const SizedBox(width: 8),
                Text.verbatim('␣', style: TextStyle(fontSize: 12, color: scheme.onPrimary.withValues(alpha: 0.7))),
              ]),
            )
          else ...[
            if (_typedRight != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  Icon(_typedRight! ? Symbols.check_circle : Symbols.cancel, size: 18, color: _typedRight! ? scheme.primary : scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text.verbatim(
                      _typedRight! ? tr('Right') : tr('Not quite: you typed {typed}', {'typed': _typedText.isEmpty ? '-' : _typedText}),
                      key: const ValueKey('typed-result'),
                    ),
                  ),
                ]),
              ),
            Row(children: [
              for (final (i, r) in widget.ratings.indexed) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(
                  child: (r.primary ? FilledButton.new : OutlinedButton.new)(
                    key: r.key,
                    // (four buttons share a phone's width: the buttons' own wide side padding would leave the names a letter wide)
                    style: ButtonStyle(padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 6, vertical: 8))),
                    onPressed: () {
                      _dir = 1;
                      widget.onRate(i);
                    },
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      // the key that gives this answer stands in front of its name
                      // (only where there is a keyboard to press it)
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        if (_keyboard) ...[
                          Text.verbatim('${i + 1}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                          const SizedBox(width: 6),
                        ],
                        Flexible(child: Text(r.label, maxLines: 1, softWrap: false, overflow: TextOverflow.fade)),
                      ]),
                      if (r.hint != null) Text.verbatim(r.hint!, maxLines: 1, softWrap: false, overflow: TextOverflow.fade, style: const TextStyle(fontSize: 11)),
                    ]),
                  ),
                ),
              ],
            ]),
          ],
          if (_keyboard)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                widget.onMove == null
                    ? 'Keys: space turns the card, ${_rateKeys()} rate'
                    : 'Keys: space turns the card, arrows go to the next card, ${_rateKeys()} rate',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ),
        ]),
            ),
          ),
        );
        return writing == null ? content : SingleChildScrollView(child: content);
      }),
    );
  }

  static const _pageWidth = 720.0;

  /// Only where there is a keyboard to press (not on a phone or tablet).
  bool get _keyboard => switch (defaultTargetPlatform) {
        TargetPlatform.android || TargetPlatform.iOS || TargetPlatform.fuchsia => false,
        _ => true,
      };
}

/// One side of a card as it is studied (also the preview of the card editor). It fills the height it is given.
class CardFace extends StatelessWidget {
  final bool front;
  final String text;

  /// A picture above the text, and a chip in the corner; null: none.
  final Widget? picture, corner;

  /// Something under the text; null: none.
  final Widget? under;

  /// A word in the other corner (that a tap turns the card); null: none.
  final String? hint;

  const CardFace({super.key, required this.front, required this.text, this.picture, this.corner, this.hint, this.under});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final on = front ? scheme.onPrimaryContainer : scheme.onTertiaryContainer;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(color: front ? scheme.primaryContainer : scheme.tertiaryContainer, borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(front ? 'Question' : 'Answer', style: TextStyle(fontSize: 12, letterSpacing: 0.6, color: on.withValues(alpha: 0.7))),
        const SizedBox(height: 8),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (picture case final picture?) ...[
                  ConstrainedBox(constraints: const BoxConstraints(maxHeight: 420), child: picture),
                  if (text.trim().isNotEmpty) const SizedBox(height: 12),
                ],
                CardFaceText(text, key: ValueKey(front ? 'flashcard-front' : 'flashcard-back'), color: on),
                if (under case final under?) Padding(padding: const EdgeInsets.only(top: 12), child: under),
              ]),
            ),
          ),
        ),
        Row(children: [
          ?corner,
          Expanded(
            child: hint == null ? const SizedBox.shrink() : Text(hint!, textAlign: TextAlign.end, style: TextStyle(fontSize: 12, color: on.withValues(alpha: 0.7))),
          ),
        ]),
      ]),
    );
  }
}

/// Whether [text] has anything that Markdown draws otherwise than as it is typed: formulas, bold, italics, code, lists, tables, headings.
bool looksLikeMarkdown(String text) =>
    text.contains(r'$') || RegExp(r'\*\*|__|`|(^|\n)\s*([-*+] |\d+[.)] |#{1,6} |\||> )|(^|\s)[*_][^\s*_]').hasMatch(text);

/// The text of a side of a card: plain text as it is, centred; Markdown (with formulas) drawn as in a note.
class CardFaceText extends StatefulWidget {
  final String text;
  final Color color;
  final double fontSize;
  /// Read as running text: the theme's body size instead of a card face's.
  final bool body;

  const CardFaceText(this.text, {super.key, required this.color, this.fontSize = 20, this.body = false});

  @override
  State<CardFaceText> createState() => _CardFaceTextState();
}

class _CardFaceTextState extends State<CardFaceText> {
  RichInlineTextController? _controller;

  void _take() {
    if (!looksLikeMarkdown(widget.text)) {
      _controller?.dispose();
      _controller = null;
      return;
    }
    (_controller ??= RichInlineTextController()).text = widget.text;
  }

  @override
  void initState() {
    super.initState();
    _take();
  }

  @override
  void didUpdateWidget(CardFaceText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _take();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final reading = widget.body ? Theme.of(context).textTheme.bodyLarge : null;
    final size = reading?.fontSize ?? widget.fontSize;
    if (c == null) return Text.verbatim(widget.text, textAlign: TextAlign.center, style: TextStyle(fontSize: size, color: widget.color));
    return Semantics(label: widget.text, child: MarkdownView(controller: c, fontSize: size * 0.9, textColor: widget.color));
  }
}

