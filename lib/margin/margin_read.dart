import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../ink/ink_clusters.dart';
import '../l10n/language.dart' show tr, trCount;
import 'margin_marks.dart';
import 'margin_overlay.dart' show marginWarn;

/// What the reader made of one block of handwriting, as the providers get it.
typedef BlockReading = ({InkCluster block, String? text, String? latex});

/// The mark of the reading of handwriting: shown beside a block the reader was unsure of some words in, or could not read at all. Its
/// popover shows what was read with the unsure words underlined, lets the person say which word is the right one (or type the text) and
/// writes that as a correction of the reading, the same as the correction in the lasso menu.
class ReadMarks implements MarginProvider {
  /// The blocks of handwriting with what was read of each.
  final List<BlockReading> Function() readings;

  /// The words of block [key] the reader was unsure of.
  final Set<String> Function(String key) unsureOf;

  /// Whether the reader tried block [key] and could make nothing of it.
  final bool Function(String key) couldNotRead;

  /// Other words that [word] may be (the dictionary's near words); empty when there are none to offer.
  final List<String> Function(String word) alternatives;

  /// The person says what block [key] says: [text] is its reading from now on (the correction of the reading).
  final void Function(String key, String text) correct;

  /// Asks what block [key] says in a field (the dialog of the correction).
  final Future<void> Function(String key) edit;

  /// "Show as text": null while nothing offers it (it is not shown).
  final void Function(String key, String text)? showAsText;

  /// "Ask about this": null when there is no assistant (it is not shown).
  final void Function(String key, String text)? ask;

  ReadMarks({required this.readings, required this.unsureOf, required this.couldNotRead, required this.alternatives, required this.correct, required this.edit, this.showAsText, this.ask});

  @override
  String get kind => 'read';

  @override
  bool get hasLens => readings().any((r) => (r.text ?? '').trim().isNotEmpty);

  @override
  List<LensItem> lens() => [
        for (final r in readings())
          if ((r.text ?? '').trim().isNotEmpty && !_isFormula(r)) LensItem(page: r.block.page, bounds: r.block.bounds, text: r.text!.trim(), unsure: _inText(r.text!, unsureOf(r.block.key))),
      ];

  /// The unsure words that are words of [text] (what the reader was unsure of may be a word it then changed).
  static Set<String> _inText(String text, Set<String> unsure) {
    if (unsure.isEmpty) return unsure;
    final words = {for (final m in _word.allMatches(text)) m.group(0)!};
    return unsure.intersection(words);
  }

  static bool _isFormula(BlockReading r) => (r.text ?? '').trim().isEmpty && r.latex != null;

  @override
  List<MarginMark> marks() {
    final out = <MarginMark>[];
    for (final r in readings()) {
      final key = r.block.key;
      final text = r.text?.trim();
      final unsure = text == null ? const <String>{} : _inText(text, unsureOf(key));
      final unread = text == null && r.latex == null && couldNotRead(key);
      if (unsure.isEmpty && !unread) continue;
      final n = unsure.length;
      out.add(MarginMark(
        kind: kind,
        id: 'read:$key',
        page: r.block.page,
        block: key,
        bounds: r.block.bounds,
        glyph: 'Aa',
        tone: unread ? MarkTone.warn : MarkTone.active,
        dot: !unread,
        label: unread ? tr('Not read yet') : trCount(n, 'Reading: one word unsure', 'Reading: {n} words unsure'),
        attention: true,
        body: (context, close) => ReadPopoverBody(
          reading: text,
          unsure: unsure,
          alternatives: alternatives,
          onPick: (fixed) {
            close();
            correct(key, fixed);
          },
          onEdit: () {
            close();
            edit(key);
          },
          onShowAsText: showAsText == null || text == null ? null : () {
            close();
            showAsText!(key, text);
          },
          onAsk: ask == null || text == null ? null : () {
            close();
            ask!(key, text);
          },
        ),
      ));
    }
    return out;
  }
}

final _word = RegExp(r"[\p{L}\p{N}][\p{L}\p{N}'’-]*", unicode: true);

/// [text] with every whole word that is in [to] put as what it says there.
String replaceWords(String text, Map<String, String> to) => text.replaceAllMapped(_word, (m) => to[m.group(0)] ?? m.group(0)!);

/// The popover of a reading: what the machine read, which word is unsure and the way to correct it. With several unsure words each has to
/// be decided before the reading is written: a corrected reading counts as right in all its words.
class ReadPopoverBody extends StatefulWidget {
  /// The reading; null when the block was not read.
  final String? reading;
  final Set<String> unsure;
  final List<String> Function(String word) alternatives;

  /// The text with a word chosen (or as it is read: the person agrees with it).
  final void Function(String text) onPick;
  final VoidCallback onEdit;
  final VoidCallback? onShowAsText;
  final VoidCallback? onAsk;

  const ReadPopoverBody({super.key, required this.reading, required this.unsure, required this.alternatives, required this.onPick, required this.onEdit, this.onShowAsText, this.onAsk});

  @override
  State<ReadPopoverBody> createState() => _ReadPopoverBodyState();
}

class _ReadPopoverBodyState extends State<ReadPopoverBody> {
  /// What each unsure word that was decided is to be.
  final _decided = <String, String>{};

  @override
  void didUpdateWidget(ReadPopoverBody old) {
    super.didUpdateWidget(old);
    if (old.reading != widget.reading) _decided.clear();
  }

  void _decide(List<String> words, String word, String as) {
    setState(() => _decided[word] = as);
    if (words.every(_decided.containsKey)) widget.onPick(replaceWords(widget.reading!, _decided));
  }

  @override
  Widget build(BuildContext context) {
    final ReadPopoverBody(:unsure, :alternatives, :onEdit, :onShowAsText, :onAsk) = widget;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodySmall!.copyWith(color: scheme.onSurfaceVariant);
    final text = widget.reading;
    final words = <String>{for (final m in _word.allMatches(text ?? '')) if (unsure.contains(m.group(0))) m.group(0)!}.toList();
    Widget button(String label, {required bool chosen, required VoidCallback onTap, Key? key}) => OutlinedButton(
          key: key,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            side: BorderSide(color: chosen ? scheme.primary : scheme.outlineVariant),
            foregroundColor: chosen ? scheme.primary : scheme.onSurface,
          ),
          onPressed: onTap,
          child: Text(label, style: theme.textTheme.labelLarge),
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (text == null) ...[
          Text(tr('Not read yet'), style: muted),
          const SizedBox(height: 10),
          Text(tr('The reader could not make anything of this writing. Type what it says.'), style: theme.textTheme.bodyMedium),
        ] else ...[
          Text(tr('What the machine read'), style: muted),
          const SizedBox(height: 10),
          Text.rich(
            key: const ValueKey('margin-read-text'),
            _underlined(text, unsure, theme.textTheme.bodyLarge!, scheme.onSurface),
          ),
          if (words.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(trCount(words.length, 'One word is unsure. Which is it?', '{n} words are unsure. Which are they?'), style: muted),
            for (final w in words) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                // (what was read, as it is: the person says it is right)
                button(w, chosen: (_decided[w] ?? w) == w, key: ValueKey('margin-keep-$w'), onTap: () => _decide(words, w, w)),
                for (final a in alternatives(w).where((a) => a != w).take(3)) button(a, chosen: _decided[w] == a, key: ValueKey('margin-alt-$a'), onTap: () => _decide(words, w, a)),
                if (_decided.containsKey(w)) Icon(Symbols.check, key: ValueKey('margin-decided-$w'), size: 18, color: scheme.primary),
              ]),
            ],
          ],
        ],
        const SizedBox(height: 10),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('margin-edit'),
            style: TextButton.styleFrom(minimumSize: const Size(0, 32), padding: const EdgeInsets.symmetric(horizontal: 12)),
            onPressed: onEdit,
            child: Text(tr('Edit...'), style: theme.textTheme.bodyMedium),
          ),
        ),
        if (onShowAsText != null || onAsk != null) ...[
          const SizedBox(height: 4),
          Divider(height: 1, color: scheme.outlineVariant),
          const SizedBox(height: 10),
          Wrap(spacing: 16, children: [
            if (onShowAsText != null) _Link(key: const ValueKey('margin-show-as-text'), label: tr('Show as text'), onTap: onShowAsText),
            if (onAsk != null) _Link(key: const ValueKey('margin-ask'), label: tr('Ask about this'), onTap: onAsk),
          ]),
        ],
      ],
    );
  }

  static TextSpan _underlined(String text, Set<String> unsure, TextStyle base, Color strong) {
    if (unsure.isEmpty) return TextSpan(text: text, style: base);
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _word.allMatches(text)) {
      if (!unsure.contains(m.group(0))) continue;
      if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
      spans.add(TextSpan(text: m.group(0), style: TextStyle(decoration: TextDecoration.underline, decorationStyle: TextDecorationStyle.dotted, decorationColor: marginWarn, decorationThickness: 2)));
      at = m.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return TextSpan(style: base, children: spans);
  }
}

class _Link extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _Link({super.key, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(onTap: onTap, child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(label, style: theme.textTheme.bodyMedium!.copyWith(color: theme.colorScheme.primary))));
  }
}

/// The icon of a kind (for the settings and the menu).
IconData marginKindIcon(String kind) => switch (kind) { 'changed' => Symbols.edit_note, 'echo' => Symbols.hub, 'recall' => Symbols.psychology, 'question' => Symbols.question_mark, _ => Symbols.text_fields };
