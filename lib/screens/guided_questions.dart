/// The warm-up and the quiz of a guided session. Their questions are saved quizzes ([QuizRepository]), made once for a key and written in the
/// background as soon as the session is read, so that reading the summary is not wasted waiting for a model. A warm-up writes no evidence of
/// what is known and makes no cards (so it is taken without a place to keep them), except the questions of earlier material, which count; the
/// closing quiz counts as always.
library;

import '../util/user_message.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/text_provider.dart';
import '../data/card_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/quiz.dart';
import '../review/routine.dart';
import '../review/session_flow.dart';
import '../review/step_questions.dart';
import '../review/study_schedule.dart';
import 'guided_steps.dart';
import 'quiz_editor.dart';
import 'quiz_launch.dart';
import 'quiz_runner.dart';

enum JobPhase { working, ready, none, failed, stopped }

class JobState {
  final JobPhase phase;
  final String? quizId;
  final int count;
  final String? error;

  const JobState(this.phase, {this.quizId, this.count = 0, this.error});
}

/// The making of one saved quiz: it can be stopped, and tells how it is going.
class QuestionJob extends ValueNotifier<JobState> {
  final String key;
  final AiCancel cancel = AiCancel();
  final Future<String?> Function(AiCancel cancel) _work;
  final QuizRepository _quizzes;
  Future<void>? _run;

  QuestionJob(this.key, this._work, this._quizzes) : super(const JobState(JobPhase.working));

  /// Makes the quiz (once, however often this is asked); completes when it is made, failed or stopped.
  Future<void> ensure() => _run ??= _go();

  Future<void> _go() async {
    if (cancel.cancelled) return;
    try {
      final id = await _work(cancel);
      if (cancel.cancelled) return;
      if (id == null) {
        value = const JobState(JobPhase.none);
        return;
      }
      final quiz = await _quizzes.load(id);
      value = JobState(JobPhase.ready, quizId: id, count: quiz == null ? 0 : quiz.questions.where(askable).length);
    } catch (e) {
      if (!cancel.cancelled) value = JobState(JobPhase.failed, error: userMessage(e));
    }
  }

  void stop() {
    cancel.cancel();
    if (value.phase == JobPhase.working) value = const JobState(JobPhase.stopped);
  }
}

/// What a tile of the step shows and starts.
class QuestionSpec {
  final String id, key, name;

  /// What it is called as a part of the step (null: nothing).
  final String? label;

  /// Whether what is answered counts (evidence of what is known, cards of wrong answers).
  final bool counts;
  final Future<String?> Function(AiCancel cancel) work;

  /// Whether there is something to make it of.
  final Future<bool> Function() can;

  /// Other keys a quiz of it may be kept under (made in the session as a list before).
  final List<String> alsoKeys;

  const QuestionSpec(this.id, this.key, this.name, {this.label, required this.counts, required this.work, required this.can, this.alsoKeys = const []});
}

/// The jobs of a session. They run one after the other (a model on the device does one thing at a time); leaving stops them all.
class QuestionHub {
  final QuestionSource source;
  final _jobs = <String, QuestionJob>{};
  final _memo = <String, Future<Object?>>{};
  Future<void> _queue = Future.value();
  bool _disposed = false;

  QuestionHub(this.source);

  QuestionJob? jobOf(String key) => _jobs[key];

  QuestionJob _enqueue(QuestionSpec spec) {
    final job = _jobs[spec.key] = QuestionJob(spec.key, spec.work, source.quizzes);
    if (_disposed) {
      job.stop();
    } else {
      _queue = _queue.then((_) => _disposed ? null : job.ensure());
    }
    return job;
  }

  QuestionJob start(QuestionSpec spec) => _jobs[spec.key] ?? _enqueue(spec);

  /// Makes it again (what was stopped or failed, or what was changed).
  QuestionJob restart(QuestionSpec spec) {
    _jobs[spec.key]?.stop();
    return _enqueue(spec);
  }

  Future<T> memo<T>(String key, Future<T> Function() make) => (_memo[key] ??= make()) as Future<T>;

  void dispose() {
    _disposed = true;
    for (final j in _jobs.values) {
      j.stop();
    }
  }
}

/// The warm-up and the quiz that share one [QuestionHub] (a quiz with [RoutineStep.again] includes the questions of the warm-up).
GuidedSteps questionSteps(QuestionSource source) {
  final hub = QuestionHub(source);
  return GuidedSteps(warmup: WarmupStep(hub), quiz: QuizStep(hub));
}

Future<List<ReviewCard>> _cardsOf(GuidedStepRequest r, GuidedPart p) async => r.cards == null ? const [] : todayCards(p.unit, await r.cards!.all(source: p.unit.noteId, suspended: false));

String _warmKey(GuidedStepRequest r, GuidedPart p, {bool earlier = false}) => '${r.quizKey(p.unit, 0, 1)}:warm${earlier ? '-earlier' : ''}';

/// Whether there is something to make questions of for [p]: facts a model can write them from, or flashcards.
Future<bool> _hasFacts(GuidedStepRequest r, QuestionSource s, GuidedPart p, double from, double to) async {
  if (p.unit.manual) return false;
  if (s.model() != null && (await r.planner.factsOf(p.unit, material: r.material(p.id), from: from, to: to)).isNotEmpty) return true;
  return (await _cardsOf(r, p)).isNotEmpty;
}

abstract class _AskingStep extends GuidedStepBuilder {
  final QuestionHub hub;

  _AskingStep(this.hub);

  QuestionSource get source => hub.source;

  List<QuestionSpec> specsOf(GuidedStepRequest r, GuidedPart p);

  @override
  Future<Set<String>> unitsWith(GuidedStepRequest r) async {
    final out = <String>{};
    for (final p in r.parts) {
      for (final spec in specsOf(r, p)) {
        if (await source.kept(spec.key) || await _keptAlso(spec) || await spec.can()) {
          out.add(p.id);
          break;
        }
      }
    }
    return out;
  }

  Future<bool> _keptAlso(QuestionSpec spec) async {
    for (final k in spec.alsoKeys) {
      if (await source.kept(k)) return true;
    }
    return false;
  }

  @override
  void prepare(GuidedStepRequest r) {
    for (final p in r.parts) {
      for (final spec in specsOf(r, p)) {
        hub.start(spec);
      }
    }
  }

  @override
  Widget build(BuildContext context, GuidedStepRequest r) => _QuestionList(step: this, request: r);

  @override
  void dispose() => hub.dispose();
}

/// A few questions before the reading: of today's material (they leave nothing behind: no evidence, no cards) and/or of earlier material (they
/// count). Without a model they are made of the part's flashcards.
class WarmupStep extends _AskingStep {
  WarmupStep(super.hub);

  Future<List<ReviewCard>> _earlierCards(GuidedStepRequest r) => hub.memo('earlier:${[for (final u in r.earlier) u.id].join(',')}', () async {
        final cards = r.cards;
        if (cards == null || r.earlier.isEmpty) return const <ReviewCard>[];
        final sources = {for (final u in r.earlier) u.noteId};
        final all = [for (final c in await cards.all(suspended: false)) if (sources.contains(c.source)) c];
        return pickEarlierCards(all, r.earlier, r.now(), 1000);
      });

  @override
  List<QuestionSpec> specsOf(GuidedStepRequest r, GuidedPart p) {
    final step = r.step;
    final first = r.sessionParts.isEmpty || r.sessionParts.first.id == p.id;
    final sessionParts = math.max(1, r.sessionParts.length);
    return [
      if (step.from != WarmupFrom.earlier)
        QuestionSpec('warm-today-${p.id}', _warmKey(r, p), '${stepName(StepKind.warmup)}: ${p.unit.title}',
            label: step.from == WarmupFrom.both ? tr('Today\'s material') : null,
            counts: false,
            can: () => _hasFacts(r, source, p, 0, 1),
            work: (cancel) async {
              final (today, _) = splitWarmup(step.from, step.count, today: true, earlier: (await _earlierCards(r)).isNotEmpty);
              return makeKeptQuiz(source,
                  key: _warmKey(r, p),
                  name: '${stepName(StepKind.warmup)}: ${p.unit.title}',
                  count: math.max(1, (today / sessionParts).ceil()),
                  facts: () => r.planner.factsOf(p.unit, material: r.material(p.id)),
                  cards: () => _cardsOf(r, p),
                  cancel: cancel,
                  wrongToCards: false);
            }),
      if (step.from != WarmupFrom.today && first)
        QuestionSpec('warm-earlier-${p.id}', _warmKey(r, p, earlier: true), '${stepName(StepKind.warmup)}: ${tr('Earlier material')}',
            label: tr('Earlier material'),
            counts: true,
            can: () async => (await _earlierCards(r)).isNotEmpty,
            work: (cancel) async {
              final candidates = await _earlierCards(r);
              final (_, earlier) = splitWarmup(step.from, step.count, today: true, earlier: candidates.isNotEmpty);
              return makeKeptQuiz(source,
                  key: _warmKey(r, p, earlier: true),
                  name: '${stepName(StepKind.warmup)}: ${tr('Earlier material')}',
                  count: math.max(1, earlier),
                  facts: () async => const [],
                  cards: () async => candidates,
                  cancel: cancel);
            }),
    ];
  }
}

/// The closing questions on each part (of each of its steps, see `GuidedStepRequest.quizzesOf`). With [RoutineStep.again] the questions of the
/// warm-up are in it again. A quiz made for the part's step before (in the session as a list) is taken again.
class QuizStep extends _AskingStep {
  QuizStep(super.hub);

  Future<List<QuizItem>> _warmQuestions(GuidedStepRequest r, GuidedPart p) async {
    final first = r.sessionParts.isEmpty || r.sessionParts.first.id == p.id;
    final out = <QuizItem>[];
    for (final k in [_warmKey(r, p), if (first) _warmKey(r, p, earlier: true)]) {
      await hub.jobOf(k)?.ensure(); // (it is made now if it is not yet: the queue is not waited for)
      final id = await source.quizzes.findByKey(k);
      final saved = id == null ? null : await source.quizzes.load(id);
      out.addAll([for (final q in saved?.questions ?? const <QuizItem>[]) if (askable(q)) q]);
    }
    return out;
  }

  @override
  List<QuestionSpec> specsOf(GuidedStepRequest r, GuidedPart p) {
    final step = r.step;
    final total = math.max(1, [for (final x in r.sessionParts.isEmpty ? r.parts : r.sessionParts) r.quizzesOf(x).length].fold(0, (a, b) => a + b));
    return [
      for (final (i, (from, to)) in r.quizzesOf(p).indexed)
        () {
          final plain = r.quizKey(p.unit, from, to);
          final key = step.again ? '$plain:again' : plain;
          final name = itemText(SessionItem(WorkKind.quiz, unitId: p.id, from: from, to: to, minutes: 0), p.unit);
          return QuestionSpec('quiz-${p.id}${i == 0 ? '' : '-$i'}', key, name,
              counts: true,
              alsoKeys: [plain],
              can: () => _hasFacts(r, source, p, from, to),
              work: (cancel) async {
                final before = await source.quizzes.findByKey(plain);
                if (before != null) return before;
                return makeKeptQuiz(source,
                    key: key,
                    name: name,
                    count: math.max(1, (step.count / total).ceil()),
                    facts: () => r.planner.factsOf(p.unit, material: r.material(p.id), from: from, to: to),
                    cards: () => _cardsOf(r, p),
                    cancel: cancel,
                    extra: step.again ? await _warmQuestions(r, p) : const []);
              });
        }(),
    ];
  }

  @override
  Future<Set<String>> unitsWith(GuidedStepRequest r) async {
    // (a quiz the plan has for a part is offered also when nothing can be made of it now: the step then says so and offers to write it)
    final planned = {for (final i in r.items) if (i.kind == WorkKind.quiz && i.unitId != null) i.unitId!};
    return {...await super.unitsWith(r), for (final p in r.parts) if (planned.contains(p.id) && !p.unit.manual) p.id};
  }
}

class _QuestionList extends StatefulWidget {
  final _AskingStep step;
  final GuidedStepRequest request;

  const _QuestionList({required this.step, required this.request});

  @override
  State<_QuestionList> createState() => _QuestionListState();
}

class _QuestionListState extends State<_QuestionList> {
  final _done = <String>{};
  late List<QuestionSpec> _specs;

  QuestionHub get _hub => widget.step.hub;
  QuestionSource get _source => widget.step.source;

  @override
  void initState() {
    super.initState();
    _specs = [for (final p in widget.request.parts) ...widget.step.specsOf(widget.request, p)];
    for (final s in _specs) {
      _hub.start(s);
    }
  }

  Future<void> _take(QuestionSpec spec, String quizId) async {
    final r = widget.request;
    await r.begin();
    final titles = await _source.noteTitles();
    if (!mounted) return;
    var finished = false;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => QuizRunnerScreen(
        quizzes: _source.quizzes,
        quizId: quizId,
        // (what a warm-up of today's material answers leaves nothing behind: no evidence of what is known, no cards of wrong answers)
        cards: spec.counts ? r.cards : null,
        mastery: spec.counts ? _source.mastery : null,
        noteTitles: titles,
        marker: quizMarker(_source.model()),
        clock: r.clock,
        startAtOnce: true,
        onFinished: () => finished = true,
      ),
    ));
    if (finished && mounted) {
      setState(() => _done.add(spec.id));
      r.asked?.call();
    }
  }

  Future<void> _edit(QuestionSpec spec, String quizId) async {
    final notes = await _source.notes.listNotes();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => QuizEditorScreen(quizzes: _source.quizzes, quizId: quizId, notes: notes)));
    if (mounted) setState(() => _hub.restart(spec)); // (the number of questions may be another)
  }

  Future<void> _write(QuestionSpec spec) async {
    final id = await findQuiz(_source.quizzes, spec.key, empty: true) ?? await _source.quizzes.create(name: spec.name, origin: Quiz.plan, key: spec.key, wrongToCards: spec.counts);
    await _edit(spec, id);
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.request;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      if (r.step.kind == StepKind.warmup && r.step.from != WarmupFrom.earlier) _quiet(context, tr('Warm-up answers leave nothing behind: they are not counted and make no flashcards.')),
      if (r.step.kind == StepKind.quiz && r.step.again) _quiet(context, tr('The warm-up questions are asked again in it.')),
      for (final spec in _specs) _tile(context, spec),
    ]);
  }

  Widget _quiet(BuildContext context, String text) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Text.verbatim(text, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)));

  Widget _tile(BuildContext context, QuestionSpec spec) {
    final job = _hub.jobOf(spec.key)!;
    final theme = Theme.of(context);
    return Card(
      key: ValueKey('guided-ask-${spec.id}'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: ValueListenableBuilder<JobState>(
          valueListenable: job,
          builder: (context, state, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.verbatim(spec.name, style: theme.textTheme.titleMedium),
            if (spec.label != null) Text.verbatim(spec.label!, style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 8),
            ..._body(context, spec, job, state),
          ]),
        ),
      ),
    );
  }

  List<Widget> _body(BuildContext context, QuestionSpec spec, QuestionJob job, JobState state) {
    final scheme = Theme.of(context).colorScheme;
    final id = spec.id;
    Widget buttons(List<Widget> children) => Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: children);
    switch (state.phase) {
      case JobPhase.working:
        return [
          buttons([
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
            Text('Writing the questions...', key: ValueKey('guided-working-$id')),
            TextButton(key: ValueKey('guided-stop-$id'), onPressed: job.stop, child: Text('Stop')),
          ]),
        ];
      case JobPhase.ready:
        return [
          Text.verbatim(trCount(state.count, '{n} question is ready.', '{n} questions are ready.'), key: ValueKey('guided-ready-$id')),
          const SizedBox(height: 8),
          buttons([
            FilledButton.icon(
                key: ValueKey('guided-start-$id'),
                onPressed: state.count == 0 ? null : () => _take(spec, state.quizId!),
                icon: const Icon(Symbols.play_arrow),
                label: Text(_done.contains(id) ? 'Again' : 'Start the questions')),
            OutlinedButton.icon(key: ValueKey('guided-edit-$id'), onPressed: () => _edit(spec, state.quizId!), icon: const Icon(Symbols.edit, size: 18), label: Text('Edit questions')),
            if (_done.contains(id)) Icon(Symbols.check_circle, color: scheme.primary, semanticLabel: tr('Done')),
          ]),
        ];
      case JobPhase.none:
        return [
          Text.verbatim(
              _source.model() == null
                  ? tr('There are no questions for this yet. Without an AI model they are made of your flashcards and quizzes; you can also write them yourself.')
                  : tr('There is nothing to make questions of yet: it needs a summary of this part, its flashcards or its facts in a knowledge graph. You can also write them yourself.'),
              key: ValueKey('guided-none-$id')),
          const SizedBox(height: 8),
          buttons([FilledButton.icon(key: ValueKey('guided-write-$id'), onPressed: () => _write(spec), icon: const Icon(Symbols.edit), label: Text('Write questions'))]),
        ];
      case JobPhase.failed:
      case JobPhase.stopped:
        return [
          if (state.error != null) Text.verbatim(state.error!, key: ValueKey('guided-error-$id'), style: TextStyle(color: scheme.error)) else Text('Stopped.'),
          const SizedBox(height: 8),
          buttons([
            FilledButton(key: ValueKey('guided-retry-$id'), onPressed: () => setState(() => _hub.restart(spec)), child: Text('Try again')),
            OutlinedButton(key: ValueKey('guided-write-$id'), onPressed: () => _write(spec), child: Text('Write questions')),
          ]),
        ];
    }
  }
}
