import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../graph/echoes.dart';
import '../l10n/language.dart' show tr, trCount;
import '../review/mastery.dart';
import 'margin_marks.dart';

/// The mark of "Same in other notes" (the echoes): one mark on the page that is at the top of the screen, with the notes in its popover.
/// What it names and when is the business of the editor's look for echoes (`EchoPrefs`); this only shows it.
class EchoMarks implements MarginProvider {
  /// The notes named now, their titles, and whether the person hid them for now.
  final List<Echo> Function() echoes;
  final Map<String, String> Function() titles;
  final bool Function() hidden;

  /// The page at the top of the screen: the mark is on it.
  final int Function() page;

  /// Opens the note of [e] (at its page when it has one).
  final void Function(Echo e) open;

  /// The more of a note named (opened beside, linked here, called not related): [at] is where to put the menu.
  final void Function(Echo e, Offset at) more;

  /// Hides the mark until the note is opened again.
  final VoidCallback hide;

  EchoMarks({required this.echoes, required this.titles, required this.hidden, required this.page, required this.open, required this.more, required this.hide});

  @override
  String get kind => 'echo';

  @override
  bool get hasLens => false;

  @override
  List<LensItem> lens() => const [];

  @override
  List<MarginMark> marks() {
    final list = echoes();
    if (list.isEmpty || hidden()) return const [];
    final names = titles();
    return [
      MarginMark(
        kind: kind,
        id: 'echo:page',
        page: page(),
        icon: Symbols.hub,
        count: list.length,
        label: trCount(list.length, 'Also in 1 other note', 'Also in {n} other notes'),
        body: (context, close) {
          final theme = Theme.of(context);
          final scheme = theme.colorScheme;
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Also in'), style: theme.textTheme.bodySmall!.copyWith(color: scheme.onSurfaceVariant)),
            for (final e in list)
              Builder(
                builder: (row) => Row(key: ValueKey('echo-${e.noteId}'), children: [
                  Expanded(
                    child: Tooltip(
                      message: [
                        if ((e.snippet ?? '').isNotEmpty) '“${e.snippet}”',
                        e.terms.isEmpty ? tr('Says something similar') : tr('Both have: {terms}', {'terms': e.terms.join(', ')}),
                      ].join('\n'),
                      child: InkWell(
                        onTap: () {
                          close();
                          open(e);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text((names[e.noteId] ?? '').isEmpty ? tr('Untitled') : names[e.noteId]!, style: theme.textTheme.bodyMedium!.copyWith(color: scheme.primary)),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    key: ValueKey('echo-more-${e.noteId}'),
                    tooltip: tr('Hold for more'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    icon: const Icon(Symbols.more_horiz),
                    onPressed: () {
                      final box = row.findRenderObject() as RenderBox;
                      final at = box.localToGlobal(Offset(box.size.width, box.size.height));
                      close();
                      more(e, at);
                    },
                  ),
                ]),
              ),
            const SizedBox(height: 4),
            Divider(height: 1, color: scheme.outlineVariant),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('echoes-close'),
                style: TextButton.styleFrom(minimumSize: const Size(0, 32), padding: const EdgeInsets.symmetric(horizontal: 4)),
                onPressed: () {
                  close();
                  hide();
                },
                child: Text(tr('Hide'), style: theme.textTheme.bodyMedium),
              ),
            ),
          ]);
        },
      ),
    ];
  }
}

/// The mark of recall: a dot in three shades for how well a page is remembered (from the cards and quiz answers that are about it:
/// see [MasteryIndex]), with "Practise this" in its popover. A page nothing was ever tried on has none.
class RecallMarks implements MarginProvider, BandProvider {
  final String noteId;
  final int Function() pageCount;
  final MasteryIndex? Function() index;
  final DateTime Function() now;

  /// Goes through the cards that are due on page [page]; null when there are no cards to practise.
  final void Function(int page)? practise;

  static int _level(double r) => r < weakRecall ? 0 : (r < 0.85 ? 1 : 2);

  static String _name(int level) => switch (level) { 0 => tr('Recall: weak'), 1 => tr('Recall: fair'), _ => tr('Recall: strong') };

  @override
  List<PageBand> bands() {
    final idx = index();
    if (idx == null || !idx.hasEvidence(noteId)) return const [];
    final out = <PageBand>[];
    final when = now();
    for (var p = 0; p < pageCount(); p++) {
      final r = idx.weakestAt([Place(noteId, p)], when);
      if (r == null) continue;
      out.add(PageBand(page: p, level: _level(r), label: tr('Page {n}, weakest spot: {percent} % · {recall}', {'n': p + 1, 'percent': (r * 100).round(), 'recall': _name(_level(r))})));
    }
    return out;
  }

  RecallMarks({required this.noteId, required this.pageCount, required this.index, required this.practise, DateTime Function()? now}) : now = now ?? DateTime.now;

  @override
  String get kind => 'recall';

  @override
  bool get hasLens => false;

  @override
  List<LensItem> lens() => const [];

  @override
  List<MarginMark> marks() {
    final idx = index();
    if (idx == null || !idx.hasEvidence(noteId)) return const [];
    final out = <MarginMark>[];
    final when = now();
    for (var p = 0; p < pageCount(); p++) {
      final m = idx.recallAt([Place(noteId, p)], when);
      final r = m.recall;
      if (r == null) continue;
      final level = _level(r);
      final label = _name(level);
      out.add(MarginMark(
        kind: kind,
        id: 'recall:$p',
        page: p,
        label: label,
        tone: level == 0 ? MarkTone.warn : MarkTone.quiet,
        attention: level == 0,
        custom: _RecallDot(level),
        body: (context, close) {
          final theme = Theme.of(context);
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('How well you remember this page'), style: theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 6),
            Text('${(r * 100).round()} %  ·  $label', style: theme.textTheme.bodyLarge),
            if (m.due > 0) ...[
              const SizedBox(height: 4),
              Text(trCount(m.due, '1 card is due', '{n} cards are due'), style: theme.textTheme.bodyMedium),
            ],
            if (practise != null) ...[
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  key: const ValueKey('margin-practise'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 32), padding: const EdgeInsets.symmetric(horizontal: 16)),
                  onPressed: () {
                    close();
                    practise!(p);
                  },
                  child: Text(tr('Practise this')),
                ),
              ),
            ],
          ]);
        },
      ));
    }
    return out;
  }
}

/// The dot: told apart by its shape as well as by its colour (weak: a ring, fair: half filled, strong: filled).
class _RecallDot extends StatelessWidget {
  final int level;
  const _RecallDot(this.level);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (level) { 0 => const Color(0xFFC45A00), 1 => scheme.onSurfaceVariant, _ => scheme.onSurface };
    return CustomPaint(key: ValueKey('recall-dot-$level'), size: const Size(10, 10), painter: _RecallDotPainter(level, color));
  }
}

class _RecallDotPainter extends CustomPainter {
  final int level;
  final Color color;
  const _RecallDotPainter(this.level, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    if (level == 2) {
      canvas.drawOval(box, Paint()..color = color);
      return;
    }
    canvas.drawOval(box.deflate(1), Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 2);
    if (level == 1) canvas.drawArc(box, math.pi / 2, math.pi, true, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_RecallDotPainter old) => old.level != level || old.color != color;
}
