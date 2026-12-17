import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../app_services.dart';
import '../../data/card_repository.dart';
import '../../data/learning_repository.dart';
import '../../data/note_repository.dart';
import '../../graph/graph_service.dart';
import '../../graph/study.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../review/focus.dart';
import '../../review/kept_graphs.dart';
import '../../review/mastery.dart';
import '../../review/mastery_repository.dart';
import '../../review/mastery_service.dart';
import '../../review/routine.dart';
import '../../review/study_planner.dart';
import '../../review/topic_places.dart';
import '../focus_widgets.dart';
import '../graph_study.dart';
import '../mastery_widgets.dart';
import '../practise.dart';
import '../review_view.dart';
import '../routine_editor.dart';
import '../study_now.dart';
import '../study_session_screen.dart';
import '../timetable_screen.dart';
import 'common.dart';

/// What is due today (the study session, the cards) and what is weakest.
class HubTodayTab extends StatefulWidget {
  final NoteRepository repository;
  final HubScope scope;
  final StudyPlanner? planner;
  final CardRepository? cards;
  final MasteryService? mastery;
  final GraphService? graphs;
  final MasteryRepository? masteryLog;
  final OpenNoteAt? onOpenNoteAt;

  /// Opens the weekly review; null: it is not offered here.
  final VoidCallback? onOpenReview;
  final void Function(String planId, String unitId, int graphId)? onShowInGraph;
  final void Function(int graphId, int cluster)? onShowTopicInGraph;
  final int? Function()? defaultGraphId;
  final DateTime Function()? clock;

  const HubTodayTab({super.key, required this.repository, required this.scope, this.planner, this.cards, this.mastery, this.graphs, this.masteryLog, this.onOpenNoteAt, this.onOpenReview, this.onShowInGraph, this.onShowTopicInGraph, this.defaultGraphId, this.clock});

  @override
  State<HubTodayTab> createState() => _HubTodayTabState();
}

class _HubTodayTabState extends State<HubTodayTab> {
  List<HubDeck>? _decks;
  Map<String, DeckInfo> _info = const {};
  StreamSubscription<void>? _sub;

  /// The kept graphs that could be read, with which topic has what in it (for the topics inside plan parts and the weakest topics).
  List<KeptGraph> _kept = const [];
  bool _keptLoaded = false;
  KeptGraphs? _keptGraphs;
  int _graphRuns = 0;

  @override
  void initState() {
    super.initState();
    _sub = widget.cards?.changes.listen((_) => _load());
    _load();
    final service = widget.graphs;
    if (service != null) {
      final kept = _keptGraphs = KeptGraphs.of(service);
      kept.addListener(_keptChanged);
      if (kept.loaded) _kept = kept.graphs;
    }
    unawaited(_loadGraphs());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _keptGraphs?.removeListener(_keptChanged);
    super.dispose();
  }

  void _keptChanged() => unawaited(_loadGraphs(reload: false));

  /// Reads the kept graphs (the shared copy decodes only those that are new or changed).
  Future<void> _loadGraphs({bool reload = true}) async {
    final run = ++_graphRuns;
    final kept = _keptGraphs;
    if (kept != null && reload) await kept.reload();
    if (mounted && run == _graphRuns) {
      setState(() {
        _kept = kept?.graphs ?? const <KeptGraph>[];
        _keptLoaded = true;
      });
    }
  }

  DateTime _now() => (widget.clock ?? DateTime.now)();

  MasteryService? get _mastery => widget.mastery ?? widget.planner?.mastery;

  Future<void> _load() async {
    final cards = widget.cards;
    if (cards == null) return;
    final decks = await loadHubDecks(cards, _now());
    if (mounted) {
      setState(() {
        _decks = decks.decks;
        _info = decks.info;
      });
    }
  }

  Future<void> _review(List<HubDeck> decks) async {
    final here = widget.scope.all ? null : {for (final d in decks) if (widget.scope.hasDeck(d.group, _info[d.group])) d.group};
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: widget.cards!, decks: here, repository: widget.repository, clock: widget.clock)));
    _load();
  }

  @override
  Widget build(BuildContext context) => HubList(children: _today(context));

  List<Widget> _today(BuildContext context) {
    final planner = widget.planner;
    final scope = widget.scope;
    final found = planner?.current();
    final session = found != null && scope.hasPlan(found.plan) ? found : null;
    final decks = scope.loaded || scope.all ? _decks : null;
    final due = decks?.fold<int>(0, (n, d) => scope.hasDeck(d.group, _info[d.group]) ? n + d.due : n) ?? 0;
    final app = AppScope.maybeOf(context);
    return [
      if (app != null && app.timetable != null && scope.all) LectureNowCard(timetable: app.timetable!, repository: widget.repository, navigation: app.navigation, templates: lectureTemplates(app), clock: widget.clock),
      if (planner != null && (scope.all || session != null)) StudySessionCard(planner: planner, cards: widget.cards, onOpenNoteAt: widget.onOpenNoteAt, clock: widget.clock),
      if (AppScope.maybeOf(context)?.focus case final focus?) FocusTodayCard(focus: focus, place: FocusPlace(folderId: scope.courseId), clock: widget.clock),
      if (due > 0)
        Card(
          margin: const EdgeInsets.only(bottom: 16),
          child: ListTile(
            leading: const Icon(Symbols.style),
            title: Text.verbatim(trCount(due, '{n} card to review', '{n} cards to review'), key: const ValueKey('hub-due')),
            trailing: FilledButton.tonal(key: const ValueKey('hub-review-due'), onPressed: () => _review(decks!), child: const Text('Review')),
          ),
        ),
      ..._weakest(context),
      if (widget.onOpenReview != null && scope.all)
        Card(
          key: const ValueKey('hub-week'),
          margin: const EdgeInsets.only(bottom: 16),
          child: ListTile(
            leading: const Icon(Symbols.event_note),
            title: Text('Your week'),
            subtitle: Text('The weekly review: what you wrote, learned and left open this week.'),
            trailing: FilledButton.tonal(key: const ValueKey('hub-weekly-review'), onPressed: widget.onOpenReview, child: Text('Weekly review')),
          ),
        ),
      if (due == 0 && session == null && (widget.cards == null || decks != null)) HubQuiet(tr('Nothing is due today.'), key: const ValueKey('hub-nothing-due')),
      if (planner != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
              key: const ValueKey('hub-study-now'),
              onPressed: () => openStudyNow(context,
                  planner: planner,
                  repository: widget.repository,
                  cards: widget.cards,
                  onOpenNoteAt: widget.onOpenNoteAt,
                  noteIds: scope.all ? const [] : [for (final n in scope.notes) if (scope.hasNote(n.id)) n.id],
                  inScope: scope.hasNote,
                  clock: widget.clock),
              icon: const Icon(Symbols.play_arrow),
              label: Text('Study now')),
        ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(key: const ValueKey('hub-routines'), onPressed: () => openRoutines(context, RoutineRepository(LearningRepository(widget.repository.database))), icon: const Icon(Symbols.checklist), label: Text('Routines')),
      ),
      if (AppScope.maybeOf(context) case final app? when app.timetable != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(key: const ValueKey('hub-timetable'), onPressed: () => openTimetable(context, app), icon: const Icon(Symbols.calendar_view_week), label: const Text('Timetable')),
        ),
    ];
  }

  /// One row of the "weakest" card: the title, the topic it is about (if any), a bar of the recall, a line of words, and the buttons.
  Widget _weakRow(BuildContext context, {required String id, required String title, String? topic, required double? recall, required String line, Color? lineColor, required List<Widget> buttons}) {
    final theme = Theme.of(context);
    return Padding(
      key: ValueKey('hub-weakest-$id'),
      padding: const EdgeInsets.only(top: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text.verbatim(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        if (topic != null) Text.verbatim(tr('Topic: {name}', {'name': topic}), key: ValueKey('hub-weakest-topic-name-$id'), maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall),
        const SizedBox(height: 2),
        RecallBar(recall: recall),
        Text.verbatim(line, style: theme.textTheme.labelSmall?.copyWith(color: lineColor)),
        if (buttons.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Wrap(spacing: 8, runSpacing: 4, children: buttons)),
      ]),
    );
  }

  Widget _weakCard(BuildContext context, String title, List<Widget> rows) => Padding(
        key: const ValueKey('hub-weakest'),
        padding: const EdgeInsets.only(bottom: 16),
        child: Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text.verbatim(title, style: Theme.of(context).textTheme.titleSmall), ...rows]),
          ),
        ),
      );

  static ButtonStyle get _compact => OutlinedButton.styleFrom(visualDensity: VisualDensity.compact);

  /// "Weakest before {plan}": the (up to three) parts of the plan whose exam is next that are weak or fading, with the way to practise each.
  /// Without a plan with an exam to come: "Weakest right now", the weakest topics of the default graph (the weakest notes without a graph).
  /// Nothing when nothing is weak.
  List<Widget> _weakest(BuildContext context) {
    final planner = widget.planner;
    final today = DateUtils.dateOnly(_now());
    final coming = planner == null ? const <StudyPlanEntry>[] : ([for (final p in planner.plans) if (!DateUtils.dateOnly(p.exam).isBefore(today) && p.units.any((u) => u.included) && widget.scope.hasPlan(p)) p]..sort((a, b) => a.exam.compareTo(b.exam)));
    if (planner == null || coming.isEmpty) return _weakestNow(context, today);
    final plan = coming.first;
    final index = _mastery?.index ?? planner.masteryIndex;
    final examDay = DateUtils.dateOnly(plan.exam);
    final gaps = planner.gapUnits(plan, today);
    final rows = [
      for (final u in plan.units)
        if (u.included && gaps.contains(u.id)) (unit: u, now: index.forUnit(u, today), atExam: index.forUnit(u, examDay)),
    ]..sort((a, b) => (a.atExam.recall ?? 1).compareTo(b.atExam.recall ?? 1));
    if (rows.isEmpty) return const [];
    final canPractise = widget.cards != null || (planner.facts?.canQuiz ?? false);
    return [
      _weakCard(context, tr('Weakest before {plan}', {'plan': plan.name}), [
        for (final r in rows.take(3))
          () {
            // the weakest topic inside the part, in the graph that "Show in graph" opens (those nothing is known of come last)
            final covering = bestGraphFor(_kept, r.unit, preferred: widget.defaultGraphId?.call());
            ({int cluster, String label, double rank})? weakest;
            if (covering != null) {
              for (final c in covering.places.topicsIn(r.unit)) {
                final label = covering.graph.clusters.where((x) => x.id == c).firstOrNull?.label;
                if (label == null) continue;
                final rank = index.forTopic(covering.graph, c, examDay).recall ?? 2.0;
                if (weakest == null || rank < weakest.rank) weakest = (cluster: c, label: label, rank: rank);
              }
            }
            return _weakRow(
              context,
              id: r.unit.id,
              title: r.unit.title,
              topic: weakest?.label,
              recall: r.atExam.recall,
              line: '${tr('Recall on exam day {r} %', {'r': ((r.atExam.recall ?? 0) * 100).round()})} · ${r.now.isWeak || r.atExam.isWeak ? tr('Weak') : tr('Fading')}',
              buttons: [
                if (canPractise)
                  OutlinedButton(
                    key: ValueKey('hub-weakest-practise-${r.unit.id}'),
                    style: _compact,
                    onPressed: () => practiseUnit(context, planner: planner, plan: plan, unit: r.unit, index: index, cards: widget.cards, clock: widget.clock),
                    child: Text('Practise'),
                  ),
                if (widget.onShowInGraph != null && covering != null)
                  OutlinedButton(
                    key: ValueKey('hub-weakest-graph-${r.unit.id}'),
                    style: _compact,
                    onPressed: () => widget.onShowInGraph!(plan.id, r.unit.id, covering.id),
                    child: Text('Show in graph'),
                  ),
              ],
            );
          }(),
      ]),
    ];
  }

  /// "Weakest right now": the weakest topics of the default kept graph, or (no graph) the weakest notes; only those with evidence that are weak.
  List<Widget> _weakestNow(BuildContext context, DateTime today) {
    final index = _mastery?.index;
    final scope = widget.scope;
    if (index == null || !_keptLoaded || (!scope.all && !scope.loaded)) return const [];
    final cards = widget.cards;
    final service = widget.graphs;
    Widget? practise(String id, List<Place> places) => cards == null
        ? null
        : OutlinedButton(key: ValueKey('hub-weakest-practise-$id'), style: _compact, onPressed: () => practisePlaces(context, places: places, index: index, cards: cards, clock: widget.clock), child: Text('Practise'));
    final rows = <Widget>[];
    // (a course has the graphs made of its folders; without one, the weakest of its notes stand in)
    final here = scope.all ? _kept : [for (final k in _kept) if (scope.hasFolder(service?.graphs.where((g) => g.id == k.id).firstOrNull?.folderId)) k];
    if (here.isNotEmpty) {
      final wanted = widget.defaultGraphId?.call() ?? service?.selectedId;
      final g = here.where((k) => k.id == wanted).firstOrNull ?? here.last;
      final weak = [
        for (final c in g.graph.clusters)
          if (index.forTopic(g.graph, c.id, today) case final m when m.isWeak) (cluster: c, mastery: m),
      ]..sort((a, b) => a.mastery.recall!.compareTo(b.mastery.recall!));
      for (final w in weak.take(3)) {
        final id = 'topic-${g.id}-${w.cluster.id}';
        final facts = g.graph.mode == 'facts' ? graphStudyFacts(g.graph, w.cluster.id) : const <StudyFact>[];
        rows.add(_weakRow(
          context,
          id: id,
          title: w.cluster.label,
          recall: w.mastery.recall,
          line: masteryLine(w.mastery),
          buttons: [
            ?practise(id, MasteryIndex.placesOfTopic(g.graph, w.cluster.id)),
            if (widget.onShowTopicInGraph != null)
              OutlinedButton(key: ValueKey('hub-weakest-graph-$id'), style: _compact, onPressed: () => widget.onShowTopicInGraph!(g.id, w.cluster.id), child: Text('Show in graph')),
            if (service != null && service.canStudy && facts.isNotEmpty)
              OutlinedButton(
                key: ValueKey('hub-weakest-quiz-$id'),
                style: _compact,
                onPressed: () => showGraphStudy(context, service: service, cards: widget.cards, mastery: widget.masteryLog, title: w.cluster.label, facts: facts, tool: StudyTool.quiz),
                child: Text('Quiz'),
              ),
          ],
        ));
      }
    } else {
      final weak = [
        for (final e in scope.noteTitles.entries.where((e) => scope.hasNote(e.key)))
          if (index.forNote(e.key, today) case final m when m.isWeak) (id: e.key, title: e.value, mastery: m),
      ]..sort((a, b) => a.mastery.recall!.compareTo(b.mastery.recall!));
      for (final w in weak.take(3)) {
        final id = 'note-${w.id}';
        rows.add(_weakRow(context, id: id, title: w.title.isEmpty ? tr('Untitled') : w.title, recall: w.mastery.recall, line: masteryLine(w.mastery), buttons: [?practise(id, [Place(w.id)])]));
      }
    }
    if (rows.isEmpty) return const [];
    return [_weakCard(context, tr('Weakest right now'), rows)];
  }
}
