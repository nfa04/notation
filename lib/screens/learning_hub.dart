import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../review/kept_graphs.dart';
import '../graph/graph_service.dart';
import '../graph/study.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/course.dart';
import '../review/grades.dart';
import '../review/mastery.dart';
import '../review/mastery_repository.dart';
import '../review/mastery_service.dart';
import '../review/mock_exam.dart';
import '../review/study_planner.dart';
import '../review/topic_places.dart';
import '../style/platform_dialog.dart';
import 'course_header.dart';
import 'graph_study.dart';
import 'mastery_widgets.dart';
import 'mock_exam_screen.dart';
import 'practise.dart';
import 'occlusion_editor.dart';
import 'review_export.dart';
import 'review_view.dart';
import 'study_plan_detail.dart';
import 'study_plan_screen.dart';
import 'study_session_screen.dart';

/// The name of a source of cards as a person reads it: the note's title, "Facts of the graph", or the Anki deck.
String cardSourceName(String source, Map<String, String> titles) {
  if (source == CardRepository.graphSource) return tr('Facts of the graph (older cards)');
  if (source == CardRepository.pictureSource) return tr('Pictures');
  if (source.startsWith(ankiSourcePrefix)) return tr('Anki: {deck}', {'deck': source.substring(ankiSourcePrefix.length)});
  return titles[source] ?? tr('A deleted note');
}

/// The tabs under "Today" in the hub.
enum _HubTab { cards, exams, courses }

/// One source of cards in the hub: how many it has and how many are due.
typedef _Deck = ({String source, String name, int count, int due});

/// The one place for learning: what is due today (the study session, the cards), the cards kept for review by where they came
/// from, and the plans for exams. [planner] is null when the calendar is off (no exams), [cards] when the flashcards are off.
/// Reviewing cards needs no AI: only making them does (in a note's assistant or the graph).
class LearningHub extends StatefulWidget {
  final NoteRepository repository;
  final StudyPlanner? planner;
  final CardRepository? cards;

  /// The courses and their grades; null: not offered.
  final CourseRepository? courses;
  final OpenNoteAt? onOpenNoteAt;
  final DateTime Function()? clock;

  /// What is known (the planner's own when null; none: no recall is shown).
  final MasteryService? mastery;

  /// The kept graphs, for the topics inside the parts of a plan; null: the graph is off.
  final GraphService? graphs;

  /// Opens the graph at a part of a plan (the plan, the part and the graph that covers it); null: no "Show in graph".
  final void Function(String planId, String unitId, int graphId)? onShowInGraph;

  /// Where graded quiz answers are kept as evidence of what is known (null: not kept).
  final MasteryRepository? masteryLog;

  /// The graph that is the default one (the one in front last); null: the one looked at last.
  final int? Function()? defaultGraphId;

  /// Opens the graph at a topic (the graph and the topic); null: no "Show in graph" on a topic.
  final void Function(int graphId, int cluster)? onShowTopicInGraph;

  /// Where the practice exams are kept; null: none (they are made of cards, so this goes with [cards]).
  final MockExamRepository? exams;

  /// What a practice exam can use besides the cards (see [startMockExam]).
  final ExamTools examTools;

  const LearningHub({
    super.key,
    required this.repository,
    this.planner,
    this.cards,
    this.courses,
    this.onOpenNoteAt,
    this.clock,
    this.mastery,
    this.graphs,
    this.onShowInGraph,
    this.masteryLog,
    this.defaultGraphId,
    this.onShowTopicInGraph,
    this.exams,
    this.examTools = const ExamTools(),
  });

  @override
  State<LearningHub> createState() => _LearningHubState();
}

class _LearningHubState extends State<LearningHub> {
  /// The plan whose page is shown here in the tab (null: the hub).
  String? _open;
  List<_Deck>? _decks;
  StreamSubscription<void>? _sub;
  /// The tab shown under Today (the first one there is when this one is off).
  _HubTab _tab = _HubTab.cards;

  /// The kept graphs that could be read, with which topic has what in it (for the topics inside plan parts and the weakest topics).
  List<KeptGraph> _kept = const [];
  bool _keptLoaded = false;

  KeptGraphs? _keptGraphs;
  int _graphRuns = 0;

  /// The titles of the notes (read when there is no graph: the weakest notes stand in for the weakest topics).
  Map<String, String> _noteTitles = const {};

  /// The practice exams made so far, the latest first.
  List<MockExam> _past = const [];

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
    unawaited(_loadExams());
    if (widget.courses != null) unawaited(_loadFolderNames());
  }

  void _keptChanged() => unawaited(_loadGraphs(reload: false));

  /// Reads the kept graphs (the shared copy decodes only those that are new or changed) and, without a graph, the titles of the notes.
  Future<void> _loadGraphs({bool reload = true}) async {
    final run = ++_graphRuns;
    final kept = _keptGraphs;
    if (kept != null && reload) await kept.reload();
    final out = kept?.graphs ?? const <KeptGraph>[];
    var titles = const <String, String>{};
    if (out.isEmpty && widget.mastery != null) {
      try {
        titles = {for (final n in await widget.repository.listNotes()) n.id: n.shownTitle};
      } catch (_) {
        // (no notes to name: nothing shown)
      }
    }
    if (mounted && run == _graphRuns) {
      setState(() {
        _kept = out;
        _noteTitles = titles;
        _keptLoaded = true;
      });
    }
  }

  Future<void> _loadExams() async {
    final past = await widget.exams?.all() ?? const <MockExam>[];
    if (mounted) setState(() => _past = past);
  }

  /// Whether practice exams are offered: they need the cards, the courses and a place to keep them.
  bool get _examsOn => widget.exams != null && widget.cards != null && widget.courses != null;

  @override
  void dispose() {
    _sub?.cancel();
    _keptGraphs?.removeListener(_keptChanged);
    super.dispose();
  }

  DateTime _now() => (widget.clock ?? DateTime.now)();

  MasteryService? get _mastery => widget.mastery ?? widget.planner?.mastery;

  Future<void> _load() async {
    final cards = widget.cards;
    if (cards == null) return;
    final counts = await cards.sourceCounts();
    final titles = counts.keys.any((s) => s != CardRepository.graphSource && s != CardRepository.pictureSource && !s.startsWith(ankiSourcePrefix))
        ? {for (final n in await widget.repository.listNotes()) n.id: n.shownTitle}
        : const <String, String>{};
    final decks = <_Deck>[
      for (final MapEntry(key: source, value: count) in counts.entries)
        (source: source, name: cardSourceName(source, titles), count: count, due: await cards.dueCount(now: _now(), source: source)),
    ];
    // the ones with cards due first, then by name
    decks.sort((a, b) => (a.due > 0) != (b.due > 0) ? (a.due > 0 ? -1 : 1) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (mounted) setState(() => _decks = decks);
  }

  Future<void> _review({String? source}) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: widget.cards!, source: source, repository: widget.repository, clock: widget.clock)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final planner = widget.planner;
    final open = _open;
    if (planner != null && open != null && planner.plans.any((p) => p.id == open)) {
      return StudyPlanDetail(planner: planner, planId: open, clock: widget.clock, cards: widget.cards, mastery: widget.mastery, graphs: widget.graphs, onShowInGraph: widget.onShowInGraph, defaultGraphId: widget.defaultGraphId, onOpenNoteAt: widget.onOpenNoteAt, onBack: () => setState(() => _open = null));
    }
    // Today stays on top; the cards and the exams are two tabs under it (a plain heading when only one of them is on).
    final sections = [if (widget.cards != null) _HubTab.cards, if (planner != null || (_examsOn && (widget.courses!.courses.isNotEmpty || _past.isNotEmpty))) _HubTab.exams, if (widget.courses?.courses.isNotEmpty ?? false) _HubTab.courses];
    final shown = sections.contains(_tab) ? _tab : (sections.isEmpty ? null : sections.first);
    Widget page(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Learning hub')),
      body: ListView(
        key: const ValueKey('learning-hub'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _heading(context, tr('Today')),
          ..._today(context),
          if (sections.length > 1)
            Padding(
              padding: const EdgeInsets.only(top: 16, bottom: 8),
              child: DefaultTabController(
                key: const ValueKey('hub-tabs'),
                length: sections.length,
                initialIndex: sections.indexOf(shown!),
                child: TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  onTap: (i) => setState(() => _tab = sections[i]),
                  tabs: [for (final s in sections) Tab(key: ValueKey('hub-tab-${s.name}'), text: _tabName(s))],
                ),
              ),
            )
          else if (shown != null)
            _heading(context, _tabName(shown)),
          if (shown == _HubTab.courses) ..._courseRows(context),
          if (shown == _HubTab.cards) ...[
            Wrap(spacing: 8, children: [
              TextButton.icon(
                key: const ValueKey('hub-import-anki'),
                icon: const Icon(Symbols.file_download),
                label: const Text('Import from Anki'),
                onPressed: () async {
                  if (await importCardsFromAnki(context, widget.cards!) != null) _load();
                },
              ),
              TextButton.icon(
                key: const ValueKey('hub-new-occlusion'),
                icon: const Icon(Symbols.select),
                label: const Text('New occlusion card from picture...'),
                onPressed: () async {
                  if (await newOcclusionFromPicture(context, widget.cards!) != null) _load();
                },
              ),
              if (_decks?.isNotEmpty ?? false)
                TextButton.icon(
                  key: const ValueKey('hub-export-anki'),
                  icon: const Icon(Symbols.ios_share),
                  label: const Text('Export to Anki'),
                  onPressed: () => exportCardsToAnki(context, widget.cards!, repository: widget.repository),
                ),
              TextButton.icon(
                key: const ValueKey('hub-retention'),
                icon: const Icon(Symbols.tune),
                label: const Text('Card settings'),
                onPressed: () => askRetention(context, widget.cards!),
              ),
            ]),
            ..._deckRows(context),
          ],
          if (shown == _HubTab.exams && planner != null) ...[
            if (planner.plans.isEmpty)
              _quiet(context, tr('Say what the exam is, when it is and what to study for it. The app cuts the material into parts, finds free times in your calendar and shows you the sessions. Nothing goes in your calendar until you approve it.'),
                  key: const ValueKey('study-plans-empty')),
            for (final p in planner.plans)
              StudyPlanCard(
                  key: ValueKey('hub-plan-${p.id}'),
                  planner: planner,
                  repository: widget.repository,
                  entry: p,
                  now: _now(),
                  clock: widget.clock,
                  cards: widget.cards,
                  onOpenNoteAt: widget.onOpenNoteAt,
                  onView: () => setState(() => _open = p.id)),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: const ValueKey('new-study-plan'),
                onPressed: () => newStudyPlan(context, planner, widget.repository, clock: widget.clock),
                icon: const Icon(Symbols.add),
                label: const Text('New plan'),
              ),
            ),
          ],
          if (shown == _HubTab.exams && _examsOn) ..._practiceExams(context),
        ],
      ),
    );
    final listen = Listenable.merge([?planner, ?widget.courses, ?_mastery]);
    return ListenableBuilder(listenable: listen, builder: (context, _) => page(context));
  }

  static String _tabName(_HubTab t) => switch (t) {
        _HubTab.cards => tr('Cards'),
        _HubTab.exams => tr('Exams'),
        _HubTab.courses => tr('Courses'),
      };

  Map<String, String> _folderNames = const {};

  Future<void> _loadFolderNames() async {
    final names = {for (final f in await widget.repository.listFolders()) f.id: f.name};
    if (mounted) setState(() => _folderNames = names);
  }

  /// The courses by term (the latest first as they are named), each with its grade and what it needs, and the average by credits of
  /// a term (for the courses graded on one scale).
  List<Widget> _courseRows(BuildContext context) {
    final courses = widget.courses!.courses.values.toList();
    if (_folderNames.isEmpty) unawaited(_loadFolderNames());
    final scheme = Theme.of(context).colorScheme;
    final byTerm = <String, List<Course>>{};
    for (final c in courses) {
      (byTerm[c.term] ??= []).add(c);
    }
    final terms = byTerm.keys.toList()..sort((a, b) => b.compareTo(a));
    return [
      for (final term in terms) ...[
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: Text.verbatim(term.isEmpty ? tr('No term') : term, style: Theme.of(context).textTheme.titleSmall),
        ),
        for (final c in byTerm[term]!..sort((a, b) => (_folderNames[a.folderId] ?? '').compareTo(_folderNames[b.folderId] ?? '')))
          ListTile(
            key: ValueKey('hub-course-${c.folderId}'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            leading: const Icon(Symbols.school),
            title: Text.verbatim(_folderNames[c.folderId] ?? tr('A deleted folder')),
            subtitle: Text.verbatim(c.parts.isEmpty ? tr('No graded parts yet') : neededText(c), style: TextStyle(color: scheme.onSurfaceVariant)),
            trailing: Text.verbatim(c.grades.average == null ? '-' : gradeText(c.scale, c.grades.average!), style: Theme.of(context).textTheme.titleMedium),
            onTap: () => showCourseDialog(context, widget.courses!, c),
          ),
        for (final scale in {for (final c in byTerm[term]!) c.scale})
          if (creditAverage(scale, [for (final c in byTerm[term]!) if (c.scale == scale) (credits: c.credits, grade: c.grades.average)]) case final avg?)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
              child: Text.verbatim(tr('Average by credits: {g}', {'g': gradeText(scale, avg)}), key: ValueKey('hub-term-average-$term-${scale.name}'), style: TextStyle(color: scheme.primary)),
            ),
      ],
    ];
  }

  List<Widget> _today(BuildContext context) {
    final planner = widget.planner;
    final session = planner?.current();
    final due = _decks?.fold<int>(0, (n, d) => n + d.due) ?? 0;
    return [
      if (planner != null) StudySessionCard(planner: planner, cards: widget.cards, onOpenNoteAt: widget.onOpenNoteAt, clock: widget.clock),
      if (due > 0)
        Card(
          margin: const EdgeInsets.only(bottom: 16),
          child: ListTile(
            leading: const Icon(Symbols.style),
            title: Text.verbatim(trCount(due, '{n} card to review', '{n} cards to review'), key: const ValueKey('hub-due')),
            trailing: FilledButton.tonal(key: const ValueKey('hub-review-due'), onPressed: _review, child: const Text('Review')),
          ),
        ),
      ..._weakest(context),
      if (due == 0 && session == null && (widget.cards == null || _decks != null)) _quiet(context, tr('Nothing is due today.'), key: const ValueKey('hub-nothing-due')),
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
    final coming = planner == null ? const <StudyPlanEntry>[] : ([for (final p in planner.plans) if (!DateUtils.dateOnly(p.exam).isBefore(today) && p.units.any((u) => u.included)) p]..sort((a, b) => a.exam.compareTo(b.exam)));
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
    if (index == null || !_keptLoaded) return const [];
    final cards = widget.cards;
    final service = widget.graphs;
    Widget? practise(String id, List<Place> places) => cards == null
        ? null
        : OutlinedButton(key: ValueKey('hub-weakest-practise-$id'), style: _compact, onPressed: () => practisePlaces(context, places: places, index: index, cards: cards, clock: widget.clock), child: Text('Practise'));
    final rows = <Widget>[];
    if (_kept.isNotEmpty) {
      final wanted = widget.defaultGraphId?.call() ?? service?.selectedId;
      final g = _kept.where((k) => k.id == wanted).firstOrNull ?? _kept.last;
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
        for (final e in _noteTitles.entries)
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

  /// The practice exams, the latest first, and the button to make a new one for a course.
  List<Widget> _practiceExams(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final courses = widget.courses!.courses.values.toList();
    return [
      Padding(padding: const EdgeInsets.only(top: 16, bottom: 4), child: Text.verbatim(tr('Practice exams'), style: Theme.of(context).textTheme.titleSmall)),
      if (_past.isEmpty) _quiet(context, tr('No practice exams yet.'), key: const ValueKey('hub-no-mock-exams')),
      for (final e in _past)
        ListTile(
          key: ValueKey('hub-mock-${e.id}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: const Icon(Symbols.quiz),
          title: Text.verbatim(_folderNames[e.courseId] ?? e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text.verbatim(
              '${e.startedAt == null ? '' : '${MaterialLocalizations.of(context).formatMediumDate(e.startedAt!)} · '}${e.score == null ? (e.finished ? tr('Not marked yet') : tr('Under way')) : '${(e.score! * 100).round()} %'}',
              key: ValueKey('hub-mock-line-${e.id}'),
              style: TextStyle(color: scheme.onSurfaceVariant)),
          trailing: const Icon(Symbols.chevron_right),
          onTap: () async {
            await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MockExamScreen(exam: e, cards: widget.cards!, exams: widget.exams!, courses: widget.courses!, mastery: widget.examTools.mastery, clock: widget.clock)));
            unawaited(_loadExams());
          },
        ),
      if (courses.isNotEmpty)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(key: const ValueKey('new-mock-exam'), onPressed: _newPracticeExam, icon: const Icon(Symbols.add), label: const Text('New practice exam')),
        ),
    ];
  }

  Future<void> _newPracticeExam() async {
    final courses = widget.courses!.courses.values.toList();
    if (courses.isEmpty) return;
    Course? course = courses.length == 1 ? courses.single : null;
    course ??= await showDialog<Course>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Which course?'),
        children: [
          for (final c in courses)
            SimpleDialogOption(key: ValueKey('mock-course-${c.folderId}'), onPressed: () => Navigator.pop(context, c), child: Text.verbatim(_folderNames[c.folderId] ?? tr('A deleted folder'))),
        ],
      ),
    );
    if (course == null || !mounted) return;
    // the notes of the course: those in its folder and its subfolders
    final folders = await widget.repository.listFolders();
    final ids = {course.folderId};
    for (var grew = true; grew;) {
      grew = false;
      for (final f in folders) {
        if (f.parentId != null && ids.contains(f.parentId) && ids.add(f.id)) grew = true;
      }
    }
    final noteIds = [for (final n in await widget.repository.listNotes()) if (n.folderId != null && ids.contains(n.folderId)) n.id];
    if (!mounted) return;
    await startMockExam(context,
        course: course,
        title: tr('Practice exam: {name}', {'name': _folderNames[course.folderId] ?? ''}),
        noteIds: noteIds,
        cards: widget.cards!,
        exams: widget.exams!,
        courses: widget.courses!,
        tools: widget.examTools,
        clock: widget.clock);
    unawaited(_loadExams());
  }

  List<Widget> _deckRows(BuildContext context) {
    final decks = _decks;
    if (decks == null) return const [Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator.adaptive()))];
    if (decks.isEmpty) {
      return [
        _quiet(context, tr('No cards yet. Make them with Flashcards in the assistant of a note or on a topic of the graph, keep a maths mistake from the check, or import a deck from Anki.'),
            key: const ValueKey('hub-no-cards')),
      ];
    }
    final scheme = Theme.of(context).colorScheme;
    final index = _mastery?.index;
    return [
      for (final d in decks)
        ListTile(
          key: ValueKey('deck-${d.source}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(d.source == CardRepository.graphSource ? Symbols.hub : (d.source == CardRepository.pictureSource ? Symbols.image : d.source.startsWith(ankiSourcePrefix) ? Symbols.file_download : Symbols.description)),
          title: Text.verbatim(d.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text.verbatim(
              '${trCount(d.count, '{n} card', '{n} cards')} · ${d.due == 0 ? tr('none due') : tr('{n} due', {'n': d.due})}${index != null && MasteryIndex.isNoteSource(d.source) && index.forNote(d.source, _now()).recall != null ? ' · ${tr('recall {r} %', {'r': (index.forNote(d.source, _now()).recall! * 100).round()})}' : ''}',
              key: ValueKey('deck-line-${d.source}'),
              style: TextStyle(color: d.due > 0 ? scheme.primary : scheme.onSurfaceVariant)),
          trailing: PopupMenuButton<String>(
            key: ValueKey('deck-menu-${d.source}'),
            tooltip: tr('More'),
            onSelected: (v) => v == 'delete' ? _deleteDeck(d) : _review(source: d.source),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'review', child: Text('Review')),
              PopupMenuItem(key: ValueKey('deck-delete-${d.source}'), value: 'delete', child: Text('Delete the cards')),
            ],
          ),
          onTap: () => _review(source: d.source),
        ),
    ];
  }

  /// Asks whether to delete every card of the deck [d] (with what was answered on them), and deletes them when the answer is yes.
  Future<void> _deleteDeck(_Deck d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(trCount(d.count, 'Delete {n} card of "{name}"?', 'Delete the {n} cards of "{name}"?').replaceAll('{name}', d.name)),
        content: Text('The cards and what you answered on them are deleted on all your devices. The note itself stays.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
          FilledButton(key: const ValueKey('deck-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.cards!.removeSource(d.source);
    _load();
  }

  Widget _heading(BuildContext context, String text, {List<Widget> actions = const []}) => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: Row(children: [
          Expanded(child: Text.verbatim(text, style: Theme.of(context).textTheme.titleMedium)),
          ...actions,
        ]),
      );

  Widget _quiet(BuildContext context, String text, {Key? key}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text.verbatim(text, key: key, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );
}

/// On the dashboard: one row for what there is to learn today (the cards due and the next study session), with a button for the
/// session (or the review when there is none) and the hub behind a tap on the row. Nothing is shown when nothing is due.
class LearnTodayRow extends StatefulWidget {
  final StudyPlanner? planner;
  final CardRepository? cards;
  final NoteRepository? repository;
  final OpenNoteAt? onOpenNoteAt;

  /// Opens the learning hub; null: the row has no tap of its own.
  final VoidCallback? onOpenHub;
  final DateTime Function()? clock;

  const LearnTodayRow({super.key, this.planner, this.cards, this.repository, this.onOpenNoteAt, this.onOpenHub, this.clock});

  @override
  State<LearnTodayRow> createState() => _LearnTodayRowState();
}

class _LearnTodayRowState extends State<LearnTodayRow> {
  var _due = 0;
  StreamSubscription<void>? _sub;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _sub = widget.cards?.changes.listen((_) => _load());
    widget.planner?.addListener(_changed);
    // (the minutes of a running session, and a session that comes into today or goes by)
    if (widget.planner != null) _tick = Timer.periodic(const Duration(seconds: 30), (_) => _changed());
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _tick?.cancel();
    widget.planner?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final due = await widget.cards?.dueCount(now: (widget.clock ?? DateTime.now)()) ?? 0;
    if (mounted && due != _due) setState(() => _due = due);
  }

  @override
  Widget build(BuildContext context) {
    final found = widget.planner?.current();
    if (_due == 0 && found == null) return const SizedBox.shrink();
    final parts = <String>[if (_due > 0) trCount(_due, '{n} card to review', '{n} cards to review')];
    Widget? button;
    if (found != null) {
      final (:plan, :session) = found;
      final running = widget.planner!.running;
      final mine = running != null && running.planId == plan.id && running.key == session.key;
      final now = (widget.clock ?? DateTime.now)();
      final at = MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(session.session.start), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
      parts.add(mine
          ? tr('{what}: studying for {n} min', {'what': session.title, 'n': running.elapsed(now).inMinutes})
          : tr('{what} at {time}', {'what': session.title, 'time': at}));
      button = FilledButton.tonal(
        key: const ValueKey('study-session-open'),
        onPressed: () => openStudySession(context, widget.planner!, plan.id, session.key, cards: widget.cards, onOpenNoteAt: widget.onOpenNoteAt, clock: widget.clock),
        child: Text(mine ? 'Go on' : 'Open'),
      );
    } else {
      button = FilledButton.tonal(
        key: const ValueKey('learn-today-review'),
        onPressed: () async {
          await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: widget.cards!, repository: widget.repository, clock: widget.clock)));
          _load();
        },
        child: const Text('Review'),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        key: const ValueKey('learn-today'),
        margin: EdgeInsets.zero,
        child: ListTile(
          leading: const Icon(Symbols.school),
          title: const Text('Learn today'),
          subtitle: Text.verbatim(parts.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: button,
          onTap: widget.onOpenHub,
        ),
      ),
    );
  }
}

/// The setting of how well the cards are to be known: the chance of remembering a card at which it comes back. More means more
/// reviews a day and less forgotten.
Future<void> askRetention(BuildContext context, CardRepository cards) async {
  var r = (await cards.scheduler()).retention;
  var fresh = (await cards.newPerDay()).clamp(5, 60);
  if (!context.mounted) return;
  final chosen = await showDialog<double>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final scheme = Theme.of(context).colorScheme;
        final percent = (r * 100).round();
        return AlertDialog(
          title: const Text('How often cards come back'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('A card comes back when you are this likely to still remember it. Higher means more reviews each day and less forgotten; lower means fewer reviews and more forgotten.',
                style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 16),
            Text.verbatim(tr('Remembered: {n} %', {'n': percent}), key: const ValueKey('retention-value'), style: Theme.of(context).textTheme.titleMedium),
            Slider.adaptive(
              key: const ValueKey('retention-slider'),
              value: r,
              min: CardRepository.minRetention,
              max: CardRepository.maxRetention,
              divisions: ((CardRepository.maxRetention - CardRepository.minRetention) * 100).round(),
              label: '$percent %',
              onChanged: (v) => setState(() => r = (v * 100).round() / 100),
            ),
            Text(percent > 93 ? 'Many reviews: worth it in the last weeks before an exam.' : (percent < 85 ? 'Few reviews: for cards you only want to keep in mind.' : 'The usual choice (90 %).'),
                key: const ValueKey('retention-hint'), style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            const SizedBox(height: 20),
            Text.verbatim(tr('New cards a day: {n}', {'n': fresh}), key: const ValueKey('new-per-day-value'), style: Theme.of(context).textTheme.titleMedium),
            Slider.adaptive(
              key: const ValueKey('new-per-day-slider'),
              value: fresh.toDouble(),
              min: 5,
              max: 60,
              divisions: 11,
              label: '$fresh',
              onChanged: (v) => setState(() => fresh = v.round()),
            ),
            Text('Of each deck. A big deck is learnt in pieces: the rest of its new cards come on the next days.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(key: const ValueKey('retention-save'), onPressed: () => Navigator.pop(context, r), child: const Text('Save')),
          ],
        );
      },
    ),
  );
  if (chosen == null) return;
  await cards.setRetention(chosen);
  await cards.setNewPerDay(fresh);
}
