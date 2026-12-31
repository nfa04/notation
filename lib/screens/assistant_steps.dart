import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/assistant_chat.dart';
import '../ai/line_diff.dart';
import '../ai/note_agent.dart';
import '../extensions/extension_manifest.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'web_view.dart';

/// What the assistant does on the way to an answer: a line for each thing (the one running with a spinner), a card for what it asks
/// leave for. Once the answer is there, what only read or was only said folds into one line; what changed something, did not work out,
/// was refused or waits for leave is always shown.
class AssistantSteps extends StatelessWidget {
  final AssistantChat chat;
  final ChatMessage message;

  /// Where the message is in the conversation (for the keys).
  final int index;

  /// Whether the answer is there.
  final bool done;

  /// Whether the folded lines are opened, and the tap that opens or closes them.
  final bool open;
  final VoidCallback onToggle;

  /// Opens a note a step made; null: not offered.
  final void Function(String noteId)? onOpenNote;

  const AssistantSteps({super.key, required this.chat, required this.message, required this.index, required this.done, required this.open, required this.onToggle, this.onOpenNote});

  static bool _folds(AgentStep s) => s.reads && s.state == AgentStepState.done;

  /// Whether [s] changed the open note: it is shown as a row under the answer ([ChangeRows]), not as a line here.
  static bool changedNote(AgentStep s) => s.state == AgentStepState.done && (s.tool?.changesNote ?? false) && s.change != null;

  /// Whether [s] waits for leave on the same card as the step before it.
  bool _withBefore(int j) => j > 0 && message.steps[j].together != null && message.steps[j - 1].state == AgentStepState.asking && identical(message.steps[j - 1].together, message.steps[j].together);

  @override
  Widget build(BuildContext context) {
    final steps = message.steps;
    final searches = message.webSearches;
    final folding = done && (steps.any(_folds) || searches.isNotEmpty);
    // (the searches and pages of the web have lines of their own)
    bool web(AgentStep s) => searches.isNotEmpty && s.state == AgentStepState.done && (s.tool?.name.startsWith('web.') ?? false);
    final looked = folding ? steps.where((s) => _folds(s) && !s.isNote && !web(s)).length : 0;
    // (the card with the words and the list of what is read say what a search is doing: no line says it runs while it may not)
    bool shownElsewhere(AgentStep s) => s.state == AgentStepState.running && (s.tool?.name.startsWith('web.') ?? false) && (chat.webAsk != null || chat.webProgress != null);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (folding) _fold(context, looked),
      if (folding && open)
        for (final (n, words) in searches.indexed)
          Padding(
            key: ValueKey('web-words-$index-$n'),
            padding: const EdgeInsetsDirectional.only(start: 22, bottom: 6),
            child: SelectableText('“$words”', style: Theme.of(context).textTheme.bodyMedium),
          ),
      for (var j = 0; j < steps.length; j++)
        if ((!folding || open || !_folds(steps[j])) && !changedNote(steps[j]) && !web(steps[j]) && !shownElsewhere(steps[j]))
          if (steps[j].state != AgentStepState.asking)
            _line(context, steps[j], j)
          else if (!_withBefore(j))
            if (j + 1 < steps.length && _withBefore(j + 1))
              _AskCard(steps: this, first: j)
            else
              _card(context, steps[j], j),
    ]);
  }

  /// The one line what only read folds into.
  Widget _fold(BuildContext context, int looked) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      expanded: open,
      child: InkWell(
        key: ValueKey('agent-fold-$index'),
        onTap: onToggle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(open ? Symbols.expand_more : Symbols.chevron_right, size: 16, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Flexible(
              child: Text.verbatim(
                [
                  if (message.webSearches.isNotEmpty) webFoldLine(message.webSearches.length, message.web, message.webBy),
                  if (looked > 0) trCount(looked, 'Looked at 1 thing', 'Looked at {n} things') else if (message.webSearches.isEmpty) tr('What it said on the way'),
                ].join(' · '),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  /// One thing the assistant did or is doing; the words it wrote between its calls are a plain line.
  Widget _line(BuildContext context, AgentStep step, int j) {
    final scheme = Theme.of(context).colorScheme;
    final key = ValueKey('agent-step-$index-$j');
    if (step.isNote) {
      return Padding(
        key: key,
        padding: const EdgeInsets.only(bottom: 6),
        child: Text.verbatim(step.action.summary, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
      );
    }
    final (icon, color) = _sign(scheme, step.state);
    final detail = step.state == AgentStepState.refused ? null : step.action.detail;
    final preview = step.preview;
    return Padding(
      key: key,
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            // (nothing runs any more once the answer is there)
            child: step.state == AgentStepState.running && !done
                ? const SizedBox(width: 16, height: 16, child: Padding(padding: EdgeInsets.all(2), child: CircularProgressIndicator.adaptive(strokeWidth: 2)))
                : Icon(icon, size: 16, color: color),
          ),
          const SizedBox(width: 6),
          Expanded(child: Text.verbatim(step.action.summary, style: Theme.of(context).textTheme.bodyMedium)),
        ]),
        if (step.madeNote != null && step.state == AgentStepState.done) _made(context, step, '$index-$j'),
        if (detail != null || (preview != null && preview.lines.isNotEmpty) || step.result.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 22),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (detail != null) _detail(context, detail),
              if (preview != null && preview.lines.isNotEmpty) _diff(context, preview, '$index-$j'),
              if (step.result.isNotEmpty) _result(context, step.result),
            ]),
          ),
      ]),
    );
  }

  /// Under the line of a note that was made: open it, or put it in the trash again.
  Widget _made(BuildContext context, AgentStep step, String key) {
    const compact = ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(40, 40)), padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)));
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 14),
      child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
        if (step.undone)
          Padding(padding: const EdgeInsets.all(8), child: Text.verbatim(tr('Undone: the note is in the trash.'), style: muted))
        else ...[
          if (onOpenNote != null) TextButton(key: ValueKey('agent-open-$key'), style: compact, onPressed: () => onOpenNote!(step.madeNote!), child: const Text('Open')),
          TextButton(key: ValueKey('agent-undo-$key'), style: compact, onPressed: () => chat.undoMade(step), child: const Text('Undo')),
          if (step.undoRefused.isNotEmpty) Text.verbatim(step.undoRefused, style: muted),
        ],
      ]),
    );
  }

  static (IconData, Color) _sign(ColorScheme scheme, AgentStepState state) => switch (state) {
        AgentStepState.asking => (Symbols.help_outline, scheme.primary),
        AgentStepState.running => (Symbols.more_horiz, scheme.onSurfaceVariant),
        AgentStepState.done => (Symbols.check_circle_outline, scheme.primary),
        AgentStepState.refused => (Symbols.block, scheme.onSurfaceVariant),
        AgentStepState.failed => (Symbols.error_outline, scheme.error),
      };

  Widget _detail(BuildContext context, String detail) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 140),
          child: SingleChildScrollView(child: SelectableText(detail, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant))),
        ),
      );

  Widget _result(BuildContext context, String result) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text.verbatim(result, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
      );

  /// The lines a change would make different: what goes, what comes, a little of what is around them.
  Widget _diff(BuildContext context, AgentPreview preview, String key) {
    final scheme = Theme.of(context).colorScheme;
    final mono = (Theme.of(context).textTheme.bodySmall ?? const TextStyle()).copyWith(fontFamily: 'monospace');
    Widget line(DiffLine l) {
      final (mark, background, color) = switch (l.kind) {
        DiffKind.added => ('+', scheme.primary.withValues(alpha: 0.16), scheme.onSurface),
        DiffKind.removed => ('-', scheme.error.withValues(alpha: 0.16), scheme.onSurface),
        DiffKind.same => (' ', null, scheme.onSurfaceVariant),
        DiffKind.gap => (' ', null, scheme.onSurfaceVariant),
      };
      return Container(
        color: background,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Text.verbatim(
          l.kind == DiffKind.gap ? '  ... ${tr('{n} more lines', {'n': l.text})}' : '$mark ${l.text.isEmpty ? ' ' : l.text}',
          style: mono.copyWith(color: color),
        ),
      );
    }

    return Padding(
      key: ValueKey('agent-diff-$key'),
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        decoration: BoxDecoration(color: scheme.surfaceContainerHighest.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(4)),
        constraints: const BoxConstraints(maxHeight: 180),
        child: SingleChildScrollView(child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final l in preview.lines) line(l)]))),
      ),
    );
  }

  /// What waits for leave, with the buttons that give it.
  Widget _card(BuildContext context, AgentStep step, int j) {
    final (icon, color) = _sign(Theme.of(context).colorScheme, step.state);
    final detail = step.action.detail;
    return _frame(context, ValueKey('agent-step-$index-$j'), [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(child: Text.verbatim(step.action.summary, style: Theme.of(context).textTheme.bodyMedium)),
      ]),
      if (detail != null) _detail(context, detail),
      if (step.preview != null && step.preview!.lines.isNotEmpty) _diff(context, step.preview!, '$index-$j'),
      if (step.result.isNotEmpty) _result(context, step.result),
      ..._leave(context, step.permission ?? step.tool?.permission, step.tool, step.afterWeb, step.foreign),
    ]);
  }

  Widget _frame(BuildContext context, Key key, List<Widget> children) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: key,
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.primary),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );
  }

  /// The question of a card and its buttons.
  ///
  /// [afterWeb]: web text was in the conversation, so it can only be allowed this once; also a tool without a permission is asked about then.
  ///
  /// [foreign]: why it asks after other foreign text (empty: it does not); it can only be allowed this once too.
  List<Widget> _leave(BuildContext context, ExtensionPermission? permission, [AgentTool? tool, bool afterWeb = false, String foreign = '']) {
    if (permission == null && !afterWeb && foreign.isEmpty) return const [];
    final once = afterWeb || foreign.isNotEmpty || chat.asksEachTurn(permission!);
    final cloud = permission != null && chat.asksEachTurn(permission);
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return [
      const SizedBox(height: 6),
      // (the words of the tool are about its usual permission; a wider one has its own)
      Text.verbatim((permission == tool?.permission ? tool?.question?.call() : null) ?? (permission == null ? tr('Do this?') : agentQuestion(permission)), style: muted),
      if (afterWeb)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('The assistant has read web pages for this. Until you start a new conversation, it asks before every change.', key: const ValueKey('agent-web-note'), style: muted),
        ),
      if (foreign.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text.verbatim(foreign, key: const ValueKey('agent-foreign-note'), style: muted),
        ),
      const SizedBox(height: 6),
      if (cloud)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text.verbatim(tr('Your other notes would be sent to {name}', {'name': chat.cloud!.destination}), key: const ValueKey('agent-cloud-note'), style: muted),
        ),
      Wrap(spacing: 6, runSpacing: 4, children: [
        FilledButton(
          key: const ValueKey('agent-allow'),
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          onPressed: () => chat.decide(AgentChoice.once),
          child: Text(once ? 'Allow once' : 'Allow'),
        ),
        if (!once)
          OutlinedButton(
            key: const ValueKey('agent-allow-chat'),
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            onPressed: () => chat.decide(AgentChoice.always),
            child: const Text('Allow for this chat'),
          ),
        TextButton(
          key: const ValueKey('agent-deny'),
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          onPressed: () => chat.decide(AgentChoice.deny),
          child: const Text('Don\'t allow'),
        ),
      ]),
    ];
  }
}

/// One card for several calls that need the same leave: a list of what each does, each to be opened.
class _AskCard extends StatefulWidget {
  final AssistantSteps steps;

  /// Where the first of them is among the steps.
  final int first;

  const _AskCard({required this.steps, required this.first});

  @override
  State<_AskCard> createState() => _AskCardState();
}

class _AskCardState extends State<_AskCard> {
  final _shown = <int>{};

  @override
  Widget build(BuildContext context) {
    final card = widget.steps;
    final all = card.message.steps;
    final scheme = Theme.of(context).colorScheme;
    final asked = [for (var j = widget.first; j < all.length && identical(all[j].together, all[widget.first].together); j++) j];
    return card._frame(context, ValueKey('agent-step-${card.index}-${widget.first}'), [
      for (final j in asked)
        () {
          final step = all[j];
          final detail = step.action.detail;
          final preview = step.preview;
          final more = detail != null || (preview != null && preview.lines.isNotEmpty);
          final open = _shown.contains(j);
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Semantics(
              button: more,
              expanded: more ? open : null,
              child: InkWell(
                key: ValueKey('agent-batch-${card.index}-$j'),
                onTap: more ? () => setState(() => open ? _shown.remove(j) : _shown.add(j)) : null,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Row(children: [
                    Icon(more ? (open ? Symbols.expand_more : Symbols.chevron_right) : Symbols.remove, size: 16, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Expanded(child: Text.verbatim(step.action.summary, style: Theme.of(context).textTheme.bodyMedium)),
                  ]),
                ),
              ),
            ),
            if (open && detail != null) card._detail(context, detail),
            if (open && preview != null && preview.lines.isNotEmpty) card._diff(context, preview, '${card.index}-$j'),
          ]);
        }(),
      ...card._leave(context, all[widget.first].permission, all[widget.first].tool, asked.any((j) => all[j].afterWeb), asked.map((j) => all[j].foreign).firstWhere((why) => why.isNotEmpty, orElse: () => '')),
    ]);
  }
}

/// What a turn changed in the open note, a row for each: what was done and the words it was done to.
class ChangeRows extends StatelessWidget {
  final ChatMessage message;
  final int index;

  /// Shows the change in the note; null: the rows are not tappable.
  final void Function(AgentStep step)? onShow;

  const ChangeRows({super.key, required this.message, required this.index, this.onShow});

  static (IconData, String) _kind(StepChangeKind kind) => switch (kind) {
        StepChangeKind.reworded => (Symbols.edit_note, tr('Reworded')),
        StepChangeKind.added => (Symbols.post_add, tr('Added')),
        StepChangeKind.removed => (Symbols.delete, tr('Removed')),
        StepChangeKind.formatted => (Symbols.format_paint, tr('Formatted')),
        StepChangeKind.moved => (Symbols.swap_vert, tr('Moved')),
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final line = BorderSide(color: scheme.outlineVariant);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: DecoratedBox(
        decoration: BoxDecoration(border: Border(top: line)),
        child: Column(children: [
          for (final (j, step) in message.steps.indexed)
            if (AssistantSteps.changedNote(step))
              () {
                final change = step.change!;
                final (icon, label) = _kind(change.kind);
                return Semantics(
                  button: onShow != null,
                  child: InkWell(
                    key: ValueKey('agent-step-$index-$j'),
                    onTap: onShow == null ? null : () => onShow!(step),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(border: Border(bottom: line)),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(icon, size: 18, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text.verbatim(label, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                            Text.verbatim(change.words, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium),
                          ]),
                        ),
                      ]),
                    ),
                  ),
                );
              }(),
        ]),
      ),
    );
  }
}
