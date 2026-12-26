import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/assistant_chat.dart';
import '../ai/tutor.dart';
import '../ink/pad_reading.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import 'quiz_editor.dart' show QuizText;
import 'written_answer.dart';

/// A question of the tutor under its message: answered here by typing, writing or choosing, with the hint, the step and the answer
/// when the person asks for them. Everything it shows of the solution only comes once it was asked for or the question is over.
class TutorQuestionCard extends StatefulWidget {
  final AssistantChat chat;
  final ChatMessage message;

  /// Where the message is in the conversation (for the keys).
  final int index;

  const TutorQuestionCard({super.key, required this.chat, required this.message, required this.index});

  @override
  State<TutorQuestionCard> createState() => _TutorQuestionCardState();
}

class _TutorQuestionCardState extends State<TutorQuestionCard> with AutomaticKeepAliveClientMixin {
  final _typed = TextEditingController();
  PadAnswer? _pad;
  bool _write = false;
  int? _chosen;

  /// After a wrong answer: the fields are shown again.
  bool _again = false;
  int _tries = 0;

  @override
  bool get wantKeepAlive => true; // (what was typed or written stays when it scrolls out of sight)

  @override
  void initState() {
    super.initState();
    _tries = widget.message.tutor!.tries;
  }

  @override
  void dispose() {
    _typed.dispose();
    _pad?.dispose();
    super.dispose();
  }

  static const _target = Size(44, 40);
  ButtonStyle get _filled => FilledButton.styleFrom(minimumSize: _target);
  ButtonStyle get _outlined => OutlinedButton.styleFrom(minimumSize: _target);
  ButtonStyle get _text => TextButton.styleFrom(minimumSize: _target);

  TextStyle? _quiet(BuildContext context) => Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final chat = widget.chat, m = widget.message, q = m.tutor!;
    if (q.tries != _tries) {
      _tries = q.tries;
      _again = false;
    }
    final open = identical(chat.openQuestion, m);
    final marking = chat.marking(m);
    final children = <Widget>[QuizText(q.prompt)];
    if (q.over) {
      children.addAll(_end(context, q));
    } else if (!open) {
      children.add(Text('This question was left open.', key: ValueKey('tutor-left-${widget.index}'), style: _quiet(context)));
    } else if (q.selfCheck) {
      children.addAll(_compare(context, q));
    } else if (q.state == TutorState.wrong && !_again && !marking) {
      children.addAll(_wrong(context, q));
    } else {
      children.addAll(_asking(context, q, marking));
    }
    return Container(
      key: ValueKey('tutor-question-${widget.index}'),
      margin: const EdgeInsets.only(bottom: Paper.gapM),
      padding: const EdgeInsets.only(top: Paper.gapM),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (i, c) in children.indexed) ...[if (i > 0) const SizedBox(height: Paper.gapM), c],
      ]),
    );
  }

  Widget _part(BuildContext context, String heading, String text, Key key) => Column(key: key, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(heading, style: _quiet(context)),
        QuizText(text),
      ]);

  List<Widget> _help(BuildContext context, TutorQuestion q) => [
        if (q.hintShown) _part(context, 'Hint', q.hint, const ValueKey('tutor-hint-text')),
        if (q.stepShown) _part(context, 'The step', q.step, const ValueKey('tutor-step-text')),
      ];

  /// The buttons that give more: the hint, then the step, then the answer.
  List<Widget> _more(TutorQuestion q, {required bool hint}) {
    final chat = widget.chat, m = widget.message;
    final canHint = hint && q.hint.isNotEmpty && !q.hintShown;
    final canStep = !canHint && q.step.isNotEmpty && !q.stepShown;
    return [
      if (canHint) OutlinedButton(key: const ValueKey('tutor-hint'), style: _outlined, onPressed: () => chat.hintQuestion(m), child: const Text('Hint')),
      if (canStep) OutlinedButton(key: const ValueKey('tutor-step'), style: _outlined, onPressed: () => chat.stepQuestion(m), child: const Text('Show the step')),
      if (!canHint && !canStep) TextButton(key: const ValueKey('tutor-reveal'), style: _text, onPressed: () => unawaited(chat.revealQuestion(m)), child: const Text('Show the answer')),
    ];
  }

  List<Widget> _asking(BuildContext context, TutorQuestion q, bool marking) {
    final chat = widget.chat, m = widget.message;
    final idle = !marking && !chat.busy;
    final pad = _write && q.kind == TutorKind.text ? (_pad ??= PadAnswer(padReaderOf(context))) : null;
    return [
      if (q.kind == TutorKind.choice)
        for (final (i, option) in q.options.indexed) _option(context, i, option, idle)
      else ...[
        Align(alignment: AlignmentDirectional.centerStart, child: TypeWriteSwitch(write: _write, onChanged: idle ? (v) => setState(() => _write = v) : null)),
        if (pad != null)
          WrittenAnswer(answer: pad, writable: idle, editable: idle)
        else
          TextField(
            key: const ValueKey('tutor-field'),
            controller: _typed,
            enabled: idle,
            minLines: 1,
            maxLines: 5,
            decoration: InputDecoration(labelText: tr('Your answer'), border: const OutlineInputBorder(), isDense: true),
          ),
      ],
      ..._help(context, q),
      if (marking)
        Row(children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
          const SizedBox(width: Paper.gapM),
          Expanded(child: Text('Marking...', key: const ValueKey('tutor-marking'), style: _quiet(context))),
          TextButton(key: const ValueKey('tutor-stop'), style: _text, onPressed: chat.stopMarking, child: const Text('Stop')),
        ])
      else
        ListenableBuilder(
          listenable: Listenable.merge([_typed, ?pad]),
          builder: (context, _) {
            VoidCallback? check;
            if (!chat.busy) {
              if (q.kind == TutorKind.choice) {
                if (_chosen != null) check = () => unawaited(chat.answerQuestion(m, choice: _chosen));
              } else if (pad == null) {
                if (_typed.text.trim().isNotEmpty) check = () => unawaited(chat.answerQuestion(m, text: _typed.text));
              } else if (pad.ink.isNotEmpty) {
                if (!pad.reader.canRead) {
                  check = () => chat.compareMyself(m);
                } else if (!pad.unread) {
                  check = () => unawaited(chat.answerQuestion(m, text: textOfAnswers([pad])));
                }
              }
            }
            return Wrap(spacing: Paper.gapM, runSpacing: Paper.gapS, children: [
              FilledButton(key: const ValueKey('tutor-check'), style: _filled, onPressed: check, child: const Text('Check')),
              ..._more(q, hint: true),
              if (pad != null && pad.failed) TextButton(key: const ValueKey('tutor-compare'), style: _text, onPressed: () => chat.compareMyself(m), child: const Text('Compare it myself')),
            ]);
          },
        ),
    ];
  }

  Widget _option(BuildContext context, int i, String option, bool idle) {
    final scheme = Theme.of(context).colorScheme;
    final on = _chosen == i;
    return Semantics(
      button: true,
      selected: on,
      child: InkWell(
        key: ValueKey('tutor-option-$i'),
        borderRadius: BorderRadius.circular(Paper.radius),
        onTap: idle ? () => setState(() => _chosen = i) : null,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(border: Border.all(color: on ? scheme.primary : scheme.outlineVariant), borderRadius: BorderRadius.circular(Paper.radius)),
          child: Row(children: [
            Text.verbatim('${i + 1}', style: Theme.of(context).textTheme.labelLarge?.copyWith(color: on ? scheme.primary : scheme.onSurfaceVariant)),
            const SizedBox(width: 12),
            Expanded(child: QuizText(option)),
          ]),
        ),
      ),
    );
  }

  Widget _said(BuildContext context, String said) => Container(
        key: const ValueKey('tutor-said'),
        padding: const EdgeInsets.all(Paper.gapM),
        decoration: BoxDecoration(border: Border.all(color: Theme.of(context).colorScheme.outlineVariant), borderRadius: BorderRadius.circular(Paper.radius)),
        child: QuizText(said),
      );

  Widget _verdict(BuildContext context, IconData icon, Color color, String label, Key key) => Row(children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: Paper.gapS),
        Expanded(child: Text.verbatim(label, key: key, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: color))),
      ]);

  List<Widget> _wrong(BuildContext context, TutorQuestion q) => [
        if (q.said.isNotEmpty) _said(context, q.said),
        _verdict(context, Symbols.cancel, Theme.of(context).colorScheme.error, q.partly ? tr('Partly right') : tr('Not quite'), const ValueKey('tutor-wrong')),
        if (q.feedback.isNotEmpty) QuizText(q.feedback),
        ..._help(context, q),
        Wrap(spacing: Paper.gapM, runSpacing: Paper.gapS, children: [
          FilledButton(key: const ValueKey('tutor-try-again'), style: _filled, onPressed: widget.chat.busy ? null : () => setState(() {
                _again = true;
                _chosen = null;
              }), child: const Text('Try again')),
          ..._more(q, hint: false),
        ]),
        Text('Asking for the answer is fine too. It then counts as not known yet.', style: _quiet(context)),
      ];

  List<Widget> _compare(BuildContext context, TutorQuestion q) => [
        if (q.said.isNotEmpty) _said(context, q.said),
        _part(context, 'Compare with the answer', q.answer, const ValueKey('tutor-answer')),
        if (q.explanation.isNotEmpty) QuizText(q.explanation),
        Wrap(spacing: Paper.gapM, runSpacing: Paper.gapS, children: [
          OutlinedButton.icon(key: const ValueKey('tutor-self-right'), style: _outlined, onPressed: () => unawaited(widget.chat.selfMark(widget.message, true)), icon: const Icon(Symbols.check, size: 18), label: const Text('I was right')),
          OutlinedButton.icon(key: const ValueKey('tutor-self-wrong'), style: _outlined, onPressed: () => unawaited(widget.chat.selfMark(widget.message, false)), icon: const Icon(Symbols.close, size: 18), label: const Text('I was wrong')),
        ]),
      ];

  List<Widget> _end(BuildContext context, TutorQuestion q) {
    final chat = widget.chat;
    final scheme = Theme.of(context).colorScheme;
    final right = q.state == TutorState.right;
    final label = !right
        ? tr('The answer')
        : q.score == 1
            ? tr('Right')
            : q.stepShown
                ? tr('Right, after the step')
                : q.hintShown
                    ? tr('Right, after one hint')
                    : tr('Right, on another try');
    final page = q.page;
    return [
      if (q.said.isNotEmpty) _said(context, q.said),
      _verdict(context, right ? Symbols.check_circle : Symbols.lightbulb, right ? scheme.primary : scheme.onSurface, label, ValueKey(right ? 'tutor-right' : 'tutor-revealed')),
      if (!right || q.kind == TutorKind.choice) KeyedSubtree(key: const ValueKey('tutor-answer'), child: QuizText(q.answer)),
      if (right && q.feedback.isNotEmpty) QuizText(q.feedback),
      if (q.explanation.isNotEmpty) QuizText(q.explanation),
      if (q.counted)
        Text.verbatim(
          page == null
              ? tr('Counted towards your recall of {title}.', {'title': q.noteTitle.isEmpty ? tr('Untitled') : q.noteTitle})
              : q.here
                  ? tr('Counted towards your recall of page {n}.', {'n': page + 1})
                  : tr('Counted towards your recall of page {n} of {title}.', {'n': page + 1, 'title': q.noteTitle.isEmpty ? tr('Untitled') : q.noteTitle}),
          key: const ValueKey('tutor-counted'),
          style: _quiet(context),
        ),
      if (chat.tutor && !chat.busy && identical(chat.messages.lastOrNull, widget.message))
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(key: const ValueKey('tutor-next'), style: _text, onPressed: () => unawaited(chat.ask(tr('Next question'))), child: const Text('Next question')),
        ),
    ];
  }
}
