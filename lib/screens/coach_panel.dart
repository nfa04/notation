/// The coach beside the pages: what matters on the page in front, a place for a question, a small check, and at the end what was
/// gone through and a quiz. It shows a [CoachController]; the editor lights the quoted lines and turns the pages.
library;

import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../coach/coach_controller.dart';
import '../coach/coach_lesson.dart';
import '../coach/coach_state.dart';
import '../data/settings_repository.dart';
import '../ink/pad_reading.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import 'markdown_editor_page.dart' show WrittenText;
import 'written_answer.dart';

class CoachPanel extends StatefulWidget {
  final CoachController coach;
  final VoidCallback onClose;

  /// Turns to the page and lights its lines.
  final ValueChanged<int> onShowPage;

  /// Writes the lit lines of a page into the note; null: they cannot be.
  final Future<bool> Function(int page)? onKeep;

  /// Whether lines of a page can be lit at all (not of the written document).
  final bool Function(int page)? canKeep;

  /// The answer to a question about a page; null: there is nothing to ask (the question is kept without one).
  final Future<String> Function(String question, int page)? Function() ask;

  /// What of the answer is there while it is written.
  final Listenable? answering;
  final String Function()? answerSoFar;

  /// Whether the assistant is at another answer, so that a question has to wait.
  final bool Function()? busy;

  final ValueChanged<String>? onReadAloud;

  /// Starts the quiz at the end; null: there is none (a session asks its own questions).
  final Future<void> Function()? onQuiz;

  /// Back to the study session the coach was started from.
  final VoidCallback? onBackToSession;

  /// The readers of a writing pad; null: questions are typed only.
  final PadReader? reader;
  final SettingsRepository? settings;

  const CoachPanel({
    super.key,
    required this.coach,
    required this.onClose,
    required this.onShowPage,
    required this.ask,
    this.onKeep,
    this.canKeep,
    this.answering,
    this.answerSoFar,
    this.busy,
    this.onReadAloud,
    this.onQuiz,
    this.onBackToSession,
    this.reader,
    this.settings,
  });

  @override
  State<CoachPanel> createState() => _CoachPanelState();
}

class _CoachPanelState extends State<CoachPanel> {
  final _field = TextEditingController();
  final _scroll = ScrollController();
  PadAnswer? _pad;
  bool _write = false, _asking = false, _quizzing = false;
  int? _shown;

  CoachController get coach => widget.coach;

  @override
  void initState() {
    super.initState();
    coach.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _changed());
  }

  @override
  void didUpdateWidget(CoachPanel old) {
    super.didUpdateWidget(old);
    if (identical(old.coach, coach)) return;
    old.coach.removeListener(_changed);
    coach.addListener(_changed);
    _shown = null;
  }

  @override
  void dispose() {
    coach.removeListener(_changed);
    _field.dispose();
    _scroll.dispose();
    _pad?.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final page = coach.finished ? null : coach.page;
    // (the page is turned to and lit when it comes, and again when its lesson does)
    if (page != null && coach.loaded) {
      final seen = page * 2 + (coach.lessonOf(page) == null ? 0 : 1);
      if (seen != _shown) {
        final turned = _shown == null || _shown! ~/ 2 != page;
        _shown = seen;
        if (turned) {
          _field.clear();
          _pad?.ink.clear();
          if (_scroll.hasClients) _scroll.jumpTo(0);
        }
        widget.onShowPage(page);
      }
    } else {
      _shown = null;
    }
    setState(() {});
  }

  Future<void> _ask() async {
    final page = coach.page;
    final question = (_write ? _pad?.text ?? '' : _field.text).trim();
    if (page == null || question.isEmpty || _asking) return;
    if (widget.busy?.call() ?? false) {
      // (the question stays in the field)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('The assistant is still answering.')));
      return;
    }
    final ask = widget.ask();
    setState(() => _asking = true);
    var answer = '';
    try {
      if (ask != null) answer = await ask(question, page);
    } catch (e) {
      debugPrint('the coach could not answer: $e');
    }
    if (!mounted) return;
    _asking = false;
    _field.clear();
    _pad?.ink.clear();
    await coach.addQuestion(page, question, answer);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final page = coach.page;
    return Material(
      key: const ValueKey('coach-panel'),
      color: theme.colorScheme.surface,
      child: Column(children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: Paper.gapL, end: Paper.gapS),
          child: Row(children: [
            Expanded(
              child: Text.verbatim(
                !coach.loaded || page == null
                    ? tr('Coach')
                    : (coach.finished ? tr('Recap') : tr('Page {n} of {all}', {'n': coach.at + 1, 'all': coach.pageCount})),
                key: const ValueKey('coach-title'),
                style: theme.textTheme.titleMedium,
              ),
            ),
            IconButton(key: const ValueKey('coach-close'), tooltip: tr('Close'), icon: const Icon(Symbols.close), onPressed: widget.onClose),
          ]),
        ),
        if (coach.loaded && coach.pageCount > 0)
          LinearProgressIndicator(minHeight: 2, value: coach.finished ? 1 : (coach.at + 1) / coach.pageCount),
        Expanded(
          child: !coach.loaded
              ? const Center(child: CircularProgressIndicator.adaptive())
              : ListView(
                  key: const ValueKey('coach-body'),
                  controller: _scroll,
                  padding: const EdgeInsets.all(Paper.gapL),
                  children: page == null ? [Text('There are no pages to go through.')] : (coach.finished ? _recap(context) : _page(context, page)),
                ),
        ),
        if (coach.loaded && page != null) _footer(),
      ]),
    );
  }

  Widget _footer() {
    final last = coach.at >= coach.pageCount - 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Paper.gapL, Paper.gapM, Paper.gapL, Paper.gapM),
      child: Row(children: [
        TextButton(key: const ValueKey('coach-back'), onPressed: coach.at == 0 && !coach.finished ? null : coach.back, child: Text('Back')),
        const Spacer(),
        if (!coach.finished)
          FilledButton(key: const ValueKey('coach-next'), onPressed: coach.next, child: Text(last ? 'Finish' : 'Next'))
        else if (widget.onBackToSession != null)
          FilledButton(key: const ValueKey('coach-session'), onPressed: widget.onBackToSession, child: Text('Back to the session'))
        else if (widget.onQuiz != null && coach.taught.isNotEmpty)
          FilledButton(
            key: const ValueKey('coach-quiz'),
            onPressed: _quizzing
                ? null
                : () async {
                    setState(() => _quizzing = true);
                    try {
                      await widget.onQuiz!();
                    } finally {
                      if (mounted) setState(() => _quizzing = false);
                    }
                  },
            child: Text('Quiz me'),
          ),
      ]),
    );
  }

  Widget _quiet(String text, {Key? key}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: Paper.gapM),
        child: Text(text, key: key, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );

  List<Widget> _page(BuildContext context, int page) {
    final theme = Theme.of(context);
    final lesson = coach.lessonOf(page), state = coach.stateOf(page);
    final (gap, error) = coach.gapOf(page);
    return [
      if (lesson == null && coach.making(page)) ...[_quiet('Reading the page...', key: const ValueKey('coach-reading')), const LinearProgressIndicator(minHeight: 2)],
      if (lesson == null && !coach.making(page)) ...[
        switch (gap) {
          CoachGap.thin => _quiet('There is little to read on this page. Look at it, then go on.', key: const ValueKey('coach-thin')),
          CoachGap.noModel => _quiet('No AI model is ready, so nothing can be explained. You can still go through the pages and keep your questions. Choose a model in the settings.', key: const ValueKey('coach-no-model')),
          _ => _quiet('The coach could not explain this page.', key: const ValueKey('coach-failed')),
        },
        if (error.isNotEmpty) Text.verbatim(error, maxLines: 3, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
        if (gap != CoachGap.thin)
          Align(alignment: AlignmentDirectional.centerStart, child: TextButton(key: const ValueKey('coach-retry'), onPressed: coach.retry, child: Text('Try again'))),
      ],
      if (lesson != null) ...[
        WrittenText(lesson.explanation),
        for (final said in state.more) ...[const SizedBox(height: Paper.gapM), WrittenText(said)],
        if (lesson.remember.isNotEmpty) ...[
          const SizedBox(height: Paper.gapL),
          Text('Remember', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: Paper.gapS),
          WrittenText(lesson.remember),
        ],
        const SizedBox(height: Paper.gapM),
        Wrap(spacing: Paper.gapS, children: [
          TextButton(key: const ValueKey('coach-simpler'), onPressed: coach.retelling ? null : () => coach.retell(CoachRetelling.simpler), child: Text('Simpler')),
          TextButton(key: const ValueKey('coach-example'), onPressed: coach.retelling ? null : () => coach.retell(CoachRetelling.example), child: Text('An example')),
          if (widget.onReadAloud != null)
            TextButton(key: const ValueKey('coach-read'), onPressed: () => widget.onReadAloud!([lesson.explanation, lesson.remember].join('\n')), child: Text('Read aloud')),
          if (widget.onKeep != null && lesson.quotes.isNotEmpty && (widget.canKeep?.call(page) ?? true))
            TextButton(
              key: const ValueKey('coach-keep'),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                final kept = await widget.onKeep!(page);
                if (mounted) messenger.showSnackBar(SnackBar(content: Text(kept ? 'Highlights kept in the note' : 'These lines could not be found on the page.')));
              },
              child: Text('Keep highlights'),
            ),
        ]),
      ],
      const Divider(height: Paper.gapXL),
      ..._questions(context, state),
      if (lesson?.check case final check?) ...[const Divider(height: Paper.gapXL), ..._check(context, page, check, state)],
    ];
  }

  List<Widget> _questions(BuildContext context, CoachPageState state) {
    final theme = Theme.of(context);
    final canWrite = widget.reader?.canRead ?? false;
    return [
      for (final q in state.questions) ...[
        Text.verbatim(q.question, style: theme.textTheme.titleSmall),
        const SizedBox(height: Paper.gapS),
        if (q.answer.isEmpty) _quiet('Kept without an answer.') else WrittenText(q.answer),
        const SizedBox(height: Paper.gapL),
      ],
      if (_asking && widget.answerSoFar != null)
        ListenableBuilder(
          listenable: widget.answering ?? coach,
          builder: (context, _) => Padding(padding: const EdgeInsets.only(bottom: Paper.gapM), child: Text.verbatim(widget.answerSoFar!())),
        ),
      if (canWrite)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TypeWriteSwitch(
            write: _write,
            onChanged: (v) => setState(() {
              _write = v;
              if (v) _pad ??= PadAnswer(widget.reader!);
            }),
          ),
        ),
      if (_write && _pad != null) ...[
        WrittenAnswer(answer: _pad!, small: true, settings: widget.settings, label: tr('Your question')),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: ListenableBuilder(
            listenable: _pad!,
            builder: (context, _) => TextButton(key: const ValueKey('coach-ask'), onPressed: _asking || _pad!.text.trim().isEmpty ? null : _ask, child: Text('Ask')),
          ),
        ),
      ] else
        TextField(
          key: const ValueKey('coach-question'),
          controller: _field,
          minLines: 1,
          maxLines: 3,
          textInputAction: TextInputAction.send,
          onSubmitted: (_) => unawaited(_ask()),
          decoration: InputDecoration(
            hintText: tr('Your question'),
            suffixIcon: _asking
                ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)))
                : IconButton(key: const ValueKey('coach-ask'), tooltip: tr('Ask'), icon: const Icon(Symbols.send), onPressed: _ask),
          ),
        ),
    ];
  }

  List<Widget> _check(BuildContext context, int page, CoachCheck check, CoachPageState state) {
    final scheme = Theme.of(context).colorScheme;
    final picked = state.picked;
    return [
      Text('Check yourself', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
      const SizedBox(height: Paper.gapS),
      WrittenText(check.question, selectable: false),
      for (final (i, option) in check.options.indexed)
        ListTile(
          key: ValueKey('coach-option-$i'),
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            picked == null
                ? Symbols.radio_button_unchecked
                : (i == check.answer ? Symbols.check_circle : (i == picked ? Symbols.cancel : Symbols.radio_button_unchecked)),
            color: picked != null && i == check.answer ? scheme.primary : (picked == i ? scheme.error : scheme.onSurfaceVariant),
          ),
          title: WrittenText(option, selectable: false),
          onTap: picked == null ? () => coach.answerCheck(page, i) : null,
        ),
      if (picked != null) ...[
        Text(picked == check.answer ? 'Right.' : 'Not quite.', key: const ValueKey('coach-verdict')),
        if (check.why.isNotEmpty) WrittenText(check.why),
      ],
    ];
  }

  List<Widget> _recap(BuildContext context) {
    final theme = Theme.of(context);
    final taught = coach.taught;
    return [
      Text('This is what you went through. Tap a page to look at it again.'),
      const SizedBox(height: Paper.gapM),
      if (taught.isEmpty) _quiet('Nothing was explained or asked.'),
      for (final p in taught)
        ListTile(
          key: ValueKey('coach-recap-$p'),
          contentPadding: EdgeInsets.zero,
          leading: Text.verbatim('${p + 1}', style: theme.textTheme.titleMedium),
          title: Text.verbatim(coach.lessonOf(p)?.remember.isNotEmpty ?? false ? coach.lessonOf(p)!.remember : coach.stateOf(p).questions.map((q) => q.question).join(' · ')),
          subtitle: coach.stateOf(p).missed ? Text('Check missed') : null,
          onTap: () => coach.goTo(p),
        ),
    ];
  }
}
