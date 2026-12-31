/// The checklist of a job, followed live, and the rows of single things an answer made. It needs only the runner, the job and a few
/// callbacks, so it can be shown in a chat and in a dialog alike.
library;

import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/note_agent.dart' show ChatMade;
import '../ai/study_makers.dart';
import '../jobs/job.dart';
import '../jobs/job_runner.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/job_colors.dart';

/// What a thing is called once it is there (or while it is only planned).
String madeName(MakerKind kind, {Made? made}) => switch (kind) {
      MakerKind.weak => tr('Weak places'),
      MakerKind.guide => tr('Study guide'),
      MakerKind.summary => tr('Summary'),
      MakerKind.cards => made == null || made.count == 0 ? tr('Flashcards') : trCount(made.count, '{n} flashcard', '{n} flashcards'),
      MakerKind.quiz => tr('Quiz'),
      MakerKind.exam => tr('Practice exam'),
      MakerKind.sessions => made == null ? tr('Study sessions') : trCount(made.count, '{n} study session proposed', '{n} study sessions proposed'),
    };

String _doing(MakerKind kind) => switch (kind) {
      MakerKind.weak => tr('Finding your weak places'),
      MakerKind.guide => tr('Writing a study guide'),
      MakerKind.summary => tr('Writing a summary'),
      MakerKind.cards => tr('Making flashcards'),
      MakerKind.quiz => tr('Making a quiz'),
      MakerKind.exam => tr('Making a practice exam'),
      MakerKind.sessions => tr('Proposing study sessions'),
    };

/// The name of step [step] as it stands. A job the model planned keeps the model's words.
String jobStepTitle(StudyJob job, JobStep step) {
  if (job.kind == JobKind.asked && step.label.isNotEmpty) return step.label;
  if (step.state == JobStepState.running) return _doing(step.call.kind);
  if (step.state == JobStepState.done && step.call.kind == MakerKind.sessions) return tr('Study sessions approved');
  return madeName(step.call.kind, made: step.made);
}

/// What is said of a finished thing under its name. [names]: the notes of it that may be named.
String? madeDetail(MakerKind kind, Made made, {List<String> names = const [], int? minutes}) => switch (kind) {
      MakerKind.weak => made.count == 0 ? tr('Nothing weak found') : (names.isEmpty ? null : names.join(', ')),
      MakerKind.cards => made.count == 0 ? tr('The cards were there already') : tr('First ones are due today'),
      MakerKind.quiz => trCount(made.count, '{n} question', '{n} questions'),
      MakerKind.exam => '${trCount(made.count, '{n} question', '{n} questions')}${minutes == null ? '' : ', ${tr('{n} min', {'n': minutes})}'}',
      MakerKind.guide || MakerKind.summary => made.madeIds.isEmpty ? tr('There was one already; it was kept') : null,
      MakerKind.sessions => tr('Not in your calendar yet'),
    };

/// The word of the thing's button: a quiz or exam is started, the others opened.
String openWord(MakerKind kind) => kind == MakerKind.quiz || kind == MakerKind.exam ? tr('Start') : tr('Open');

MakerKind makerOf(Made made) => switch (made.kind) {
      MadeKind.quiz => MakerKind.quiz,
      MadeKind.exam => MakerKind.exam,
      MadeKind.cards => MakerKind.cards,
      // (its own mark says which; the title does for one that was there already)
      MadeKind.text => made.madeIds.any((m) => m.startsWith('ai:summary@')) || (!made.madeIds.any((m) => m.startsWith('ai:')) && made.title.startsWith(tr('Summary'))) ? MakerKind.summary : MakerKind.guide,
      MadeKind.weak => MakerKind.weak,
      MadeKind.sessions => MakerKind.sessions,
    };

/// One line of a checklist: its sign, name, detail and at most a few actions. [state] is the sign in words, for a screen reader.
class JobRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String state;
  final String name;
  final String? detail;
  final bool quiet;
  final List<Widget> actions;

  const JobRow({super.key, required this.icon, required this.color, required this.state, required this.name, this.detail, this.quiet = false, this.actions = const []});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return DecoratedBox(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant))),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: LayoutBuilder(builder: (context, box) {
          // (with large text or in a narrow panel the buttons go under the words)
          final below = MediaQuery.textScalerOf(context).scale(14) > 18 || box.maxWidth < 300;
          final buttons = actions.isEmpty ? null : Wrap(children: actions);
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  MergeSemantics(
                    child: Row(children: [
                      Icon(icon, size: 20, color: color, semanticLabel: state),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text.verbatim(name, style: theme.textTheme.bodyMedium?.copyWith(color: quiet ? muted : null)),
                          if (detail != null && detail!.isNotEmpty) Text.verbatim(detail!, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
                        ]),
                      ),
                    ]),
                  ),
                  if (below && buttons != null) Padding(padding: const EdgeInsetsDirectional.only(start: 24), child: buttons),
                ]),
              ),
              if (!below && buttons != null) buttons,
            ]),
          );
        }),
      ),
    );
  }
}

/// A small action of a row.
Widget jobAction(String label, VoidCallback onPressed, {Key? key}) => TextButton(
      key: key,
      style: TextButton.styleFrom(minimumSize: const Size(44, 40), padding: const EdgeInsets.symmetric(horizontal: 8)),
      onPressed: onPressed,
      child: Text.verbatim(label),
    );

class JobCard extends StatefulWidget {
  final JobRunner runner;
  final String jobId;

  /// Opens what a step made, or the sessions it proposed.
  final void Function(Made made, int step) onOpen;

  /// The titles of the notes that may be named now; null: none are named.
  final Future<List<String>> Function(Set<String> ids)? names;

  /// Fires when a note was locked or opened: the names are asked again.
  final Stream<void>? locks;

  /// Whether what a step reads is sent off the device.
  final bool sends;

  const JobCard({super.key, required this.runner, required this.jobId, required this.onOpen, this.names, this.locks, this.sends = true});

  static final _shown = <State<JobCard>>{};

  /// Whether a checklist of job [id] is in front of the person.
  static bool onScreen(String id) => _shown.any((s) => s.widget.jobId == id && s.mounted && TickerMode.valuesOf(s.context).enabled && (ModalRoute.of(s.context)?.isCurrent ?? true));

  @override
  State<JobCard> createState() => _JobCardState();
}

/// What "Undo all" left of a job: it stays with the job while the app runs, also when the row is built again.
final _left = Expando<JobUndo>();

class _JobCardState extends State<JobCard> {
  bool _ready = false, _undoing = false;
  StreamSubscription<void>? _locks;

  /// The titles of the notes of each step that is weak places, and what they were asked for.
  final _names = <int, List<String>>{};
  final _asked = <int, String>{};

  @override
  void initState() {
    super.initState();
    JobCard._shown.add(this);
    widget.runner.ready.then((_) {
      if (mounted) setState(() => _ready = true);
    });
    _locks = widget.locks?.listen((_) {
      // (a name goes at once; it is asked again)
      setState(() {
        _names.clear();
        _asked.clear();
      });
    });
  }

  @override
  void dispose() {
    JobCard._shown.remove(this);
    _locks?.cancel();
    super.dispose();
  }

  void _lookUp(StudyJob job) {
    final names = widget.names;
    if (names == null) return;
    for (final (i, step) in job.steps.indexed) {
      final made = step.made;
      if (made == null || made.kind != MadeKind.weak) continue;
      final key = (made.noteIds.toList()..sort()).join(' ');
      if (_asked[i] == key) continue;
      _asked[i] = key;
      _names.remove(i);
      names(made.noteIds).then((found) {
        if (mounted && _asked[i] == key) setState(() => _names[i] = found);
      }, onError: (Object _) {});
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.runner, builder: (context, _) => _card(context));

  Widget _card(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final quiet = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final runner = widget.runner, job = runner.job(widget.jobId);
    if (job == null) {
      return _ready ? Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('This job is not kept any more. What it made stays.', key: const ValueKey('job-gone'), style: quiet)) : const SizedBox.shrink();
    }
    _lookUp(job);
    final state = runner.stateOf(job.id);
    final total = job.steps.length;
    final done = job.steps.where((s) => s.state == JobStepState.done || s.state == JobStepState.needsApproval).length;
    final failed = job.steps.where((s) => s.state == JobStepState.failed).length;
    final counted = tr('{done} of {all} done', {'done': done, 'all': total});
    final made = job.steps.where((s) => s.made != null && s.state == JobStepState.done).length;
    final waits = job.steps.any((s) => s.state == JobStepState.needsApproval);
    final sub = switch (state) {
      JobState.running => counted,
      JobState.queued => '${tr('Waits for another job to finish.')} $counted',
      JobState.paused => '${runner.interrupted(job.id) ? tr('Stopped when the app was closed.') : tr('Stopped.')} $counted.',
      JobState.finished => [
          trCount(made, '{n} thing made.', '{n} things made.'),
          if (waits) tr('The study sessions wait for you.'),
          if (failed > 0) trCount(failed, '{n} step failed.', '{n} steps failed.'),
        ].join(' '),
    };
    final running = job.steps.where((s) => s.state == JobStepState.running).firstOrNull;
    final undoable = job.steps.any((s) => s.made != null && s.made!.madeIds.isNotEmpty);
    final left = _left[job];
    return Column(key: ValueKey('job-card-${job.id}'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Divider(height: 1, color: scheme.outlineVariant),
      const SizedBox(height: 14),
      Semantics(header: true, child: Text.verbatim(jobName(job), style: theme.textTheme.titleSmall)),
      // (said aloud when the count or the running step changes, not with every line of progress)
      Semantics(
        liveRegion: true,
        container: true,
        label: running == null ? sub : '$sub. ${jobStepTitle(job, running)}',
        excludeSemantics: true,
        child: Text.verbatim(sub, key: const ValueKey('job-sub'), style: quiet),
      ),
      const SizedBox(height: 12),
      Divider(height: 1, color: scheme.outlineVariant),
      for (final (i, step) in job.steps.indexed) _row(context, job, state, i, step),
      const SizedBox(height: 12),
      if (state == JobState.running || state == JobState.queued) ...[
        Text('This goes on when you leave the note.', style: quiet),
        const SizedBox(height: 8),
        Align(alignment: AlignmentDirectional.centerStart, child: OutlinedButton(key: const ValueKey('job-stop'), onPressed: () => runner.stop(job.id), child: const Text('Stop'))),
      ] else if (state == JobState.paused) ...[
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton(key: const ValueKey('job-go-on'), onPressed: () => runner.resume(job.id), child: const Text('Go on')),
          if (undoable) OutlinedButton(key: const ValueKey('job-undo'), onPressed: _undoing ? null : () => _undo(job), child: const Text('Undo all')),
          OutlinedButton(key: const ValueKey('job-remove'), onPressed: () => runner.dismiss(job.id), child: const Text('Remove')),
        ]),
        const SizedBox(height: 8),
        Text.verbatim(widget.sends ? tr('Nothing is sent to your AI service until you tap Go on.') : tr('Nothing goes on until you tap Go on.'), style: quiet),
      ] else ...[
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (undoable) OutlinedButton(key: const ValueKey('job-undo'), onPressed: _undoing ? null : () => _undo(job), child: const Text('Undo all')),
          if (!undoable) OutlinedButton(key: const ValueKey('job-remove'), onPressed: () => runner.dismiss(job.id), child: const Text('Remove')),
        ]),
        if (undoable) ...[const SizedBox(height: 8), Text('Undo keeps what you have already used, such as reviewed cards.', style: quiet)],
      ],
      if (left != null && left.left.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Semantics(
            liveRegion: true,
            child: Column(key: const ValueKey('job-left'), crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('These stayed:', style: quiet),
              for (final l in left.left) Text.verbatim('${l.name}: ${l.why}', style: quiet),
            ]),
          ),
        ),
      const SizedBox(height: 8),
    ]);
  }

  Future<void> _undo(StudyJob job) async {
    setState(() => _undoing = true);
    final result = await widget.runner.undo(job.id);
    _left[job] = result;
    if (mounted) setState(() => _undoing = false);
  }

  Widget _row(BuildContext context, StudyJob job, JobState state, int i, JobStep step) {
    final scheme = Theme.of(context).colorScheme;
    final made = step.made;
    final (icon, color, word) = switch (step.state) {
      JobStepState.done => (Symbols.check_circle, doneColor(context), tr('Done')),
      JobStepState.running => (Symbols.progress_activity, scheme.primary, tr('Running')),
      JobStepState.needsApproval => (Symbols.calendar_month, waitsForYouColor(context), tr('Waits for you')),
      JobStepState.failed => (Symbols.error, scheme.error, tr('Failed')),
      JobStepState.skipped => (Symbols.remove, scheme.onSurfaceVariant, tr('Left out')),
      JobStepState.waiting => state == JobState.paused
          ? (Symbols.pause_circle, scheme.onSurfaceVariant, tr('Paused'))
          : (Symbols.radio_button_unchecked, scheme.outline, tr('Waiting')),
    };
    final detail = switch (step.state) {
      JobStepState.running => widget.runner.progress,
      JobStepState.failed || JobStepState.skipped => step.problem,
      JobStepState.done || JobStepState.needsApproval => made == null || made.kind == MadeKind.sessions && step.state == JobStepState.done
          ? null
          : madeDetail(step.call.kind, made, names: _names[i] ?? const [], minutes: step.call.minutes),
      JobStepState.waiting => null,
    };
    final action = switch (step.state) {
      JobStepState.failed => jobAction(tr('Try again'), () => widget.runner.retry(job.id, i), key: ValueKey('job-retry-$i')),
      JobStepState.needsApproval when made != null => jobAction(tr('Look at them'), () => widget.onOpen(made, i), key: ValueKey('job-look-$i')),
      JobStepState.done when made != null && made.kind != MadeKind.sessions && !(made.kind == MadeKind.weak && made.count == 0) =>
        jobAction(openWord(step.call.kind), () => widget.onOpen(made, i), key: ValueKey('job-open-$i')),
      _ => null,
    };
    return JobRow(key: ValueKey('job-step-$i'), icon: icon, color: color, state: word, name: jobStepTitle(job, step), detail: detail, quiet: step.state == JobStepState.waiting, actions: [?action]);
  }
}

/// The things an answer made one at a time, each to open and to take back.
class MadeRows extends StatelessWidget {
  final List<ChatMade> made;
  final void Function(ChatMade made) onOpen;
  final void Function(ChatMade made) onUndo;

  const MadeRows({super.key, required this.made, required this.onOpen, required this.onUndo});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Divider(height: 1, color: scheme.outlineVariant),
      for (final (i, m) in made.indexed)
        JobRow(
          key: ValueKey('made-row-$i'),
          icon: m.undone ? Symbols.remove : Symbols.check_circle,
          color: m.undone ? scheme.onSurfaceVariant : doneColor(context),
          state: m.undone ? tr('Undone') : tr('Done'),
          name: m.approved ? tr('Study sessions approved') : madeName(makerOf(m.made), made: m.made),
          detail: m.undone
              ? tr('Undone.')
              : m.undoRefused.isNotEmpty
                  ? m.undoRefused
                  : m.approved
                      ? null
                      : madeDetail(makerOf(m.made), m.made),
          quiet: m.undone,
          // (approved sessions are in the plan: proposing them again could make a second one)
          actions: m.undone || m.approved
              ? const []
              : [
                  jobAction(openWord(makerOf(m.made)), () => onOpen(m), key: ValueKey('made-open-$i')),
                  if (m.made.madeIds.isNotEmpty && m.made.kind != MadeKind.sessions) jobAction(tr('Undo'), () => onUndo(m), key: ValueKey('made-undo-$i')),
                ],
        ),
    ]);
  }
}
