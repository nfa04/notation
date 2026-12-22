import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/dates.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'margin_marks.dart';

/// One stretch of text the assistant made, as the margin shows it.
class AiSpan {
  /// Names the stretch among those of the note.
  final String key;
  final int page;

  /// Where it is: at a block of the written document, or at a text box ([block] and [bounds]).
  final DocBlock? doc;
  final String? block;
  final Rect? bounds;

  /// When it was made (null: the record is not here, as with text that came from another device in a live session).
  final DateTime? at;

  /// A passage it was made from has changed; it can be made again.
  final bool outOfDate;

  /// The person changed its words; more than half of them ([mostly]).
  final bool edited, mostly;

  /// What it was made from: the number the text cites, what it is called, and going there (null: it cannot be gone to).
  final List<({int n, String name, VoidCallback? open})> sources;

  /// Null: it cannot be made again here (no assistant, nothing to make it from, or the note is only read).
  final VoidCallback? makeAgain;

  /// Takes the mark away: the text is the person's from now on. Null while the note is only read.
  final VoidCallback? makeMine;

  const AiSpan({required this.key, this.page = 0, this.doc, this.block, this.bounds, this.at, this.outOfDate = false, this.edited = false, this.mostly = false, this.sources = const [], this.makeAgain, this.makeMine});
}

/// The *AI* marks: beside text the assistant put into the note. The popover names what it was made from, says when that has changed
/// (and makes it again), and lets the person take the text for their own.
class AiMarks extends MarginProvider {
  final List<AiSpan> Function() spans;

  AiMarks(this.spans);

  @override
  String get kind => 'ai';

  @override
  List<MarginMark> marks() => [
        for (final s in spans())
          MarginMark(
            kind: kind,
            id: 'ai:${s.key}',
            page: s.page,
            docBlock: s.doc,
            block: s.block,
            bounds: s.bounds,
            glyph: 'AI',
            tone: s.outOfDate ? MarkTone.warn : MarkTone.quiet,
            dot: s.mostly,
            // (shown by the quiet margin too: where a text came from is what the person asked not to lose sight of)
            attention: true,
            label: s.outOfDate ? tr('Made with the assistant, out of date') : tr('Made with the assistant'),
            body: (context, close) => _body(context, close, s),
          ),
      ];

  Widget _body(BuildContext context, VoidCallback close, AiSpan s) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    Widget action(String key, IconData icon, String label, VoidCallback run) => TextButton.icon(
          key: ValueKey(key),
          style: TextButton.styleFrom(minimumSize: const Size(44, 44), alignment: AlignmentDirectional.centerStart),
          icon: Icon(icon, size: 18),
          label: Text(label),
          onPressed: () {
            close();
            run();
          },
        );
    return Column(key: const ValueKey('margin-ai'), mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.fromLTRB(8, 4, 8, 4), child: Text(tr('Made with the assistant'), style: theme.textTheme.titleSmall)),
      if (s.at case final at?) Padding(padding: const EdgeInsets.fromLTRB(8, 0, 8, 4), child: Text.verbatim(formatDate(at), style: muted)),
      if (s.sources.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(8, 8, 8, 0), child: Text(tr('Sources'), style: muted)),
      for (final source in s.sources)
        TextButton(
          key: ValueKey('margin-ai-source-${source.n}'),
          style: TextButton.styleFrom(alignment: AlignmentDirectional.centerStart, minimumSize: const Size(44, 44)),
          onPressed: source.open == null
              ? null
              : () {
                  close();
                  source.open!();
                },
          child: Text.verbatim('[${source.n}] ${source.name}', maxLines: 2, overflow: TextOverflow.ellipsis),
        ),
      if (s.outOfDate) Padding(key: const ValueKey('margin-ai-stale'), padding: const EdgeInsets.fromLTRB(8, 8, 8, 0), child: Text(tr('Out of date: what it was made from has changed.'), style: theme.textTheme.bodyMedium)),
      if (s.outOfDate && s.makeAgain != null) action('margin-ai-again', Symbols.refresh, tr('Make again'), s.makeAgain!),
      if (s.mostly) Padding(key: const ValueKey('margin-ai-mostly'), padding: const EdgeInsets.fromLTRB(8, 8, 8, 0), child: Text(tr('You have changed most of this text. Make it yours?'), style: theme.textTheme.bodyMedium)),
      if (s.makeMine != null) action('margin-ai-mine', Symbols.done, tr('Make it mine'), s.makeMine!),
    ]);
  }
}
