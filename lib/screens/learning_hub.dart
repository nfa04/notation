import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/ai_service.dart';
import '../data/card_repository.dart';
import '../nativeshare/native_share_service.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../data/repo_changes.dart';
import '../graph/graph_service.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/course.dart';
import '../review/mastery_repository.dart';
import '../review/mastery_service.dart';
import '../review/mock_exam.dart';
import '../review/study_planner.dart';
import '../review/weekly_review_service.dart';
import '../reminders/reminder_service.dart';
import '../style/paper_tokens.dart';
import 'hub/mistakes.dart';
import 'hub/cards_tab.dart';
import 'hub/common.dart';
import 'hub/courses.dart';
import 'hub/exams_tab.dart';
import 'hub/maps_tab.dart';
import 'hub/quizzes_tab.dart';
import 'hub/today_tab.dart';
import 'mock_exam_screen.dart';
import 'study_plan_detail.dart';
import 'study_session_screen.dart';
import 'weekly_review_dialog.dart';

export 'hub/card_settings_dialog.dart';
export 'hub/common.dart' show cardSourceName;
export 'hub/learn_today_row.dart';

/// The tabs of the hub, one for each kind of thing.
enum _HubTab { today, cards, quizzes, exams, maps }

/// The one place for learning: what is due today, and the cards, quizzes, exams and maps, all of them narrowed to a course when one is
/// chosen. [planner] is null when the calendar is off (no plans), [cards] when the flashcards are off, [graphs] when the graph is off.
/// Reviewing needs no AI: only making cards and quizzes does (in a note's assistant or the graph).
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

  /// The kept graphs, for the maps and the topics inside the parts of a plan; null: the graph is off.
  final GraphService? graphs;

  /// The graphs of the Maps tab when [graphs] is null because the AI is off: they are still read, and made by hand.
  final GraphService? maps;

  /// Opens the graph at a part of a plan (the plan, the part and the graph that covers it); null: no "Show in graph".
  final void Function(String planId, String unitId, int graphId)? onShowInGraph;

  /// Where graded quiz answers are kept as evidence of what is known (null: not kept).
  final MasteryRepository? masteryLog;

  /// The graph that is the default one (the one in front last); null: the one looked at last.
  final int? Function()? defaultGraphId;

  /// Opens the graph at a topic (the graph and the topic); null: no "Show in graph" on a topic.
  final void Function(int graphId, int cluster)? onShowTopicInGraph;

  /// Opens a kept graph, and the view that makes a new one; null: the maps cannot be opened or made from here.
  final void Function(int graphId)? onOpenGraph;
  final VoidCallback? onNewGraph;

  /// Where the practice exams are kept; null: none (they are made of cards, so this goes with [cards]).
  final MockExamRepository? exams;

  /// What a practice exam can use besides the cards (see [startMockExam]).
  final ExamTools examTools;

  /// Sharing with people, for sharing decks; null: not offered.
  final NativeShareService? shares;

  /// The weekly review (a card on the Today tab); null: not offered. [reminders] offers the Sunday evening reminder in it, [onOpenNote] opens
  /// the note the review is made as. [showReview] opens the review at once (once: when it turns true on a hub that is there, or it starts true).
  final WeeklyReviewService? review;
  final ReminderService? reminders;
  final ValueChanged<String>? onOpenNote;
  final bool showReview;

  /// The assistant, for "Make cards from a note..." on the Cards tab; null: not there.
  final AiService? ai;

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
    this.maps,
    this.onShowInGraph,
    this.masteryLog,
    this.defaultGraphId,
    this.onShowTopicInGraph,
    this.onOpenGraph,
    this.onNewGraph,
    this.exams,
    this.examTools = const ExamTools(),
    this.shares,
    this.review,
    this.reminders,
    this.onOpenNote,
    this.showReview = false,
    this.ai,
  });

  @override
  State<LearningHub> createState() => _LearningHubState();
}

class _LearningHubState extends State<LearningHub> {
  /// The plan whose page is shown here in the tab (null: the hub).
  String? _open;
  _HubTab _tab = _HubTab.today;

  /// The course the tabs are narrowed to (its folder); null: all.
  String? _course;

  List<NoteSummary> _notes = const [];
  List<FolderEntry> _folders = const [];
  bool _loaded = false;
  bool _hasExams = false;
  bool _hasCards = false;
  StreamSubscription<void>? _cardChanges;
  StreamSubscription<RepoChange>? _changes;
  Timer? _soon;

  @override
  void initState() {
    super.initState();
    _changes = RepoChanges.shared.stream.where((c) => c.kind == RepoKind.note || c.kind == RepoKind.folder).listen((_) {
      // (a moment after the last change: a note being written says so again and again)
      _soon?.cancel();
      _soon = Timer(const Duration(milliseconds: 500), () => unawaited(_loadLibrary()));
    });
    unawaited(_loadLibrary());
    unawaited(_loadHasExams());
    _cardChanges = widget.cards?.changes.listen((_) => unawaited(_loadHasCards()));
    unawaited(_loadHasCards());
    if (widget.showReview) _askForReview();
  }

  @override
  void didUpdateWidget(LearningHub old) {
    super.didUpdateWidget(old);
    if (widget.showReview && !old.showReview) _askForReview();
  }

  void _askForReview() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openReview();
      });

  /// The weekly review of the Today tab (also what the dashboard's entry and the Sunday reminder open the hub for).
  void _openReview() {
    final review = widget.review;
    final open = widget.onOpenNote ?? (widget.onOpenNoteAt == null ? null : (String id) => widget.onOpenNoteAt!(id, 0));
    if (review == null || open == null) return;
    unawaited(showWeeklyReview(context, service: review, reminders: widget.reminders, onOpenNote: open));
  }

  @override
  void dispose() {
    _changes?.cancel();
    _soon?.cancel();
    _cardChanges?.cancel();
    super.dispose();
  }

  Future<void> _loadLibrary() async {
    try {
      final notes = await widget.repository.listNotes();
      final folders = await widget.repository.listFolders();
      if (!mounted) return;
      setState(() {
        _notes = notes;
        _folders = folders;
        _loaded = true;
      });
    } catch (_) {
      // (a library that cannot be read: nothing to name)
    }
  }

  Future<void> _loadHasExams() async {
    final past = await widget.exams?.all() ?? const <MockExam>[];
    if (mounted && past.isNotEmpty) setState(() => _hasExams = true);
  }

  Future<void> _loadHasCards() async {
    final has = (await widget.cards?.count() ?? 0) > 0;
    if (mounted && has != _hasCards) setState(() => _hasCards = has);
  }

  /// Whether practice exams are offered: they need the cards, the courses and a place to keep them.
  bool get _examsOn => widget.exams != null && widget.cards != null && widget.courses != null;

  static String _tabName(_HubTab t) => switch (t) {
        _HubTab.today => tr('Today'),
        _HubTab.cards => tr('Cards'),
        _HubTab.quizzes => tr('Quizzes'),
        _HubTab.exams => tr('Exams'),
        _HubTab.maps => tr('Maps'),
      };

  /// The courses whose folder is here, by name.
  List<({String id, String name})> _named(HubScope scope) => [
        for (final c in widget.courses?.courses.values ?? const <Course>[])
          if (scope.folderNames[c.folderId] case final name?) (id: c.folderId, name: name),
      ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  Future<void> _newCourse() async {
    await newCourse(context, widget.repository, widget.courses!);
    await _loadLibrary();
  }

  Future<void> _manageCourses() async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ManageCoursesScreen(repository: widget.repository, courses: widget.courses!)));
    await _loadLibrary();
  }

  Widget _courseFilter(BuildContext context, HubScope scope) {
    final label = scope.course == null ? tr('All courses') : scope.folderNames[scope.courseId] ?? tr('A deleted folder');
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: PopupMenuButton<String>(
          key: const ValueKey('hub-course-filter'),
          tooltip: tr('Courses'),
          onSelected: (v) {
            switch (v) {
              case 'new':
                unawaited(_newCourse());
              case 'manage':
                unawaited(_manageCourses());
              default:
                setState(() => _course = v == 'all' ? null : v.substring(2));
            }
          },
          itemBuilder: (context) => [
            CheckedPopupMenuItem(key: const ValueKey('hub-filter-all'), value: 'all', checked: scope.course == null, child: Text(tr('All'))),
            for (final c in _named(scope)) CheckedPopupMenuItem(key: ValueKey('hub-filter-${c.id}'), value: 'c:${c.id}', checked: scope.courseId == c.id, child: Text.verbatim(c.name)),
            const PopupMenuDivider(),
            PopupMenuItem(key: const ValueKey('hub-filter-new'), value: 'new', child: Text(tr('New course...'))),
            PopupMenuItem(key: const ValueKey('hub-filter-manage'), value: 'manage', child: Text(tr('Manage courses...'))),
          ],
          child: Chip(
            avatar: const Icon(Symbols.school, size: 18),
            label: Row(mainAxisSize: MainAxisSize.min, children: [Flexible(child: Text.verbatim(label, overflow: TextOverflow.ellipsis)), const Icon(Symbols.arrow_drop_down, size: 18)]),
          ),
        ),
      ),
    );
  }

  /// The hub shows what went wrong instead of the chosen tab.
  bool _mistakes = false;

  @override
  Widget build(BuildContext context) {
    final planner = widget.planner;
    final open = _open;
    if (planner != null && open != null && planner.plans.any((p) => p.id == open)) {
      return StudyPlanDetail(planner: planner, planId: open, clock: widget.clock, cards: widget.cards, mastery: widget.mastery, graphs: widget.graphs, onShowInGraph: widget.onShowInGraph, defaultGraphId: widget.defaultGraphId, onOpenNoteAt: widget.onOpenNoteAt, onBack: () => setState(() => _open = null));
    }
    final listen = Listenable.merge([?planner, ?widget.courses, ?widget.mastery ?? planner?.mastery]);
    return ListenableBuilder(listenable: listen, builder: (context, _) => _page(context));
  }

  Widget _page(BuildContext context) {
    final courses = widget.courses;
    // (a course that was removed no longer narrows)
    final course = courses?.of(_course);
    final scope = HubScope(courseId: course?.folderId, course: course, loaded: _loaded, notes: _notes, folders: _folders);
    final hasCourses = courses?.courses.isNotEmpty ?? false;
    final tabs = [
      _HubTab.today,
      if (widget.cards != null) _HubTab.cards,
      _HubTab.quizzes,
      if (widget.planner != null || (_examsOn && (hasCourses || _hasExams || _hasCards))) _HubTab.exams,
      if ((widget.maps ?? widget.graphs) != null) _HubTab.maps,
    ];
    final shown = tabs.contains(_tab) ? _tab : _HubTab.today;
    return DefaultTabController(
      // (a tab that comes or goes starts the bar again, at the tab that was shown)
      key: ValueKey('hub-tab-bar-${tabs.map((t) => t.name).join('-')}'),
      length: tabs.length,
      initialIndex: tabs.indexOf(shown),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Learning hub'),
          actions: [
            // (the filter below is only there with a course: the first one is made here)
            if (courses != null && !hasCourses) IconButton(key: const ValueKey('hub-new-course'), tooltip: tr('New course...'), icon: const Icon(Symbols.school), onPressed: _newCourse),
          ],
          bottom: TabBar(
            key: const ValueKey('hub-tabs'),
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            onTap: (i) => setState(() {
              _tab = tabs[i];
              _mistakes = false;
            }),
            tabs: [for (final t in tabs) Tab(key: ValueKey('hub-tab-${t.name}'), text: _tabName(t))],
          ),
        ),
        body: Column(key: const ValueKey('learning-hub'), children: [
          if (hasCourses || widget.cards != null)
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (hasCourses) _courseFilter(context, scope),
              if (widget.cards != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Paper.gapL, Paper.gapS, Paper.gapL, 0),
                  child: FilterChip(key: const ValueKey('hub-mistakes-filter'), label: const Text('Mistakes'), selected: _mistakes, onSelected: (v) => setState(() => _mistakes = v)),
                ),
            ]),
          Expanded(
            child: _mistakes && widget.cards != null
                ? HubMistakes(repository: widget.repository, scope: scope, cards: widget.cards!, exams: widget.exams, onOpenNoteAt: widget.onOpenNoteAt)
                : KeyedSubtree(key: ValueKey('hub-page-${shown.name}'), child: _content(shown, scope)),
          ),
        ]),
      ),
    );
  }

  Widget _content(_HubTab tab, HubScope scope) => switch (tab) {
        _HubTab.today => HubTodayTab(
            repository: widget.repository,
            scope: scope,
            planner: widget.planner,
            cards: widget.cards,
            mastery: widget.mastery,
            graphs: widget.graphs,
            masteryLog: widget.masteryLog,
            onOpenNoteAt: widget.onOpenNoteAt,
            onOpenReview: widget.review != null && (widget.onOpenNote != null || widget.onOpenNoteAt != null) ? _openReview : null,
            onShowInGraph: widget.onShowInGraph,
            onShowTopicInGraph: widget.onShowTopicInGraph,
            defaultGraphId: widget.defaultGraphId,
            clock: widget.clock),
        _HubTab.cards => HubCardsTab(repository: widget.repository, cards: widget.cards!, scope: scope, courses: widget.courses, mastery: widget.mastery ?? widget.planner?.mastery, clock: widget.clock, onOpenNoteAt: widget.onOpenNoteAt, shares: widget.shares, ai: widget.ai),
        _HubTab.quizzes => HubQuizzesTab(repository: widget.repository, scope: scope, cards: widget.cards, courses: widget.courses, masteryLog: widget.masteryLog, graphs: widget.graphs, clock: widget.clock),
        _HubTab.exams => HubExamsTab(
            repository: widget.repository,
            scope: scope,
            planner: widget.planner,
            cards: widget.cards,
            courses: widget.courses,
            exams: widget.exams,
            examTools: widget.examTools,
            onOpenNoteAt: widget.onOpenNoteAt,
            onViewPlan: (id) => setState(() => _open = id),
            clock: widget.clock),
        _HubTab.maps => HubMapsTab(service: (widget.maps ?? widget.graphs)!, scope: scope, onOpen: widget.onOpenGraph, onNew: widget.onNewGraph),
      };
}
