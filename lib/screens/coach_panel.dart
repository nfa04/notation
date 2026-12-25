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

  /// Turns to the page (of a group of sparse slides, the one looked at) and lights its lines.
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

  /// Saves a flashcard from the coach; returns true when saved.
  final Future<bool> Function(int page, String front, String back)? onMakeCard;

  /// Called when auto-skip is toggled.
  final ValueChanged<bool>? onAutoSkipChanged;

  /// Called when explanation depth is changed.
  final ValueChanged<CoachDepth>? onDepthChanged;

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
    this.onMakeCard,
    this.onAutoSkipChanged,
    this.onDepthChanged,
    this.reader,
    this.settings,
  });

  @override
  State<CoachPanel> createState() => _CoachPanelState();
}

class _CoachPanelState extends State<CoachPanel> {
  final _field = TextEditingController();
  final _scroll = ScrollController();
  final _savedCards = <String>{};
  PadAnswer? _pad;
  bool _write = false, _asking = false, _quizzing = false;
  /// The group and page last turned to, and whether its lesson was there.
  (int, int, bool)? _shown;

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
      final viewed = coach.viewed!;
      final seen = (page, viewed, coach.lessonOf(page) != null);
      if (seen != _shown) {
        final turned = _shown?.$1 != page;
        _shown = seen;
        if (turned) {
          _field.clear();
          _pad?.ink.clear();
          if (_scroll.hasClients) _scroll.jumpTo(0);
        }
        widget.onShowPage(viewed);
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

  Future<void> _saveCard(String key, int page, String front, String back) async {
    final make = widget.onMakeCard;
    if (make == null || _savedCards.contains(key)) return;
    final messenger = ScaffoldMessenger.of(context);
    final ok = await make(page, front, back);
    if (!mounted) return;
    if (ok) {
      setState(() => _savedCards.add(key));
    } else {
      messenger.showSnackBar(SnackBar(content: Text('Could not save flashcard.')));
    }
  }

  String _depthLabel(CoachDepth depth) => switch (depth) {
        CoachDepth.quick => 'Quick',
        CoachDepth.standard => 'Standard',
        CoachDepth.deep => 'Deep',
      };

  /// The number of [page], or of the pages it is taught with: "3-6".
  String _numbers(int page) {
    final pages = coach.groupOf(page);
    return pages.length == 1 ? '${pages.first + 1}' : '${pages.first + 1}-${pages.last + 1}';
  }

  String _slideSummary(int page) {
    final first = coach.textOf(page).split('\n').map((l) => l.trim()).firstWhere((l) => l.isNotEmpty, orElse: () => '');
    return first.isEmpty ? tr('Slide {n}', {'n': page + 1}) : first;
  }

  Future<void> _showSlideNavigator(BuildContext context) async {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(Paper.gapL, Paper.gapM, Paper.gapS, Paper.gapS),
              child: Row(children: [
                Expanded(child: Text('Slides', style: theme.textTheme.titleMedium)),
                IconButton(
                  tooltip: tr('Close'),
                  icon: const Icon(Symbols.close),
                  onPressed: () => Navigator.of(sheetContext).pop(),
                ),
              ]),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: Paper.gapS),
                children: [
                  if (coach.topics.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(Paper.gapL, Paper.gapM, Paper.gapL, Paper.gapS),
                      child: Text('Topics', style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Paper.gapL),
                      child: Wrap(
                        spacing: Paper.gapS,
                        runSpacing: Paper.gapS,
                        children: [
                          for (final t in coach.topics)
                            ActionChip(
                              label: Text.verbatim(t.title),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(Paper.radius),
                                side: BorderSide(color: coach.focusTopic == t.title ? scheme.primary : scheme.outlineVariant),
                              ),
                              onPressed: () {
                                final range = t.fromPage != null && t.toPage != null ? (t.fromPage!, t.toPage!) : null;
                                coach.setFocus(topic: t.title, range: range);
                                Navigator.of(sheetContext).pop();
                              },
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: Paper.gapM),
                    const Divider(height: 1),
                  ],
                  for (final p in coach.allPages)
                    Builder(builder: (context) {
                      final c = coach.classificationOf(p);
                      final st = coach.stateOf(p);
                      final isCurrent = !coach.finished && coach.group.contains(p);
                      final dimmed = !c.important;
                      return ListTile(
                        key: ValueKey('coach-nav-slide-$p'),
                        selected: isCurrent,
                        selectedTileColor: scheme.secondaryContainer.withValues(alpha: 0.5),
                        leading: Text.verbatim(
                          '${p + 1}',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: dimmed ? scheme.onSurfaceVariant.withValues(alpha: 0.6) : scheme.onSurface,
                          ),
                        ),
                        title: Text.verbatim(
                          _slideSummary(p),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: dimmed ? scheme.onSurfaceVariant.withValues(alpha: 0.7) : null,
                          ),
                        ),
                        subtitle: dimmed && c.reason.isNotEmpty
                            ? Text(
                                c.reason,
                                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
                              )
                            : null,
                        trailing: st.missed
                            ? Icon(Symbols.error_outline, color: scheme.error, size: 18)
                            : (st.visited ? Icon(Symbols.check_circle, color: scheme.primary, size: 18) : null),
                        onTap: () {
                          coach.goTo(p);
                          Navigator.of(sheetContext).pop();
                        },
                      );
                    }),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _showFocusDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _FocusTopicDialog(coach: coach),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final page = coach.page;
    final canNavigate = coach.loaded && page != null;
    final group = coach.group;
    final titleText = !canNavigate
        ? tr('Coach')
        : coach.finished
            ? tr('Recap')
            : group.length > 1
                ? tr('Slides {from}-{to}', {'from': group.first + 1, 'to': group.last + 1})
                : tr('Page {n} of {all}', {'n': coach.at + 1, 'all': coach.pageCount});
    return Material(
      key: const ValueKey('coach-panel'),
      color: scheme.surface,
      child: Column(children: [
        Padding(
          padding: EdgeInsetsDirectional.only(
            start: widget.onBackToSession != null ? Paper.gapS : Paper.gapL,
            end: Paper.gapS,
          ),
          child: Row(children: [
            if (widget.onBackToSession != null)
              IconButton(
                key: const ValueKey('coach-header-back'),
                tooltip: tr('Back to the session'),
                icon: const Icon(Symbols.arrow_back),
                onPressed: widget.onBackToSession,
              ),
            Expanded(
              child: canNavigate
                  ? InkWell(
                      key: const ValueKey('coach-nav-button'),
                      borderRadius: BorderRadius.circular(Paper.radius),
                      onTap: () => unawaited(_showSlideNavigator(context)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: Paper.gapS),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Flexible(
                            child: Text.verbatim(
                              titleText,
                              key: const ValueKey('coach-title'),
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          const SizedBox(width: Paper.gapS),
                          Icon(Symbols.expand_more, size: 18, color: scheme.onSurfaceVariant),
                        ]),
                      ),
                    )
                  : Text.verbatim(titleText, key: const ValueKey('coach-title'), style: theme.textTheme.titleMedium),
            ),
            IconButton(key: const ValueKey('coach-close'), tooltip: tr('Close'), icon: const Icon(Symbols.close), onPressed: widget.onClose),
          ]),
        ),
        if (coach.loaded && coach.pageCount > 0)
          LinearProgressIndicator(minHeight: 2, value: coach.finished ? 1 : (coach.at + coach.group.length) / coach.pageCount),
        if (canNavigate) _controlsBar(context),
        if (canNavigate && !coach.finished && coach.lastSkipped.isNotEmpty) _skippedBanner(context),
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
        if (canNavigate) _footer(),
      ]),
    );
  }

  Widget _controlsBar(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasFocus = coach.focusTopic != null && coach.focusTopic!.isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Paper.gapS, vertical: Paper.gapS),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant))),
      child: Row(children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('coach-focus'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: Paper.gapM),
                foregroundColor: hasFocus ? scheme.primary : scheme.onSurfaceVariant,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Paper.radius)),
              ),
              icon: Icon(Symbols.filter_alt, size: 16, color: hasFocus ? scheme.primary : scheme.onSurfaceVariant),
              label: Text.verbatim(
                hasFocus ? coach.focusTopic! : tr('Focus topic'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onPressed: () => unawaited(_showFocusDialog(context)),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('coach-autoskip'),
          visualDensity: VisualDensity.compact,
          tooltip: tr('Auto-skip non-important slides'),
          style: IconButton.styleFrom(
            backgroundColor: coach.autoSkip ? scheme.primaryContainer : null,
            foregroundColor: coach.autoSkip ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Paper.radius)),
          ),
          icon: const Icon(Symbols.fast_forward, size: 18),
          onPressed: () {
            final next = !coach.autoSkip;
            coach.setAutoSkip(next);
            widget.onAutoSkipChanged?.call(next);
          },
        ),
        PopupMenuButton<CoachDepth>(
          key: const ValueKey('coach-depth'),
          initialValue: coach.depth,
          tooltip: tr('Explanation depth'),
          shadowColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Paper.radius),
            side: BorderSide(color: scheme.outlineVariant),
          ),
          onSelected: (d) {
            coach.setDepth(d);
            widget.onDepthChanged?.call(d);
          },
          itemBuilder: (_) => [
            for (final d in CoachDepth.values)
              PopupMenuItem<CoachDepth>(value: d, child: Text(_depthLabel(d))),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Paper.gapM, vertical: Paper.gapS),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(_depthLabel(coach.depth), style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
              Icon(Symbols.arrow_drop_down, size: 16, color: scheme.onSurfaceVariant),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _skippedBanner(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final base = trCount(coach.lastSkipped.length, 'Skipped 1 slide', 'Skipped {n} slides');
    final reasons = coach.lastSkippedReasons;
    final label = reasons.isEmpty ? base : '$base (${reasons.map(tr).join(', ')})';
    return Container(
      key: const ValueKey('coach-skipped-banner'),
      padding: const EdgeInsetsDirectional.fromSTEB(Paper.gapL, Paper.gapS, Paper.gapS, Paper.gapS),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(children: [
        Expanded(
          child: Text.verbatim(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
        TextButton(
          key: const ValueKey('coach-skipped-show'),
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          onPressed: () => coach.goTo(coach.lastSkipped.first),
          child: Text('Show'),
        ),
      ]),
    );
  }

  Widget _footer() {
    final last = coach.at + coach.group.length >= coach.pageCount;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Paper.gapL, Paper.gapM, Paper.gapL, Paper.gapM),
      // (on a narrow screen with large text the buttons go under each other)
      child: SizedBox(
        width: double.infinity,
        child: OverflowBar(alignment: MainAxisAlignment.spaceBetween, overflowAlignment: OverflowBarAlignment.end, spacing: Paper.gapS, children: [
          TextButton(key: const ValueKey('coach-back'), onPressed: coach.at == 0 && !coach.finished ? null : coach.back, child: Text('Back')),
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
      ),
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
      // (sparse slides taught together: each can be looked at)
      if (coach.group.length > 1)
        Padding(
          padding: const EdgeInsets.only(bottom: Paper.gapM),
          child: Wrap(spacing: Paper.gapS, runSpacing: Paper.gapS, children: [
            for (final p in coach.group)
              ChoiceChip(
                key: ValueKey('coach-page-$p'),
                label: Text.verbatim(tr('Slide {n}', {'n': p + 1})),
                selected: coach.viewed == p,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Paper.radius), side: BorderSide(color: theme.colorScheme.outlineVariant)),
                onSelected: (_) => coach.look(p),
              ),
          ]),
        ),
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
        if (coach.retellFailed(page) case final why?) ...[
          _quiet('The coach could not explain this page.', key: const ValueKey('coach-retell-failed')),
          if (why.isNotEmpty) Text.verbatim(why, maxLines: 3, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
        ],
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
          if (widget.onKeep != null && lesson.quotes.isNotEmpty && coach.group.any((p) => widget.canKeep?.call(p) ?? true))
            TextButton(
              key: const ValueKey('coach-keep'),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                final kept = await widget.onKeep!(page);
                if (mounted) messenger.showSnackBar(SnackBar(content: Text(kept ? 'Highlights kept in the note' : 'These lines could not be found on the page.')));
              },
              child: Text('Keep highlights'),
            ),
          if (widget.onMakeCard != null && (lesson.remember.isNotEmpty || lesson.check != null))
            Builder(builder: (context) {
              final cardKey = 'lesson:${coach.keyOf(page)}';
              final saved = _savedCards.contains(cardKey);
              final check = lesson.check;
              final front = check != null ? check.question : tr('Key takeaway (Page {n})', {'n': _numbers(page)});
              final back = check != null ? check.options[check.answer] : lesson.remember;
              return TextButton(
                key: const ValueKey('coach-save-card'),
                onPressed: saved ? null : () => unawaited(_saveCard(cardKey, page, front, back)),
                child: Text(saved ? 'Saved' : 'Save card'),
              );
            }),
        ]),
      ],
      const Divider(height: Paper.gapXL),
      ..._questions(context, page, state),
      if (lesson?.check case final check?) ...[const Divider(height: Paper.gapXL), ..._check(context, page, check, state)],
    ];
  }

  List<Widget> _questions(BuildContext context, int page, CoachPageState state) {
    final theme = Theme.of(context);
    final canWrite = widget.reader?.canRead ?? false;
    return [
      for (final (qi, q) in state.questions.indexed) ...[
        Text.verbatim(q.question, style: theme.textTheme.titleSmall),
        const SizedBox(height: Paper.gapS),
        if (q.answer.isEmpty)
          _quiet('Kept without an answer.')
        else ...[
          WrittenText(q.answer),
          if (widget.onMakeCard != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Builder(builder: (context) {
                final cardKey = 'q:${coach.keyOf(page)}:$qi';
                final saved = _savedCards.contains(cardKey);
                return TextButton(
                  key: ValueKey('coach-question-card-$qi'),
                  onPressed: saved ? null : () => unawaited(_saveCard(cardKey, page, q.question, q.answer)),
                  child: Text(saved ? 'Saved' : 'Save card'),
                );
              }),
            ),
        ],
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
        if (picked != check.answer && widget.onMakeCard != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Builder(builder: (context) {
              final cardKey = 'missed:${coach.keyOf(page)}';
              final saved = _savedCards.contains(cardKey);
              final back = '${check.options[check.answer]}${check.why.isEmpty ? '' : '\n${check.why}'}';
              return TextButton.icon(
                key: const ValueKey('coach-missed-card'),
                icon: Icon(saved ? Symbols.check : Symbols.style, size: 16),
                onPressed: saved ? null : () => unawaited(_saveCard(cardKey, page, check.question, back)),
                label: Text(saved ? 'Saved' : 'Save as flashcard'),
              );
            }),
          ),
      ],
    ];
  }

  List<Widget> _recap(BuildContext context) {
    final theme = Theme.of(context);
    final taught = coach.taught;
    final missed = coach.missedPages;
    return [
      Text('This is what you went through. Tap a page to look at it again.'),
      const SizedBox(height: Paper.gapM),
      if (taught.isEmpty) _quiet('Nothing was explained or asked.'),
      for (final p in taught)
        ListTile(
          key: ValueKey('coach-recap-$p'),
          contentPadding: EdgeInsets.zero,
          leading: Text.verbatim(_numbers(p), style: theme.textTheme.titleMedium),
          title: Text.verbatim(coach.lessonOf(p)?.remember.isNotEmpty ?? false ? coach.lessonOf(p)!.remember : coach.stateOf(p).questions.map((q) => q.question).join(' · ')),
          subtitle: coach.stateOf(p).missed ? Text('Check missed') : null,
          onTap: () => coach.goTo(p),
        ),
      if (missed.isNotEmpty && widget.onMakeCard != null) ...[
        const SizedBox(height: Paper.gapM),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Builder(builder: (context) {
            final allSaved = missed.every((p) => _savedCards.contains('missed:${coach.keyOf(p)}'));
            return OutlinedButton.icon(
              key: const ValueKey('coach-recap-cards'),
              icon: Icon(allSaved ? Symbols.check : Symbols.style, size: 18),
              label: Text(allSaved ? 'Saved' : 'Save missed as flashcards'),
              onPressed: allSaved
                  ? null
                  : () async {
                      final messenger = ScaffoldMessenger.of(context);
                      var added = 0;
                      for (final p in missed) {
                        final key = 'missed:${coach.keyOf(p)}';
                        if (_savedCards.contains(key)) continue;
                        final check = coach.lessonOf(p)?.check;
                        if (check == null) continue;
                        final back = '${check.options[check.answer]}${check.why.isEmpty ? '' : '\n${check.why}'}';
                        final ok = await widget.onMakeCard!(p, check.question, back);
                        if (ok) {
                          _savedCards.add(key);
                          added++;
                        }
                      }
                      if (!mounted) return;
                      setState(() {});
                      messenger.showSnackBar(
                        SnackBar(
                          content: Text.verbatim(
                            added > 0
                                ? trCount(added, 'Saved 1 flashcard', 'Saved {n} flashcards')
                                : tr('Could not save flashcards.'),
                          ),
                        ),
                      );
                    },
            );
          }),
        ),
      ],
    ];
  }
}

class _FocusTopicDialog extends StatefulWidget {
  final CoachController coach;
  const _FocusTopicDialog({required this.coach});

  @override
  State<_FocusTopicDialog> createState() => _FocusTopicDialogState();
}

class _FocusTopicDialogState extends State<_FocusTopicDialog> {
  late final TextEditingController _controller;
  late bool _onlyMatching;
  (int, int)? _selectedRange;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.coach.focusTopic ?? '');
    _onlyMatching = widget.coach.focusOnlyMatching;
    _selectedRange = widget.coach.activeRange;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final topics = widget.coach.topics;
    return AlertDialog(
      title: Text('Focus topic'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('coach-focus-input'),
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                hintText: tr('Topic or concept to focus on'),
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) {
                if (_selectedRange != null) setState(() => _selectedRange = null);
              },
            ),
            if (topics.isNotEmpty) ...[
              const SizedBox(height: Paper.gapM),
              Wrap(
                spacing: Paper.gapS,
                runSpacing: Paper.gapS,
                children: [
                  for (final t in topics)
                    ChoiceChip(
                      label: Text.verbatim(t.title),
                      selected: _controller.text.trim() == t.title,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(Paper.radius),
                        side: BorderSide(color: scheme.outlineVariant),
                      ),
                      onSelected: (_) => setState(() {
                        _controller.text = t.title;
                        _selectedRange = t.fromPage != null && t.toPage != null ? (t.fromPage!, t.toPage!) : null;
                      }),
                    ),
                ],
              ),
            ],
            const SizedBox(height: Paper.gapM),
            SwitchListTile(
              key: const ValueKey('coach-focus-matching'),
              contentPadding: EdgeInsets.zero,
              title: Text('Matching slides only'),
              value: _onlyMatching,
              onChanged: (v) => setState(() => _onlyMatching = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            widget.coach.setFocus();
            Navigator.of(context).pop();
          },
          child: Text('Clear'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            widget.coach.setFocus(
              topic: _controller.text,
              range: _selectedRange,
              onlyMatching: _onlyMatching,
            );
            Navigator.of(context).pop();
          },
          child: Text('Apply'),
        ),
      ],
    );
  }
}
