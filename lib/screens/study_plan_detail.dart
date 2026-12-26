import 'dart:async';

import '../style/motion.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../review/kept_graphs.dart';
import '../graph/graph_service.dart';
import '../review/mastery.dart';
import '../review/mastery_service.dart';
import '../review/topic_places.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/study_material.dart';
import '../widgets/paper.dart';
import '../style/platform_dialog.dart';
import '../review/study_planner.dart';
import '../review/study_schedule.dart';
import '../review/study_progress.dart';
import 'mastery_widgets.dart';
import '../review/study_edits.dart';
import 'guided_session.dart' show RoutinePicker;
import 'practise.dart';
import 'study_plan_screen.dart';
import 'study_progress_widgets.dart';
import 'study_session_editor.dart';
import 'study_session_screen.dart';
import 'study_summary_page.dart';
import 'study_unit_editor.dart';
import 'study_weeks.dart';

String _clock(BuildContext context, DateTime t) =>
    MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));

String _length(int minutes) => minutes < 90 ? trCount(minutes, '{n} minute', '{n} minutes') : tr('{n} hours', {'n': (minutes / 60).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')});

/// The surfaces of the plan are ruled, not boxed: no ground, a hairline under (or around the top and bottom of) the rows.
Card _flat(BuildContext context, {Key? key, EdgeInsetsGeometry margin = EdgeInsets.zero, bool top = false, bool bottom = false, Color? color, required Widget child}) {
  final line = BorderSide(color: Theme.of(context).colorScheme.outlineVariant);
  return Card(key: key, elevation: 0, margin: margin, color: color ?? Colors.transparent, clipBehavior: Clip.antiAlias, shape: Border(top: top ? line : BorderSide.none, bottom: bottom ? line : BorderSide.none), child: child);
}

/// A plan as a whole: how far it is, its parts with their progress and summaries, and every session by day (done, missed, to come).
/// Asks whether to delete the plan [entry], and deletes it when the answer is yes. The answer is whether it was deleted.
Future<bool> confirmDeletePlan(BuildContext context, StudyPlanner planner, StudyPlanEntry entry) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => PlatformAlertDialog(
      title: Text.verbatim(tr('Delete the plan "{name}"?', {'name': entry.name})),
      content: Text('The sessions that are still to come are taken off your calendar and your to-dos. What you did stays.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
        FilledButton(key: const ValueKey('study-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: Text('Delete')),
      ],
    ),
  );
  if (ok != true) return false;
  await planner.remove(entry.id);
  return true;
}

class StudyPlanDetail extends StatefulWidget {
  final StudyPlanner planner;
  final String planId;
  final DateTime Function()? clock;
  final OpenNoteAt? onOpenNoteAt;
  final CardRepository? cards;

  /// What is known (the planner's own when null).
  final MasteryService? mastery;

  /// The kept graphs, to list the topics inside a part; null: no topics are shown (the graph is off).
  final GraphService? graphs;

  /// Opens the graph at a part of this plan (the plan, the part and the graph that covers it); null: no "Show in graph".
  final void Function(String planId, String unitId, int graphId)? onShowInGraph;

  /// The graph that is the default one (the one in front last); null: none. It wins a tie between graphs that cover a part equally well.
  final int? Function()? defaultGraphId;

  /// Set when the page is shown inside a tab: the back button then calls this instead of closing a page.
  final VoidCallback? onBack;

  const StudyPlanDetail({super.key, required this.planner, required this.planId, this.clock, this.onOpenNoteAt, this.cards, this.mastery, this.graphs, this.onShowInGraph, this.defaultGraphId, this.onBack});

  @override
  State<StudyPlanDetail> createState() => _StudyPlanDetailState();
}

enum _Tab { overview, parts, sessions }

class _StudyPlanDetailState extends State<StudyPlanDetail> {
  _Tab _tab = _Tab.overview;
  final _weeks = WeekState();

  StudyPlanner get planner => widget.planner;
  String get planId => widget.planId;
  DateTime Function()? get clock => widget.clock;
  OpenNoteAt? get onOpenNoteAt => widget.onOpenNoteAt;
  CardRepository? get cards => widget.cards;
  MasteryService? get _mastery => widget.mastery ?? planner.mastery;
  MasteryIndex get _index => _mastery?.index ?? planner.masteryIndex;

  /// The kept graphs of facts and notes that could be read, with which topic has what in it.
  List<KeptGraph> _graphs = const [];

  /// The names of the notes, read when the parts of more than one are shown.
  Map<String, String> _noteTitles = const {};
  bool _readingTitles = false;

  Future<void> _readTitles() async {
    final repository = planner.noteRepository;
    if (repository == null || _readingTitles) return;
    _readingTitles = true;
    final notes = await repository.listNotes();
    if (mounted) setState(() => _noteTitles = {for (final n in notes) n.id: n.shownTitle});
  }

  /// The time of each note's parts together, to be changed for all of them at once.
  List<Widget> _noteTimes(StudyPlanEntry e, List<StudyUnit> parts) {
    final ids = {for (final u in parts) if (!u.manual) u.noteId};
    if (ids.length > 1) unawaited(_readTitles());
    return [
      for (final id in ids)
        NoteTimeButton(
          key: ValueKey('plan-note-time-$id'),
          units: [for (final u in e.units) if (u.noteId == id) u],
          title: ids.length > 1 ? _noteTitles[id] : null,
          fresh: () => planner.unitsOf(id, perPage: e.minutesPerPage, skipNonImportant: e.skipNonImportant),
          onTotal: (total) => _changeAll(
              e, totalTimeEdits([for (final u in e.units) if (u.noteId == id) u], total, at: (clock ?? DateTime.now)().millisecondsSinceEpoch, newKey: NoteRepository.newId)),
        ),
    ];
  }

  KeptGraphs? _keptGraphs;

  @override
  void initState() {
    super.initState();
    final service = widget.graphs;
    if (service == null) return;
    final kept = _keptGraphs = KeptGraphs.of(service);
    if (kept.loaded) _graphs = kept.graphs;
    kept.addListener(_keptChanged);
    unawaited(kept.reload().then((_) => _keptChanged()));
  }

  void _keptChanged() {
    final kept = _keptGraphs;
    if (mounted && kept != null && !identical(kept.graphs, _graphs)) setState(() => _graphs = kept.graphs);
  }

  @override
  void dispose() {
    _keptGraphs?.removeListener(_keptChanged);
    super.dispose();
  }

  /// Makes [edit] and shows the plan as it would be: nothing is written before that is approved.
  Future<void> _change(StudyPlanEntry e, UnitEdit? edit) async {
    if (edit != null) await _changeAll(e, [edit]);
  }

  Future<void> _changeAll(StudyPlanEntry e, List<UnitEdit> edits) async {
    if (!mounted) return;
    final next = edits.fold(e, applyEdit);
    if (identical(next, e)) return;
    final navigator = Navigator.of(context);
    final proposal = await planner.propose(next);
    if (!navigator.mounted) return;
    await navigator.push<bool>(MaterialPageRoute(builder: (_) => StudyProposalPage(planner: planner, proposal: proposal, unsaved: true, clock: clock)));
  }

  Future<void> _editSession(StudyPlanEntry e, [BookedSession? was]) async {
    final taken = {for (final s in e.sessions) if (!identical(s, was)) s.key};
    await _change(e, await editStudySessionByHand(context, e, was: was, taken: taken, clock: clock));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([planner, ?_mastery]),
        builder: (context, _) {
          final e = planner.plans.where((p) => p.id == planId).firstOrNull;
          if (e == null) return Scaffold(appBar: AppBar(leading: widget.onBack == null ? null : BackButton(onPressed: widget.onBack)), body: const SizedBox());
          return _body(context, e);
        },
      );

  Widget _body(BuildContext context, StudyPlanEntry e) {
    final now = (clock ?? DateTime.now)();
    final days = DateTime(e.exam.year, e.exam.month, e.exam.day).difference(DateTime(now.year, now.month, now.day)).inDays;
    final progress = PlanProgress.of(e, now, current: planner.current()?.plan.id == e.id ? planner.current()!.session : null, index: _index);
    final curve = PlanProgress.curve(e, now);
    final sessions = [...e.sessions]..sort((a, b) => a.session.start.compareTo(b.session.start));
    final done = sessions.where((s) => s.credited).length;
    final left = sessions.where((s) => !s.credited && s.session.end.isAfter(now)).fold<int>(0, (n, s) => n + s.session.minutes);
    final parts = e.units.where((u) => u.included).toList();
    final today = DateTime(now.year, now.month, now.day);
    return Scaffold(
      appBar: AppBar(
        leading: widget.onBack == null ? null : BackButton(onPressed: widget.onBack),
        title: Text.verbatim(e.name),
        actions: [
          IconButton(
            key: ValueKey('plan-delete-${e.id}'),
            tooltip: tr('Delete the plan'),
            icon: const Icon(Symbols.delete),
            onPressed: () async {
              if (!await confirmDeletePlan(context, planner, e) || !context.mounted) return;
              final back = widget.onBack;
              back != null ? back() : Navigator.maybePop(context);
            },
          ),
        ],
      ),
      body: ListView(key: const ValueKey('plan-detail'), padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
        if (progress.next != null) _nextUp(context, e, progress.next!, now),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<_Tab>(
            key: const ValueKey('plan-tabs'),
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: _Tab.overview, label: Text('Overview', key: const ValueKey('plan-tab-overview')), icon: const Icon(Symbols.insights)),
              ButtonSegment(value: _Tab.parts, label: Text.verbatim('${tr('Parts')} (${parts.length})', key: const ValueKey('plan-tab-parts')), icon: const Icon(Symbols.view_agenda)),
              ButtonSegment(value: _Tab.sessions, label: Text.verbatim('${tr('Sessions')} (${sessions.length})', key: const ValueKey('plan-tab-sessions')), icon: const Icon(Symbols.event_note)),
            ],
            selected: {_tab},
            onSelectionChanged: (v) => setState(() => _tab = v.first),
          ),
        ),
        const SizedBox(height: 12),
        FadeOnChange(token: _tab, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_tab == _Tab.overview) ...[
          _hero(context, e, progress, days, done, sessions.length, left, now),
          if (parts.isNotEmpty) _standing(context, e, parts),
          if (parts.isNotEmpty) _focus(context, e, parts),
          _today(context, e, sessions, now, today),
          Padding(padding: const EdgeInsets.only(top: 20), child: RoutinePicker(routines: planner.routines, value: e.routine, onChanged: (v) => planner.setRoutine(e.id, v))),
          if (sessions.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 16), child: WeekStrip(sessions: sessions, today: today)),
          if (curve.length > 1)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: _flat(
                context,
                child: Padding(padding: const EdgeInsets.fromLTRB(0, 12, 0, 8), child: ProgressDiagram(points: curve, today: today, exam: DateTime(e.exam.year, e.exam.month, e.exam.day), workAt: (d) => workAround(e, now, d))),
              ),
            ),
          if (sessions.isEmpty) Padding(padding: const EdgeInsets.only(top: 16), child: Text('There are no sessions yet. Approve the plan to get them.', key: const ValueKey('plan-detail-no-sessions'))),
        ],
        if (_tab == _Tab.parts) ...[
          EditPartsButton(planner: planner, plan: e, clock: clock),
          if (parts.isEmpty) Text('This plan has no parts: it goes by the flashcards.'),
          ..._noteTimes(e, parts),
          for (final u in parts) _part(context, e, u),
        ],
        if (_tab == _Tab.sessions) ...[
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(key: const ValueKey('plan-add-session'), onPressed: () => _editSession(e), icon: const Icon(Symbols.add), label: Text('Add a session')),
          ),
          if (sessions.isEmpty) Text('There are no sessions yet. Approve the plan to get them.'),
          WeekSessions(state: _weeks, now: now, entries: [for (final s in sessions) _sessionEntry(context, e, s, now)]),
          BlockedTimes(plan: e, now: now, onChange: (edit) => _change(e, edit)),
        ],
        ])),
      ]),
    );
  }

  Widget _hero(BuildContext context, StudyPlanEntry e, PlanProgress progress, int days, int done, int all, int left, DateTime now) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l = MaterialLocalizations.of(context);
    final studied = studiedMinutes(e);
    final color = switch (progress.pace) { PlanPace.behind => scheme.tertiary, _ => scheme.primary };
    final facts = [
      tr('{done} of {all} sessions done', {'done': done, 'all': all}),
      if (studied > 0) tr('{time} studied', {'time': _length(studied)}),
      tr('{time} still to study', {'time': _length(left)}),
    ];
    return _flat(
      context,
      key: const ValueKey('plan-progress'),
      bottom: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 8, 0, 20),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          if (progress.hasParts) ...[ReadinessRing(value: progress.readiness, marker: progress.planned, color: color), const SizedBox(width: 16)],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.verbatim(days == 0 ? tr('The exam is today') : trCount(days, '{n} day to go', '{n} days to go'), style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w300)),
              Text.verbatim(l.formatFullDate(e.exam), style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              if (progress.hasParts)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(children: [
                    Flexible(child: Text.verbatim(PlanProgressBlock.paceText(progress), key: const ValueKey('plan-pace'), style: theme.textTheme.bodyMedium?.copyWith(color: color, fontWeight: FontWeight.w500))),
                  ]),
                ),
              if (progress.hasParts)
                Text.verbatim(
                  progress.recallAtExam == null
                      ? tr('Covered {c} % · no tests yet', {'c': (progress.covered * 100).round()})
                      : tr('Covered {c} % · recall on exam day {r} %', {'c': (progress.covered * 100).round(), 'r': (progress.recallAtExam! * 100).round()}),
                  key: const ValueKey('plan-recall'),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              const SizedBox(height: 6),
              Text.verbatim(facts.join('  ·  '), style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _section(BuildContext context, String title, {Widget? trailing}) => Padding(
        padding: const EdgeInsets.only(top: 28, bottom: 10),
        child: Row(children: [
          Expanded(child: Text.verbatim(title, style: PaperSection.style(context))),
          ?trailing,
        ]),
      );

  /// How many parts are not started, being learnt, learnt but to go over, and done: one bar split in four, with the counts below it.
  Widget _standing(BuildContext context, StudyPlanEntry e, List<StudyUnit> parts) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final count = {for (final s in PartStanding.values) s: parts.where((u) => partStanding(e.progress[u.id]) == s).length};
    final colors = {
      PartStanding.notStarted: scheme.surfaceContainerHighest,
      PartStanding.learning: scheme.primary.withValues(alpha: 0.35),
      PartStanding.toGoOver: scheme.primary.withValues(alpha: 0.65),
      PartStanding.done: scheme.primary,
    };
    final names = {
      PartStanding.notStarted: tr('Not started'),
      PartStanding.learning: tr('Learning'),
      PartStanding.toGoOver: tr('To go over'),
      PartStanding.done: tr('Done'),
    };
    return Column(key: const ValueKey('plan-standing'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      _section(context, tr('Where the parts stand')),
      ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: SizedBox(
          height: 4,
          child: Row(children: [
            for (final s in PartStanding.values.reversed)
              if (count[s]! > 0) Expanded(flex: count[s]!, child: Container(color: colors[s])),
          ]),
        ),
      ),
      const SizedBox(height: 10),
      Wrap(spacing: 20, runSpacing: 4, children: [
        for (final s in PartStanding.values.reversed)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: colors[s], shape: BoxShape.circle, border: s == PartStanding.notStarted ? Border.all(color: scheme.outlineVariant) : null)),
            const SizedBox(width: 6),
            Text.verbatim('${names[s]} (${count[s]})', style: theme.textTheme.bodySmall),
          ]),
      ]),
    ]);
  }

  /// The parts that need the most work, each with how far it is; a tap opens the parts.
  Widget _focus(BuildContext context, StudyPlanEntry e, List<StudyUnit> parts) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final focus = focusParts(e);
    if (focus.isEmpty) {
      return Column(key: const ValueKey('plan-focus'), crossAxisAlignment: CrossAxisAlignment.start, children: [
        _section(context, tr('Focus on these')),
        Row(children: [Icon(Symbols.emoji_events, color: scheme.primary), const SizedBox(width: 8), Expanded(child: Text('Every part is learnt and gone over.'))]),
      ]);
    }
    final names = {
      PartStanding.notStarted: tr('Not started'),
      PartStanding.learning: tr('Learning'),
      PartStanding.toGoOver: tr('To go over'),
      PartStanding.done: tr('Done'),
    };
    return Column(key: const ValueKey('plan-focus'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      _section(context, tr('Focus on these'), trailing: TextButton(onPressed: () => setState(() => _tab = _Tab.parts), child: Text('All parts'))),
      _flat(
        context,
        top: true,
        bottom: true,
        child: Column(children: [
          for (final (i, u) in focus.indexed) ...[
            if (i > 0) const Divider(height: 1),
            InkWell(
              onTap: () => setState(() => _tab = _Tab.parts),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text.verbatim(u.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge)),
                    Text.verbatim(names[partStanding(e.progress[u.id])]!, style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ]),
                  const SizedBox(height: 6),
                  LayeredBar(value: e.progress[u.id]?.reviewed ?? 0, behind: e.progress[u.id]?.learned ?? 0, height: 3),
                ]),
              ),
            ),
          ],
        ]),
      ),
    ]);
  }

  /// What is on today.
  Widget _today(BuildContext context, StudyPlanEntry e, List<BookedSession> sessions, DateTime now, DateTime today) {
    final mine = [for (final s in sessions) if (!s.gone && (!s.skipped || s.credited) && DateUtils.isSameDay(s.session.start, today)) s];
    if (mine.isEmpty) return const SizedBox();
    return Column(key: const ValueKey('plan-today'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      _section(context, tr('Today')),
      for (final s in mine) _session(context, e, s, now),
    ]);
  }

  Widget _nextUp(BuildContext context, StudyPlanEntry e, BookedSession s, DateTime now) {
    final theme = Theme.of(context);
    final l = MaterialLocalizations.of(context);
    final scheme = theme.colorScheme;
    final running = planner.running?.key == s.key && planner.running?.planId == e.id;
    return Card(
      key: const ValueKey('plan-next-up'),
      elevation: 0,
      color: scheme.primaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 12, 12),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(running ? 'Studying now' : 'Next up', style: theme.textTheme.labelLarge?.copyWith(color: scheme.onPrimaryContainer)),
              Text.verbatim(s.title, style: theme.textTheme.titleMedium?.copyWith(color: scheme.onPrimaryContainer)),
              Text.verbatim('${l.formatMediumDate(s.session.start)}, ${_clock(context, s.session.start)} · ${_length(s.session.minutes)}', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onPrimaryContainer)),
            ]),
          ),
          FilledButton(
            key: const ValueKey('plan-next-start'),
            onPressed: () => openStudySession(context, planner, e.id, s.key, cards: cards, onOpenNoteAt: onOpenNoteAt, clock: clock),
            child: Text(running ? 'Go on' : 'Start the session'),
          ),
        ]),
      ),
    );
  }

  Widget _partSessions(BuildContext context, StudyPlanEntry e, StudyUnit u) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l = MaterialLocalizations.of(context);
    final rows = <(BookedSession, Set<WorkKind>)>[
      for (final s in [...e.sessions]..sort((a, b) => a.session.start.compareTo(b.session.start)))
        if (!s.gone && (!s.skipped || s.credited))
          if (s.session.items.where((i) => i.unitId == u.id).map((i) => i.kind).toSet() case final kinds when kinds.isNotEmpty) (s, kinds),
    ];
    if (rows.isEmpty) return const SizedBox();
    String kind(WorkKind k) => switch (k) {
          WorkKind.learn => tr('Learn'),
          WorkKind.review => tr('Go over'),
          WorkKind.quiz => tr('Quiz'),
          WorkKind.mistakes => tr('Mistakes'),
          _ => '',
        };
    return Padding(
      key: ValueKey('plan-part-sessions-${u.id}'),
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(spacing: 6, runSpacing: 4, children: [
        for (final (s, kinds) in rows)
          ActionChip(
            key: ValueKey('plan-part-session-${u.id}-${s.key}'),
            visualDensity: VisualDensity.compact,
            avatar: Icon(s.credited ? Symbols.check_circle : Symbols.schedule, size: 16, color: s.credited ? scheme.primary : scheme.outline),
            label: Text.verbatim('${l.formatShortDate(s.session.start)}, ${_clock(context, s.session.start)} · ${kinds.map(kind).where((k) => k.isNotEmpty).join(', ')}', style: theme.textTheme.labelSmall),
            onPressed: () => openStudySession(context, planner, e.id, s.key, cards: cards, onOpenNoteAt: onOpenNoteAt, clock: clock),
          ),
      ]),
    );
  }

  /// How well a part is known: a bar of its recall on the day of the exam (grey when nothing was tried there), a mark when it is weak or
  /// fading, the topics of the graph inside it with theirs, and the buttons to practise it and to see it in the graph.
  Widget _partRecall(BuildContext context, StudyPlanEntry e, StudyUnit u) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final now = (clock ?? DateTime.now)();
    final examDay = DateTime(e.exam.year, e.exam.month, e.exam.day);
    final today = _index.forUnit(u, now), atExam = _index.forUnit(u, examDay);
    final mark = today.isWeak || atExam.isWeak ? tr('Weak') : (isFading(today, atExam) ? tr('Fading') : null);
    final covering = bestGraphFor(_graphs, u, preferred: widget.defaultGraphId?.call());
    final canQuizHere = planner.facts?.canQuiz ?? false;
    return Padding(
      key: ValueKey('plan-part-recall-$planId-${u.id}'),
      padding: const EdgeInsets.only(top: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        RecallBar(recall: atExam.recall),
        const SizedBox(height: 2),
        Text.verbatim(
          [atExam.recall == null ? tr('Not tested yet') : tr('Recall on exam day {r} %', {'r': (atExam.recall! * 100).round()}), ?mark].join(' · '),
          key: ValueKey('plan-part-recall-text-${u.id}'),
          style: theme.textTheme.labelSmall?.copyWith(color: mark == null ? null : recallColor(atExam.recall ?? today.recall, scheme, theme.brightness)),
        ),
        if (covering != null)
          for (final g in [covering])
            for (final c in g.places.topicsIn(u).take(6))
            if (g.graph.clusters.where((x) => x.id == c).firstOrNull case final topic?)
              Padding(
                key: ValueKey('plan-part-topic-${u.id}-${g.id}-$c'),
                padding: const EdgeInsets.only(top: 2),
                child: Row(children: [
                  Container(width: 8, height: 8, decoration: BoxDecoration(color: recallColor(_index.forTopic(g.graph, c, examDay).recall, scheme, theme.brightness), shape: BoxShape.circle)),
                  const SizedBox(width: 6),
                  Expanded(child: Text.verbatim(topic.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall)),
                  const SizedBox(width: 8),
                  Text.verbatim(
                    _index.forTopic(g.graph, c, examDay).recall == null ? tr('Not tested yet') : recallPercent(_index.forTopic(g.graph, c, examDay).recall!),
                    style: theme.textTheme.labelSmall,
                  ),
                ]),
              ),
        if (cards != null || canQuizHere || (widget.onShowInGraph != null && covering != null))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(spacing: 8, children: [
              if (cards != null)
                OutlinedButton(
                  key: ValueKey('plan-part-practise-${u.id}'),
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => practiseUnit(context, planner: planner, plan: e, unit: u, index: _index, cards: cards, clock: clock),
                  child: Text('Practise'),
                ),
              if (planner.facts?.canQuiz ?? false)
                OutlinedButton(
                  key: ValueKey('plan-part-quiz-${u.id}'),
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => quizUnit(context, planner: planner, plan: e, unit: u, cards: cards),
                  child: Text('Quiz'),
                ),
              if (widget.onShowInGraph != null && covering != null)
                OutlinedButton(
                  key: ValueKey('plan-part-graph-${u.id}'),
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => widget.onShowInGraph!(e.id, u.id, covering.id),
                  child: Text('Show in graph'),
                ),
            ]),
          ),
      ]),
    );
  }

  Widget _part(BuildContext context, StudyPlanEntry e, StudyUnit u) {
    final theme = Theme.of(context);
    final p = e.progress[u.id];
    final points = e.material[u.id]?.points ?? const <String>[];
    final difficulty = switch (u.difficulty) { Difficulty.easy => tr('Easy'), Difficulty.medium => tr('Medium'), Difficulty.hard => tr('Hard') };
    return _flat(
      context,
      key: ValueKey('plan-part-${u.id}'),
      bottom: true,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(0, 10, 4, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.verbatim(u.title, style: theme.textTheme.bodyLarge),
              Text.verbatim([if (u.hasPages) pagesTitle(u.fromPage!, u.toPage!), _length(u.learnMinutes), difficulty].join(' · '), style: theme.textTheme.bodySmall),
              const SizedBox(height: 4),
              LayeredBar(value: (p?.reviewed ?? 0).clamp(0.0, p?.learned ?? 0), behind: p?.learned ?? 0, height: 6),
              const SizedBox(height: 2),
              Text.verbatim(
                p == null || p.learned == 0
                    ? tr('Not started')
                    : p.reviewed >= 0.99
                        ? tr('Learnt and gone over')
                        : p.learned >= 0.99
                            ? tr('Learnt, to be gone over')
                            : tr('{n} % learnt', {'n': (p.learned * 100).round()}),
                style: theme.textTheme.labelSmall,
              ),
              if (!u.manual) _partRecall(context, e, u),
              _partSessions(context, e, u),
            ]),
          ),
          IconButton(
            key: ValueKey('plan-summary-${u.id}'),
            tooltip: points.isEmpty ? tr('Write a summary') : tr('Read the summary'),
            icon: Icon(points.isEmpty ? Symbols.edit_note : Symbols.summarize),
            onPressed: () => points.isEmpty
                ? editStudySummary(context, planner, e.id, u.id)
                : Navigator.push(context, MaterialPageRoute<void>(builder: (_) => StudySummaryPage(planner: planner, planId: e.id, unitId: u.id))),
          ),
          if (onOpenNoteAt != null && !u.manual)
            IconButton(
              tooltip: tr('Open the note'),
              icon: const Icon(Symbols.open_in_new),
              onPressed: () {
                Navigator.popUntil(context, (r) => r.isFirst);
                onOpenNoteAt!(u.noteId, u.fromPage);
              },
            ),
        ]),
      ),
    );
  }

  /// How a session stands: the mark, the words and the colour.
  (IconData, String, Color) _state(BuildContext context, BookedSession s, DateTime now) {
    final scheme = Theme.of(context).colorScheme;
    return s.credited
        ? (Symbols.check_circle, tr('Done'), scheme.primary)
        : s.gone
            ? (Symbols.event_busy, tr('Deleted in the calendar'), scheme.outline)
            : s.unfinished
                ? (Symbols.timelapse, tr('Work left undone'), scheme.tertiary)
                : s.session.end.isBefore(now)
                    ? (Symbols.error_outline, tr('Not ticked off'), scheme.error)
                    : (Symbols.schedule, tr('To come'), scheme.outline);
  }

  Widget _sessionMenu(StudyPlanEntry e, BookedSession s, DateTime now) => PopupMenuButton<String>(
        key: ValueKey('plan-session-menu-${s.key}'),
        tooltip: tr('More'),
        onSelected: (v) => v == 'change' ? _editSession(e, s) : _change(e, UnitEdit.drop(NoteRepository.newId(), now.millisecondsSinceEpoch, s)),
        itemBuilder: (_) => [
          PopupMenuItem(key: const ValueKey('session-change'), value: 'change', child: Text('Change the session')),
          PopupMenuItem(key: const ValueKey('session-remove'), value: 'remove', child: Text('Remove')),
        ],
      );

  /// A session in the list of weeks (the "Sessions" tab).
  WeekEntry _sessionEntry(BuildContext context, StudyPlanEntry e, BookedSession s, DateTime now) {
    final theme = Theme.of(context);
    final state = _state(context, s, now);
    return WeekEntry(
      id: s.key,
      start: s.session.start,
      minutes: s.gone ? null : s.session.minutes,
      build: (open, toggle) => _flat(
        context,
        key: ValueKey('plan-session-${s.key}'),
        bottom: true,
        child: SessionLine(
          start: s.session.start,
          minutes: s.session.minutes,
          items: [for (final i in s.session.items) itemText(i, i.unitId == null ? null : e.unit(i.unitId!))],
          lead: switch (leadItemOf(s.session)) {
            final i? => itemText(i, i.unitId == null ? null : e.unit(i.unitId!)),
            null => null,
          },
          open: open,
          onTap: toggle,
          leading: Tooltip(message: state.$2, child: Icon(state.$1, size: 20, color: state.$3, semanticLabel: state.$2)),
          marks: [if (open) Text.verbatim(state.$2, style: theme.textTheme.labelSmall)],
          actions: [
            if (!s.gone)
              TextButton.icon(
                key: ValueKey('plan-session-open-${s.key}'),
                onPressed: () => openStudySession(context, planner, e.id, s.key, cards: cards, onOpenNoteAt: onOpenNoteAt, clock: clock),
                icon: const Icon(Symbols.play_circle),
                label: Text('Open the session'),
              ),
            if (canChangeSession(s, now)) _sessionMenu(e, s, now),
          ],
        ),
      ),
    );
  }

  Widget _session(BuildContext context, StudyPlanEntry e, BookedSession s, DateTime now) {
    final theme = Theme.of(context);
    final state = _state(context, s, now);
    return _flat(
      context,
      key: ValueKey('plan-session-${s.key}'),
      bottom: true,
      child: InkWell(
        onTap: s.gone ? null : () => openStudySession(context, planner, e.id, s.key, cards: cards, onOpenNoteAt: onOpenNoteAt, clock: clock),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 10, 0, 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsetsDirectional.only(top: 2, end: 10), child: Icon(state.$1, size: 20, color: state.$3)),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim('${_clock(context, s.session.start)}-${_clock(context, s.session.end)} · ${state.$2}', style: theme.textTheme.labelLarge),
                for (final i in s.session.items) Text.verbatim('• ${itemText(i, i.unitId == null ? null : e.unit(i.unitId!))}', style: theme.textTheme.bodyMedium),
              ]),
            ),
            if (canChangeSession(s, now)) _sessionMenu(e, s, now),
          ]),
        ),
      ),
    );
  }
}
