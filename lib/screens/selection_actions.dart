import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/selection_reading.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';

/// The actions every selection has, whatever it is (handwriting, written text, a text box, a PDF's text, an answer), in this order.
enum SharedAction {
  ask,
  explain,
  makeCards,
  link,
  copy,

  /// Handwriting only: lays the reading over it as text ("Show as text"; hidden while it has no handler).
  showAsText,
}

/// What each shared action does for one selection; an action without a handler is not offered.
class SharedHandlers {
  final VoidCallback? ask, explain, makeCards, link, copy, showAsText;

  /// Keys for the buttons (the ones the buttons had before keep theirs).
  final Map<SharedAction, Key> keys;

  const SharedHandlers({this.ask, this.explain, this.makeCards, this.link, this.copy, this.showAsText, this.keys = const {}});
}

/// One button of the selection's menu.
class SelectionItem {
  final Key? key;
  final Widget icon;
  final String label;
  final VoidCallback? onPressed;

  /// For the pill: tucked into "More".
  final bool more;

  /// For the pill: shown behind "More" as its words, for what no icon says (a spelling suggestion, the tool of an extension).
  final bool spelled;

  const SelectionItem({this.key, required this.icon, required this.label, required this.onPressed, this.more = false, this.spelled = false});
}

/// The shared actions of [reading] that [h] has a handler for, in their fixed order.
List<(SharedAction, SelectionItem)> sharedItems(SelectionReading reading, SharedHandlers h) {
  SelectionItem item(SharedAction a, IconData icon, String label, VoidCallback? on) => SelectionItem(key: h.keys[a] ?? ValueKey('selection-${a.name}'), icon: Icon(icon), label: tr(label), onPressed: on);
  return [
    if (h.ask != null) (SharedAction.ask, item(SharedAction.ask, Symbols.auto_awesome, 'Ask about this', h.ask)),
    if (h.explain != null) (SharedAction.explain, item(SharedAction.explain, Symbols.lightbulb, 'Explain', h.explain)),
    if (h.makeCards != null) (SharedAction.makeCards, item(SharedAction.makeCards, Symbols.style, 'Make cards', h.makeCards)),
    if (h.link != null) (SharedAction.link, item(SharedAction.link, Symbols.link, 'Link to...', h.link)),
    if (h.copy != null) (SharedAction.copy, item(SharedAction.copy, Symbols.content_copy, reading.copiesLatex ? 'Copy as LaTeX' : 'Copy as text', h.copy)),
    if (h.showAsText != null && reading.kind == SelectionKind.ink) (SharedAction.showAsText, item(SharedAction.showAsText, Symbols.text_fields, 'Show as text', h.showAsText)),
  ];
}

/// The pill above a selection: the shared actions, a 1 px rule, then what is this kind's own (and a "More" toggle that
/// smoothly expands inline to the side to reveal rarely used actions).
/// Where it is wider than the room there is (a tablet held upright, a panel beside the page), it goes on in a second row.
class SelectionPill extends StatefulWidget {
  final List<(SharedAction, SelectionItem)> shared;

  /// The kind's own buttons (already made, so that they keep their keys, tooltips and looks).
  final List<Widget> own;

  /// What is behind "More".
  final List<SelectionItem> more;

  /// Buttons that are not the shared ones (a phone's pill: one button for the sheet and the trash).
  final List<Widget>? bare;

  /// Actions shown with their words, first (where there is no room for words, as icons with tooltips).
  final List<SelectionItem> words;

  /// Whether what is behind "More" is there from the start.
  final bool moreOpen;

  const SelectionPill({super.key, required this.shared, this.own = const [], this.more = const [], this.moreOpen = false})
      : bare = null,
        words = const [];

  const SelectionPill.words({super.key, required this.words, this.own = const [], this.more = const []})
      : shared = const [],
        moreOpen = false,
        bare = null;

  const SelectionPill.bare(List<Widget> this.bare, {super.key})
      : shared = const [],
        words = const [],
        moreOpen = false,
        own = const [],
        more = const [];

  @override
  State<SelectionPill> createState() => _SelectionPillState();
}

class _SelectionPillState extends State<SelectionPill> {
  late bool _moreOpen = widget.moreOpen;

  /// Whether the words fit beside the other buttons in [width].
  bool _roomForWords(BuildContext context, double width) {
    final style = Theme.of(context).textTheme.labelLarge;
    var needed = 16 + 10 + 40.0 * (widget.own.length + (widget.more.isNotEmpty ? 1 : 0));
    for (final i in widget.words) {
      final painter = TextPainter(text: TextSpan(text: i.label, style: style), textDirection: Directionality.of(context), textScaler: MediaQuery.textScalerOf(context), maxLines: 1)..layout();
      needed += painter.width + 18 + 6 + 20;
      painter.dispose();
    }
    return needed <= width;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasMore = widget.more.isNotEmpty;
    return Material(
      color: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: const BorderRadius.all(Radius.circular(Paper.radiusPage)), side: BorderSide(color: scheme.outlineVariant)),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(builder: (context, box) {
        final spelled = widget.words.isNotEmpty && _roomForWords(context, box.maxWidth);
        // only "More" unfolds smoothly: with any other change (something else is selected, a narrower window) the pill has its new size at
        // once (a new key), or its last buttons would be cut off, and not to be pressed, while it grows
        final holds = [for (final (a, _) in widget.shared) a.name, for (final i in widget.words) i.label, widget.own.length, widget.bare?.length, for (final i in widget.more) i.label].join('|');
        return AnimatedSize(
          key: ValueKey((box.maxWidth, spelled, holds)),
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: Alignment.centerLeft,
          clipBehavior: Clip.antiAlias,
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ...?widget.bare,
              for (final i in widget.words)
                if (spelled)
                  TextButton.icon(
                    key: i.key,
                    style: TextButton.styleFrom(foregroundColor: scheme.onSurface, padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: const Size(40, 40), textStyle: Theme.of(context).textTheme.labelLarge),
                    onPressed: i.onPressed,
                    icon: IconTheme.merge(data: const IconThemeData(size: 18), child: i.icon),
                    label: Text.verbatim(i.label),
                  )
                else
                  IconButton(key: i.key, icon: i.icon, tooltip: i.label, visualDensity: VisualDensity.compact, onPressed: i.onPressed),
              for (final (_, i) in widget.shared)
                IconButton(key: i.key, icon: i.icon, tooltip: i.label, visualDensity: VisualDensity.compact, onPressed: i.onPressed),
              if ((widget.shared.isNotEmpty || widget.words.isNotEmpty) && (widget.own.isNotEmpty || hasMore))
                Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: SizedBox(key: const ValueKey('selection-rule'), width: 1, height: 22, child: ColoredBox(color: scheme.outlineVariant))),
              ...widget.own,
              if (hasMore && _moreOpen)
                for (final i in widget.more)
                  if (i.onPressed != null)
                    if (i.spelled)
                      TextButton(
                        key: i.key,
                        style: TextButton.styleFrom(foregroundColor: scheme.onSurface, padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: const Size(40, 40), textStyle: Theme.of(context).textTheme.labelLarge),
                        onPressed: i.onPressed,
                        child: Text.verbatim(i.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                      )
                    else
                      IconButton(key: i.key, icon: i.icon, tooltip: i.label, visualDensity: VisualDensity.compact, onPressed: i.onPressed),
              if (hasMore)
                SelectionMoreButton(
                  items: widget.more,
                  expanded: _moreOpen,
                  onToggle: () => setState(() => _moreOpen = !_moreOpen),
                ),
            ],
          ),
        );
      }),
    );
  }
}

/// "More": toggles inline expansion of the rarely used actions to the side (or opens a menu if no [onToggle] is given).
class SelectionMoreButton extends StatelessWidget {
  final List<SelectionItem> items;
  final bool expanded;
  final VoidCallback? onToggle;

  const SelectionMoreButton({super.key, required this.items, this.expanded = false, this.onToggle});

  @override
  Widget build(BuildContext context) {
    // (as big as the compact buttons beside it: a taller button would make the pill taller, and it would cover the selection)
    return SizedBox(
      width: 40,
      height: 40,
      child: Builder(
        builder: (buttonContext) => IconButton(
          key: const ValueKey('selection-more'),
          tooltip: expanded ? tr('Less') : tr('More'),
          icon: Icon(expanded ? Symbols.chevron_left : Symbols.more_horiz),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          visualDensity: VisualDensity.compact,
          onPressed: onToggle ??
              () async {
                final button = buttonContext.findRenderObject();
                final overlay = Navigator.of(buttonContext).overlay?.context.findRenderObject();
                if (button is! RenderBox || overlay is! RenderBox) return;
                final topLeft = button.localToGlobal(Offset.zero);
                final bottomRight = button.localToGlobal(button.size.bottomRight(Offset.zero));
                final position = RelativeRect.fromRect(
                  Rect.fromPoints(topLeft, bottomRight),
                  Offset.zero & overlay.size,
                );
                final chosen = await showMenu<VoidCallback>(
                  context: buttonContext,
                  position: position,
                  items: [
                    for (final i in items)
                      if (i.onPressed != null)
                        PopupMenuItem<VoidCallback>(
                          key: i.key,
                          value: i.onPressed!,
                          child: Row(children: [
                            IconTheme.merge(data: const IconThemeData(size: 20), child: i.icon),
                            const SizedBox(width: 12),
                            Flexible(child: Text.verbatim(i.label)),
                          ]),
                        ),
                  ],
                );
                chosen?.call();
              },
        ),
      ),
    );
  }
}

/// Renders a text selection context menu using the same compact [SelectionPill] visual design
/// as selected vectors: icon buttons with tooltips for primary/edit actions, a 1 px divider,
/// and "More" for secondary actions (lookups, summaries, extensions, etc.): an icon where there is one for the action, else its words.
/// Where nothing is selected (the cursor in a misspelled word) "More" is open from the start: what it holds is what the menu is for.
Widget selectionPillMenu(
  BuildContext context,
  TextSelectionToolbarAnchors anchors,
  List<ContextMenuButtonItem> items, {
  Key? key,
}) {
  final editActions = <Widget>[];
  final primaryActions = <(SharedAction, SelectionItem)>[];
  final moreItems = <SelectionItem>[];

  /// Null where no icon says what the button does: it is then shown as its words.
  IconData? iconFor(ContextMenuButtonItem item) {
    if (item.type == ContextMenuButtonType.cut) return Symbols.content_cut;
    if (item.type == ContextMenuButtonType.copy) return Symbols.content_copy;
    if (item.type == ContextMenuButtonType.paste) return Symbols.content_paste;
    if (item.type == ContextMenuButtonType.selectAll) return Symbols.select_all;
    final label = item.label ?? '';
    if (label == tr('Ask about this')) return Symbols.auto_awesome;
    if (label == tr('Explain')) return Symbols.lightbulb;
    if (label == tr('Make cards')) return Symbols.style;
    if (label == tr('Link to...')) return Symbols.link;
    if (label == tr('Copy as text') || label == tr('Copy as LaTeX')) return Symbols.content_copy;
    if (label == tr('Simplify')) return Symbols.short_text;
    if (label == tr('Quiz me')) return Symbols.quiz;
    if (label == tr('Hide as a card')) return Symbols.visibility_off;
    if (label == tr('Highlight')) return Symbols.border_color;
    if (label == tr('Underline')) return Symbols.format_underlined;
    if (label == tr('Strikethrough')) return Symbols.format_strikethrough;
    if (label == tr('Calculate')) return Symbols.calculate;
    if (label == tr('Synonyms')) return Symbols.menu_book;
    return null;
  }

  for (final item in items) {
    final label = AdaptiveTextSelectionToolbar.getButtonLabel(context, item);
    final onPressed = item.onPressed;
    if (item.type == ContextMenuButtonType.cut ||
        item.type == ContextMenuButtonType.copy ||
        item.type == ContextMenuButtonType.paste ||
        item.type == ContextMenuButtonType.selectAll) {
      editActions.add(IconButton(
        icon: Icon(iconFor(item)),
        tooltip: label,
        visualDensity: VisualDensity.compact,
        onPressed: onPressed,
      ));
    } else if (item.label == tr('Ask about this')) {
      primaryActions.add((SharedAction.ask, SelectionItem(key: const ValueKey('selection-ask'), icon: const Icon(Symbols.auto_awesome), label: label, onPressed: onPressed)));
    } else if (item.label == tr('Explain')) {
      primaryActions.add((SharedAction.explain, SelectionItem(key: const ValueKey('selection-explain'), icon: const Icon(Symbols.lightbulb), label: label, onPressed: onPressed)));
    } else if (item.label == tr('Make cards')) {
      primaryActions.add((SharedAction.makeCards, SelectionItem(key: const ValueKey('selection-makeCards'), icon: const Icon(Symbols.style), label: label, onPressed: onPressed)));
    } else if (item.label == tr('Link to...')) {
      primaryActions.add((SharedAction.link, SelectionItem(key: const ValueKey('selection-link'), icon: const Icon(Symbols.link), label: label, onPressed: onPressed)));
    } else if (item.label == tr('Copy as text') || item.label == tr('Copy as LaTeX')) {
      primaryActions.add((SharedAction.copy, SelectionItem(key: const ValueKey('selection-copy'), icon: const Icon(Symbols.content_copy), label: label, onPressed: onPressed)));
    } else {
      final icon = iconFor(item);
      moreItems.add(SelectionItem(icon: Icon(icon), label: label, onPressed: onPressed, spelled: icon == null));
    }
  }

  final pill = SelectionPill(
    shared: primaryActions,
    own: editActions,
    more: moreItems,
    moreOpen: primaryActions.isEmpty,
  );

  // (not Flutter's TextSelectionToolbar: it holds its buttons to one row of 44, and would cut off the pill's second row)
  const edge = 8.0, gap = 8.0;
  final inset = Offset(edge, MediaQuery.paddingOf(context).top + edge);
  return Padding(
    key: key,
    padding: EdgeInsets.fromLTRB(inset.dx, inset.dy, edge, edge),
    child: CustomSingleChildLayout(
      delegate: _PillPlace(
        anchorAbove: anchors.primaryAnchor - const Offset(0, gap) - inset,
        anchorBelow: (anchors.secondaryAnchor ?? anchors.primaryAnchor) + const Offset(0, TextSelectionToolbar.kToolbarContentDistanceBelow) - inset,
      ),
      child: pill,
    ),
  );
}

/// Above the selection where the pill fits there with all its rows, else below it, and never past the bottom of the screen.
class _PillPlace extends TextSelectionToolbarLayoutDelegate {
  _PillPlace({required super.anchorAbove, required super.anchorBelow});

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final at = super.getPositionForChild(size, childSize);
    return Offset(at.dx, at.dy.clamp(0.0, math.max(0.0, size.height - childSize.height)));
  }
}

/// The height of a row of the sheet (a finger lands in 44 dp).
const double selectionSheetRowHeight = 44;

/// On a phone the selection's actions are a bottom sheet: what was selected as the header, the shared actions as rows, a rule, and
/// "More for ..." leading to the kind's own actions. [own] are those; [extra] are buttons that are not plain actions (they are shown as
/// they are, below the rows of the own actions).
Future<void> showSelectionSheet(
  BuildContext context, {
  required String title,
  required SelectionReading reading,
  required List<(SharedAction, SelectionItem)> shared,
  required String moreLabel,
  List<SelectionItem> own = const [],
  List<Widget> extra = const [],
  List<SelectionItem> helps = const [],
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) => SelectionSheet(title: title, reading: reading, shared: shared, moreLabel: moreLabel, own: own, extra: extra, helps: helps),
  );
}

class SelectionSheet extends StatefulWidget {
  final String title;
  final SelectionReading reading;
  final List<(SharedAction, SelectionItem)> shared;
  final String moreLabel;
  final List<SelectionItem> own;
  final List<Widget> extra;

  /// Helpers that open the card, first.
  final List<SelectionItem> helps;

  const SelectionSheet({super.key, required this.title, required this.reading, required this.shared, required this.moreLabel, this.own = const [], this.extra = const [], this.helps = const []});

  @override
  State<SelectionSheet> createState() => _SelectionSheetState();
}

class _SelectionSheetState extends State<SelectionSheet> {
  bool _own = false;

  Widget _row(BuildContext context, SelectionItem i, {bool closes = true}) {
    return InkWell(
      key: i.key,
      onTap: i.onPressed == null
          ? null
          : () {
              if (closes) Navigator.pop(context);
              i.onPressed!();
            },
      child: SizedBox(
        height: selectionSheetRowHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(children: [
            IconTheme.merge(data: const IconThemeData(size: 22), child: i.icon),
            const SizedBox(width: 16),
            Expanded(child: Text.verbatim(i.label, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reading = widget.reading.quote;
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          key: const ValueKey('selection-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim(widget.title, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
                if (reading.isNotEmpty) Text.verbatim(reading, key: const ValueKey('selection-sheet-reading'), maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium),
              ]),
            ),
            if (!_own) ...[
              for (final i in widget.helps) _row(context, i),
              for (final (_, i) in widget.shared) _row(context, i),
              if (widget.own.isNotEmpty || widget.extra.isNotEmpty) ...[
                Divider(height: 1, thickness: 1, color: scheme.outlineVariant),
                InkWell(
                  key: const ValueKey('selection-sheet-more'),
                  onTap: () => setState(() => _own = true),
                  child: SizedBox(
                    height: selectionSheetRowHeight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(children: [
                        Expanded(child: Text.verbatim(widget.moreLabel)),
                        const Icon(Symbols.chevron_right),
                      ]),
                    ),
                  ),
                ),
              ],
            ] else ...[
              InkWell(
                key: const ValueKey('selection-sheet-back'),
                onTap: () => setState(() => _own = false),
                child: SizedBox(
                  height: selectionSheetRowHeight,
                  child: Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Row(children: [const Icon(Symbols.chevron_left), const SizedBox(width: 16), Text.verbatim(widget.title)])),
                ),
              ),
              Divider(height: 1, thickness: 1, color: scheme.outlineVariant),
              for (final i in widget.own) _row(context, i),
              if (widget.extra.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), child: Wrap(children: widget.extra)),
            ],
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
