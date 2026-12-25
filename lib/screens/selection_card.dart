import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../ai/selection_reading.dart';
import '../ai/text_provider.dart';
import '../ink/ink_recognizer.dart' show DownloadableModel;
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import 'assistant_panel.dart' show ChatText;
import 'lookup_panel.dart' show translateLanguages;
import 'openai_model_switcher.dart';
import 'selection_card_actions.dart';
import 'selection_card_controller.dart';

/// The card's width beside a selection, and how tall it grows before it scrolls inside.
const selectionCardWidth = 392.0;
const selectionCardHeight = 520.0;

/// Where the card goes: beside [selection] (right of it, else left, else below or above), never over it while there is room, and always
/// inside [area]. It is pinned at [top] or, above the selection, at [bottom], so that it stays in place while the answer grows.
({double left, double? top, double? bottom, double width, double maxHeight}) placeSelectionCard(Rect? selection, Size area) {
  const edge = Paper.gapM, gap = 12.0, least = 240.0;
  final width = math.max(0.0, math.min(selectionCardWidth, area.width - 2 * edge));
  final height = math.max(0.0, math.min(selectionCardHeight, area.height - 2 * edge));
  if (selection == null) return (left: area.width - width - edge, top: edge, bottom: null, width: width, maxHeight: height);
  double x(double v) => v.clamp(edge, math.max(edge, area.width - width - edge)).toDouble();
  double y(double v) => v.clamp(edge, math.max(edge, area.height - height - edge)).toDouble();
  if (area.width - selection.right >= width + gap + edge) return (left: selection.right + gap, top: y(selection.top), bottom: null, width: width, maxHeight: height);
  if (selection.left >= width + gap + edge) return (left: selection.left - gap - width, top: y(selection.top), bottom: null, width: width, maxHeight: height);
  final below = area.height - selection.bottom - gap - edge, above = selection.top - gap - edge;
  if (below >= least && below >= above) {
    return (left: x(selection.left), top: math.max(edge, selection.bottom + gap), bottom: null, width: width, maxHeight: math.min(height, below));
  }
  if (above >= least) return (left: x(selection.left), top: null, bottom: math.max(edge, area.height - selection.top + gap), width: width, maxHeight: math.min(height, above));
  // (no room on any side: at the right edge, over it)
  return (left: x(area.width), top: y(selection.top), bottom: null, width: width, maxHeight: height);
}

/// The helpers on a selection: a card beside it, or on a phone a sheet at the bottom that leaves the note usable (there is no barrier).
/// Tabs of the first three actions, "More" and close; the answer; a field to ask more; and what can be done with it.
class SelectionCard extends StatefulWidget {
  final SelectionCardController controller;
  final bool sheet;
  final VoidCallback onClose;

  const SelectionCard({super.key, required this.controller, required this.onClose, this.sheet = false});

  @override
  State<SelectionCard> createState() => _SelectionCardState();
}

class _SelectionCardState extends State<SelectionCard> {
  final _field = TextEditingController();
  final _question = TextEditingController(), _back = TextEditingController();
  final _correction = TextEditingController();
  bool _correcting = false;
  String _suggested = '', _backed = '';

  SelectionCardController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    _field.dispose();
    _question.dispose();
    _back.dispose();
    _correction.dispose();
    super.dispose();
  }

  /// Escape closes the card, wherever the focus is; not while a dialog or a menu is over it.
  bool _key(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape || !mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    widget.onClose();
    return true;
  }

  Future<void> _send() async {
    final text = _field.text;
    if (text.trim().isEmpty || c.answer.busy) return;
    _field.clear();
    await c.ask(text);
  }

  void _say(String message) => ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text.verbatim(message)));

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: c, builder: (context, _) => _card(context));

  Widget _card(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final line = BorderSide(color: scheme.outlineVariant);
    final shape = widget.sheet
        ? RoundedRectangleBorder(borderRadius: const BorderRadius.vertical(top: Radius.circular(Paper.radiusPage)), side: line)
        : RoundedRectangleBorder(borderRadius: BorderRadius.circular(Paper.radiusPage), side: line);
    final divider = Divider(height: 1, thickness: 1, color: scheme.outlineVariant);
    return Material(
      key: const ValueKey('selection-card'),
      color: scheme.surface,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(builder: (context, box) {
        // (with little height or large text the field and the buttons scroll with the answer, so that nothing is cut off)
        final tight = box.maxHeight < 360 || MediaQuery.textScalerOf(context).scale(10) > 13;
        final below = <Widget>[
          if (!c.makingCard) ...[divider, _askRow(context), divider, _footer(context)],
        ];
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.sheet)
            Center(child: Container(width: 32, height: 4, margin: const EdgeInsets.only(top: 8), decoration: BoxDecoration(color: scheme.outlineVariant, borderRadius: BorderRadius.circular(2)))),
          _header(context),
          divider,
          Flexible(
            child: SingleChildScrollView(
              key: const ValueKey('selection-card-body'),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                  child: c.makingCard ? _cardMaker(context) : _body(context),
                ),
                if (tight) ...below,
              ]),
            ),
          ),
          if (!tight) ...below,
        ]);
      }),
    );
  }

  // ---- the top

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    final close = IconButton(key: const ValueKey('selection-card-close'), tooltip: tr('Close'), icon: const Icon(Symbols.close, size: 20), onPressed: widget.onClose);
    if (c.makingCard) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
        child: Row(children: [Expanded(child: Text(tr('Make card'), style: theme.textTheme.titleSmall)), close]),
      );
    }
    final tabs = [...c.actions.primary];
    final shown = c.action;
    if (shown != null && !tabs.contains(shown)) tabs.add(shown);
    Widget tab(CardAction a) {
      final current = a == c.action;
      return Semantics(
        selected: current,
        button: true,
        child: InkWell(
          key: ValueKey('card-tab-${a.id}'),
          onTap: () => unawaited(c.show(a)),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 40),
            alignment: Alignment.center,
            decoration: BoxDecoration(border: Border(bottom: BorderSide(width: 2, color: current ? theme.colorScheme.onSurface : Colors.transparent))),
            child: Text.verbatim(a.label, style: theme.textTheme.labelLarge?.copyWith(color: current ? theme.colorScheme.onSurface : theme.colorScheme.onSurfaceVariant)),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      child: Row(children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [for (final (i, a) in tabs.indexed) Padding(padding: EdgeInsetsDirectional.only(start: i == 0 ? 0 : 18), child: tab(a))]),
          ),
        ),
        if (c.actions.more.isNotEmpty)
          PopupMenuButton<CardAction>(
            key: const ValueKey('selection-card-more'),
            tooltip: tr('More'),
            icon: const Icon(Symbols.more_horiz, size: 20),
            onSelected: (a) => unawaited(c.show(a)),
            itemBuilder: (context) => [
              for (final a in c.actions.more)
                PopupMenuItem(
                  key: ValueKey('card-more-${a.id}'),
                  value: a,
                  child: Row(children: [Icon(a.icon, size: 20), const SizedBox(width: 12), Flexible(child: Text.verbatim(a.label))]),
                ),
            ],
          ),
        close,
      ]),
    );
  }

  // ---- the answer

  Widget _body(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final a = c.answer;
    final help = c.action?.help;
    final provider = c.ai?.provider;
    final ink = c.reading.kind == SelectionKind.ink;
    Widget markdown(String text, {Key? key}) => ChatText(text, key: key, color: scheme.onSurface);
    final parts = <Widget>[
      if (c.ai != null && !a.byApp) Align(alignment: AlignmentDirectional.centerStart, child: OpenAiModelSwitcher(ai: c.ai!)),
      if (ink && c.readAs.isNotEmpty) _readAs(context),
      if (a.byApp) Text(tr('Checked by the app'), key: const ValueKey('card-by-app'), style: muted),
      if (help == SelectionHelp.rewrite)
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final w in RewriteWay.values) ChoiceChip(key: ValueKey('rewrite-${w.name}'), label: Text(tr(w.label)), selected: c.way == w, onSelected: (_) => unawaited(c.rewrite(w))),
        ]),
      if (help == SelectionHelp.translate)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: DropdownButton<String>(
            key: const ValueKey('card-language'),
            value: c.language,
            underline: const SizedBox.shrink(),
            items: [for (final e in translateLanguages.entries) DropdownMenuItem(value: e.key, child: Text.verbatim(e.value))],
            onChanged: (code) => code == null ? null : unawaited(c.translateTo(code)),
          ),
        ),
      if (a.hints.isNotEmpty)
        for (final (i, h) in a.hints.indexed) markdown(h, key: ValueKey('card-hint-${i + 1}'))
      else if (a.text.isNotEmpty)
        markdown(a.text, key: const ValueKey('card-answer')),
      if (c.hasMoreHints)
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilledButton(key: const ValueKey('card-next-hint'), onPressed: a.busy ? null : () => unawaited(c.nextHint()), child: Text(tr('Next hint'))),
          Text(tr('{n} of 3', {'n': a.hints.length}), style: muted),
        ]),
      for (final (i, s) in a.said.indexed) ...[
        Text.verbatim(s.question, key: ValueKey('card-asked-$i'), style: theme.textTheme.labelLarge),
        if (s.answer.isNotEmpty) markdown(s.answer, key: ValueKey('card-reply-$i')),
      ],
      if (help == SelectionHelp.quiz && a.done && !a.awaiting && !a.busy)
        Align(alignment: AlignmentDirectional.centerStart, child: OutlinedButton(key: const ValueKey('card-next-question'), onPressed: () => unawaited(c.nextQuestion()), child: Text(tr('Next question')))),
      if (help == SelectionHelp.rewrite && a.done && c.host.replace != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton(
            key: const ValueKey('card-replace'),
            onPressed: () async {
              final why = await c.replace();
              if (!mounted) return;
              if (why == null) {
                widget.onClose();
              } else {
                _say(why);
              }
            },
            child: Text(tr('Replace')),
          ),
        ),
      if (a.needsDownload && provider != null) ...[
        Text.verbatim(provider is DownloadableModel
            ? tr('It needs a download of about {size} GB, once.', {'size': ((provider as DownloadableModel).sizeMb / 1000).toStringAsFixed(1)})
            : tr('It needs setting up first.')),
        Align(alignment: AlignmentDirectional.centerStart, child: FilledButton(key: const ValueKey('card-download'), onPressed: () => unawaited(c.download()), child: Text(tr('Download')))),
      ],
      if (a.busy && provider != null && provider.state == ProviderState.downloading && provider is DownloadableModel)
        ListenableBuilder(listenable: provider, builder: (context, _) => LinearProgressIndicator(value: (provider as DownloadableModel).progress > 0 ? (provider as DownloadableModel).progress : null))
      else if (a.busy)
        Row(children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
          const SizedBox(width: 12),
          Expanded(child: Text.verbatim(a.status, style: muted)),
          TextButton(key: const ValueKey('card-stop'), onPressed: c.stop, child: Text(tr('Stop'))),
        ]),
      if (a.error != null) ...[
        Text.verbatim(a.error!, key: const ValueKey('card-error'), style: TextStyle(color: scheme.error)),
        Align(alignment: AlignmentDirectional.centerStart, child: TextButton(key: const ValueKey('card-retry'), onPressed: () => unawaited(c.retry()), child: Text(tr('Try again')))),
      ],
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final (i, p) in parts.indexed) Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : 10), child: p)],
    );
  }

  /// What was read from the handwriting, so that a misreading is seen, with a way to put it right.
  Widget _readAs(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    void done() {
      final text = _correction.text.trim();
      setState(() => _correcting = false);
      if (text.isNotEmpty && text != c.readAs) unawaited(c.correct(text));
    }

    if (_correcting) {
      return TextField(
        key: const ValueKey('card-correction'),
        controller: _correction,
        autofocus: true,
        minLines: 1,
        maxLines: 4,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => done(),
        decoration: InputDecoration(labelText: tr('What it says'), suffixIcon: IconButton(key: const ValueKey('card-correction-done'), tooltip: tr('Done'), icon: const Icon(Symbols.check), onPressed: done)),
      );
    }
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
      Text.verbatim(tr('Read from your handwriting: {text}', {'text': c.readAs}), key: const ValueKey('card-read-as'), style: muted),
      TextButton(
        key: const ValueKey('card-correct'),
        onPressed: () {
          _correction.text = c.content == SelectionContent.maths ? c.readAs.replaceAll('; ', '\n') : c.readAs;
          setState(() => _correcting = true);
        },
        child: Text(tr('Correct')),
      ),
    ]);
  }

  // ---- the field and the buttons

  Widget _askRow(BuildContext context) {
    final quiz = c.action?.help == SelectionHelp.quiz && c.answer.awaiting;
    final busy = c.answer.busy;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      child: Row(children: [
        Expanded(
          child: TextField(
            key: const ValueKey('card-ask'),
            controller: _field,
            autofocus: c.action == null,
            enabled: c.hasAi,
            minLines: 1,
            maxLines: 3,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => unawaited(_send()),
            decoration: InputDecoration(
              hintText: tr(quiz ? 'Your answer' : 'Ask about this'),
              filled: false,
              isDense: true,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
            ),
          ),
        ),
        IconButton(key: const ValueKey('card-send'), tooltip: tr('Send'), icon: const Icon(Symbols.send, size: 20), onPressed: c.hasAi && !busy ? () => unawaited(_send()) : null),
      ]),
    );
  }

  Widget _footer(BuildContext context) {
    final taken = c.taken;
    Widget button(String key, IconData icon, String label, VoidCallback? on) => TextButton.icon(key: ValueKey(key), onPressed: on, icon: Icon(icon, size: 18), label: Text(tr(label)));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Wrap(alignment: WrapAlignment.spaceBetween, children: [
        if (c.host.add != null)
          button('card-add', Symbols.post_add, 'Add to note', taken.isEmpty
              ? null
              : () async {
                  await c.host.add!(taken);
                  if (mounted) widget.onClose();
                }),
        if (c.cardsOn && c.host.keepCard != null) button('card-make', Symbols.style, 'Make card', () => unawaited(c.showCardMaker())),
        if (c.host.openChat != null) button('card-chat', Symbols.forum, 'Open in chat', () => c.host.openChat!(c.reading, c.said)),
      ]),
    );
  }

  // ---- a flashcard

  Widget _cardMaker(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    // (a new suggestion replaces what is in the field; what was typed otherwise stays)
    if (c.question != _suggested) {
      _suggested = c.question;
      _question.text = c.question;
    }
    if (c.back != _backed) {
      _backed = c.back;
      _back.text = c.back;
    }
    Widget field(String key, TextEditingController controller) => TextField(key: ValueKey(key), controller: controller, minLines: 1, maxLines: 5, onChanged: (_) => setState(() {}));
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(tr(c.question.isEmpty ? 'Question' : 'Question, suggested'), style: muted),
      const SizedBox(height: 4),
      field('card-front', _question),
      if (c.suggesting) const Padding(padding: EdgeInsets.only(top: 4), child: LinearProgressIndicator()),
      const SizedBox(height: 12),
      Text(tr('Answer, from your note'), style: muted),
      const SizedBox(height: 4),
      field('card-back', _back),
      if (c.cardError != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text.verbatim(c.cardError!, style: TextStyle(color: theme.colorScheme.error))),
      const SizedBox(height: 16),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton(
          key: const ValueKey('card-keep'),
          onPressed: _question.text.trim().isEmpty || _back.text.trim().isEmpty
              ? null
              : () async {
                  await c.host.keepCard!(c.reading, _question.text.trim(), _back.text.trim());
                  if (mounted) widget.onClose();
                },
          child: Text(tr('Keep card')),
        ),
        if (c.hasAi) OutlinedButton(key: const ValueKey('card-another'), onPressed: c.suggesting ? null : () => unawaited(c.suggest()), child: Text(tr('Another question'))),
      ]),
    ]);
  }
}

/// The card over the editor's page area: it stands beside what was selected (see [placeSelectionCard]) and follows it when the page
/// moves, or is a sheet at the bottom on a phone. Nothing around it is blocked.
class SelectionCardLayer extends StatefulWidget {
  final SelectionCardController controller;
  final VoidCallback onClose;
  final bool sheet;

  /// Where the selection is in the coordinates of the area (found by its render box), and what tells that it moved.
  final Rect? Function(RenderBox area) anchor;
  final Listenable moves;

  const SelectionCardLayer({super.key, required this.controller, required this.onClose, required this.anchor, required this.moves, this.sheet = false});

  @override
  State<SelectionCardLayer> createState() => _SelectionCardLayerState();
}

class _SelectionCardLayerState extends State<SelectionCardLayer> {
  bool _queued = false;
  Rect? _last;

  @override
  void initState() {
    super.initState();
    widget.moves.addListener(_later);
    _later();
  }

  @override
  void didUpdateWidget(SelectionCardLayer old) {
    super.didUpdateWidget(old);
    if (old.moves != widget.moves) {
      old.moves.removeListener(_later);
      widget.moves.addListener(_later);
    }
    if (old.controller != widget.controller) _last = null;
    _later();
  }

  @override
  void dispose() {
    widget.moves.removeListener(_later);
    super.dispose();
  }

  /// Once the page is laid out: where the selection is now.
  void _later() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted || widget.sheet) return;
      final area = context.findRenderObject();
      if (area is! RenderBox || !area.attached || !area.hasSize) return;
      final rect = widget.anchor(area);
      // (scrolled out of sight: the card stays where it was)
      if (rect != null && rect != _last && (_last == null || rect.overlaps(Offset.zero & area.size))) setState(() => _last = rect);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final card = SelectionCard(key: ObjectKey(widget.controller), controller: widget.controller, onClose: widget.onClose, sheet: widget.sheet);
        if (widget.sheet) {
          return Align(
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(constraints: BoxConstraints(maxHeight: box.maxHeight * 0.65, minWidth: box.maxWidth), child: card),
          );
        }
        final at = placeSelectionCard(_last, box.biggest);
        return Stack(children: [
          Positioned(
            left: at.left,
            top: at.top,
            bottom: at.bottom,
            width: at.width,
            child: ConstrainedBox(constraints: BoxConstraints(maxHeight: at.maxHeight), child: card),
          ),
        ]);
      });
}
