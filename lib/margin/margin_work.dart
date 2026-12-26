import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/work_check.dart';
import '../l10n/language.dart' show tr;
import '../l10n/text.dart';
import '../screens/assistant_panel.dart' show ChatText;
import 'margin_marks.dart';
import 'margin_overlay.dart' show marginWarn;

/// The icon and colour of a verdict.
(IconData, Color) workIcon(BuildContext context, WorkVerdict v) {
  final scheme = Theme.of(context).colorScheme;
  final dark = scheme.brightness == Brightness.dark;
  return switch (v) {
    WorkVerdict.right => (Symbols.check_circle, dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32)),
    WorkVerdict.wrong => (Symbols.cancel, scheme.error),
    WorkVerdict.carried => (Symbols.arrow_upward, marginWarn),
    WorkVerdict.unsure => (Symbols.help, scheme.onSurfaceVariant),
  };
}

/// Why a mark cannot be taken for certain, or can: who judged it.
String workFoundBy(WorkSource source) => source == WorkSource.checker ? tr('Found by the maths checker') : tr('Judged by the AI from a picture of your writing, so it can be wrong.');

/// "Check my work": the number and a sign beside each line that was checked. The marks are kept only while the note is open, are never
/// part of the note or an export, and each goes when its line (or a line it rests on) changes.
class WorkMarks implements MarginProvider {
  /// The lines of a page as they are now: the key of each to where it is.
  final Map<String, Rect> Function(int page) lines;

  /// "Ask the tutor" about a line of [page]; null: not offered.
  final void Function(String question, int page)? onAskTutor;

  /// The marks were cleared or set.
  final VoidCallback changed;

  WorkMarks({required this.lines, required this.changed, this.onAskTutor});

  final _results = <int, List<WorkLine>>{};

  bool get hasMarks => _results.isNotEmpty;

  /// Puts the marks of [result] for [page] in place of those there were.
  void show(int page, WorkResult result) {
    final judged = result.judged.toList();
    if (judged.isEmpty) {
      _results.remove(page);
    } else {
      _results[page] = judged;
    }
    changed();
  }

  void clear() {
    _results.clear();
    changed();
  }

  /// The lines of [page] whose marks still hold, where they are now.
  List<(WorkLine, Rect)> shown(int page) {
    final of = _results[page];
    if (of == null) return const [];
    final now = lines(page);
    return [
      for (final l in of)
        if (now[l.block] case final at? when l.depends.every(now.containsKey)) (l, at),
    ];
  }

  @override
  String get kind => 'work';

  @override
  bool get hasLens => false;

  @override
  List<LensItem> lens() => const [];

  @override
  List<MarginMark> marks() => [
        for (final page in _results.keys)
          for (final (l, at) in shown(page))
            MarginMark(
              kind: kind,
              id: 'work:$page:${l.block}',
              page: page,
              block: l.block,
              bounds: at,
              // (the number needs the room of a mark with a count: see the margin's width of a mark)
              icon: switch (l.verdict) {
                WorkVerdict.right => Symbols.check_circle,
                WorkVerdict.wrong => Symbols.cancel,
                WorkVerdict.carried => Symbols.arrow_upward,
                WorkVerdict.unsure => Symbols.help,
              },
              count: l.number,
              tone: l.verdict == WorkVerdict.wrong || l.verdict == WorkVerdict.carried ? MarkTone.warn : MarkTone.quiet,
              custom: _WorkSign(l),
              label: tr('Line {n}: {what}', {'n': l.number, 'what': l.short}),
              attention: l.verdict != WorkVerdict.right,
              body: (context, close) => _WorkPopover(
                line: l,
                ask: onAskTutor == null
                    ? null
                    : () {
                        close();
                        onAskTutor!(_question(l), page);
                      },
                clear: () {
                  close();
                  clear();
                },
              ),
            ),
      ];

  static String _question(WorkLine l) => switch (l.verdict) {
        WorkVerdict.wrong => tr('Why is line {n} of my work wrong?', {'n': l.number}),
        WorkVerdict.right => tr('Explain line {n} of my work.', {'n': l.number}),
        _ => tr('Is line {n} of my work right?', {'n': l.number}),
      } +
      (l.read.isEmpty ? '' : '\n\$${l.read}\$') +
      (l.reason.isEmpty ? '' : '\n${l.reason}');
}

class _WorkSign extends StatelessWidget {
  final WorkLine line;
  const _WorkSign(this.line);

  @override
  Widget build(BuildContext context) {
    final (icon, color) = workIcon(context, line.verdict);
    return FittedBox(
      key: ValueKey('work-mark-${line.number}-${line.verdict.name}'),
      fit: BoxFit.scaleDown,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 16, weight: 300, color: color),
        const SizedBox(width: 2),
        Text('${line.number}', style: Theme.of(context).textTheme.labelSmall!.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]),
    );
  }
}

/// Text that may hold maths between dollar signs.
Widget _words(BuildContext context, String text, TextStyle? style) =>
    text.contains(r'$') ? ChatText(text, color: style?.color ?? Theme.of(context).colorScheme.onSurface, fontSize: style?.fontSize ?? 14) : Text.verbatim(text, style: style);

class _WorkPopover extends StatefulWidget {
  final WorkLine line;
  final VoidCallback? ask;
  final VoidCallback clear;

  const _WorkPopover({required this.line, required this.ask, required this.clear});

  @override
  State<_WorkPopover> createState() => _WorkPopoverState();
}

class _WorkPopoverState extends State<_WorkPopover> {
  bool _hint = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = widget.line;
    final muted = theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Column(
      key: const ValueKey('work-popover'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.title, style: theme.textTheme.titleSmall),
        if (l.reason.isNotEmpty) ...[const SizedBox(height: 4), _words(context, l.reason, theme.textTheme.bodyMedium)],
        if (_hint && l.hint != null) ...[const SizedBox(height: 8), _words(context, l.hint!, theme.textTheme.bodyMedium)],
        const SizedBox(height: 4),
        Text(workFoundBy(l.source), style: muted),
        const Divider(height: 16),
        Wrap(spacing: 4, children: [
          if (l.hint != null && !_hint)
            TextButton.icon(key: const ValueKey('work-hint'), icon: const Icon(Symbols.lightbulb, size: 18), label: Text(tr('Hint')), onPressed: () => setState(() => _hint = true)),
          if (widget.ask != null) TextButton.icon(key: const ValueKey('work-ask'), icon: const Icon(Symbols.forum, size: 18), label: Text(tr('Ask the tutor')), onPressed: widget.ask),
          TextButton.icon(key: const ValueKey('work-clear'), icon: const Icon(Symbols.ink_eraser, size: 18), label: Text(tr('Clear marks')), onPressed: widget.clear),
        ]),
      ],
    );
  }
}

/// The result of a check as a list for the conversation: a row for each line that was judged.
class WorkResultList extends StatelessWidget {
  final WorkResult result;
  final void Function(WorkLine line)? onTapLine;

  /// Whether the sentence that sums it up is shown above the rows.
  final bool showSummary;

  const WorkResultList(this.result, {super.key, this.onTapLine, this.showSummary = true});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final hairline = BorderSide(color: theme.colorScheme.outlineVariant);
    final lines = result.judged.toList();
    final sources = {for (final l in lines) l.source};
    return Column(
      key: const ValueKey('work-result'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showSummary && (result.summary?.isNotEmpty ?? false)) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text.verbatim(result.summary!, style: theme.textTheme.bodyMedium)),
        if (lines.isNotEmpty) DecoratedBox(decoration: BoxDecoration(border: Border(top: hairline)), child: const SizedBox(height: 0, width: double.infinity)),
        for (final l in lines)
          InkWell(
            key: ValueKey('work-row-${l.number}'),
            onTap: onTapLine == null ? null : () => onTapLine!(l),
            child: Container(
              constraints: const BoxConstraints(minHeight: 40),
              decoration: BoxDecoration(border: Border(bottom: hairline)),
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                Icon(workIcon(context, l.verdict).$1, size: 18, weight: 300, color: workIcon(context, l.verdict).$2),
                const SizedBox(width: 10),
                Text(tr('Line {n}', {'n': l.number}), style: muted),
                const SizedBox(width: 10),
                Expanded(child: _words(context, l.short, theme.textTheme.bodySmall)),
                const SizedBox(width: 8),
                Text(l.source == WorkSource.ai ? tr('AI') : tr('Checker'), style: muted),
              ]),
            ),
          ),
        if (lines.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                [
                  if (sources.contains(WorkSource.checker)) tr('Checker: worked out by the app.'),
                  if (sources.contains(WorkSource.ai)) tr('AI: judged from a picture of your writing, so it can be wrong.'),
                ].join(' '),
                style: muted),
          ),
      ],
    );
  }
}
