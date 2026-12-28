import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../data/card_repository.dart';
import '../../data/note_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../style/platform_dialog.dart';
import '../../review/course.dart';
import '../../review/course_plans.dart';
import '../../review/deadlines.dart';
import '../../review/mock_exam.dart';
import '../../review/study_planner.dart';
import '../exam_questions.dart';
import '../mock_exam_screen.dart';
import '../study_plan_screen.dart';
import '../study_session_screen.dart';
import 'common.dart';

/// The plans for exams and the practice exams. [planner] null: no plans; [exams] null (or no [cards], [courses]): no practice exams.
class HubExamsTab extends StatefulWidget {
  final NoteRepository repository;
  final StudyPlanner? planner;
  final CardRepository? cards;
  final CourseRepository? courses;
  final MockExamRepository? exams;
  final ExamTools examTools;
  final HubScope scope;
  final OpenNoteAt? onOpenNoteAt;
  final void Function(String planId) onViewPlan;
  final DateTime Function()? clock;

  const HubExamsTab({super.key, required this.repository, required this.scope, required this.onViewPlan, this.planner, this.cards, this.courses, this.exams, this.examTools = const ExamTools(), this.onOpenNoteAt, this.clock});

  @override
  State<HubExamsTab> createState() => _HubExamsTabState();
}

class _HubExamsTabState extends State<HubExamsTab> {
  /// The practice exams made so far, the latest first.
  List<MockExam> _past = const [];
  var _query = '';

  bool get _examsOn => widget.exams != null && widget.cards != null && widget.courses != null;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final past = await widget.exams?.all() ?? const <MockExam>[];
    if (mounted) setState(() => _past = past);
  }

  @override
  Widget build(BuildContext context) {
    final planner = widget.planner;
    final scope = widget.scope;
    final plans = planner == null ? const <StudyPlanEntry>[] : [for (final p in planner.plans) if (scope.hasPlan(p) && hubMatches(p.name, _query)) p];
    String examName(MockExam e) => e.named ? e.title : scope.folderNames[e.courseId] ?? e.title;
    final past = [for (final e in _past) if ((scope.all || e.courseId == scope.courseId) && hubMatches('${examName(e)} ${e.title}', _query)) e];
    final ways = <HubNew>[
      if (planner != null) (key: 'new-study-plan', icon: Symbols.event_note, label: tr('New plan'), onPressed: () => newStudyPlan(context, planner, widget.repository, clock: widget.clock)),
      if (_examsOn) (key: 'new-mock-exam', icon: Symbols.quiz, label: tr('New practice exam'), onPressed: () => _newPracticeExam()),
    ];
    return HubList(children: [
      HubToolbar(name: 'exams', onSearch: (q) => setState(() => _query = q), newButton: ways.isEmpty ? null : HubNewButton(name: 'exams', ways: ways)),
      if (planner != null) ...[
        if (planner.plans.isEmpty)
          HubQuiet(tr('Say what the exam is, when it is and what to study for it. The app cuts the material into parts, finds free times in your calendar and shows you the sessions. Nothing goes in your calendar until you approve it.'),
              key: const ValueKey('study-plans-empty'))
        else if (plans.isEmpty)
          HubQuiet(tr('Nothing matches')),
        for (final p in plans) ...[
          StudyPlanCard(
              key: ValueKey('hub-plan-${p.id}'),
              planner: planner,
              repository: widget.repository,
              entry: p,
              now: (widget.clock ?? DateTime.now)(),
              clock: widget.clock,
              cards: widget.cards,
              onOpenNoteAt: widget.onOpenNoteAt,
              onView: () => widget.onViewPlan(p.id)),
          ?_practiceOf(p),
        ],
      ],
      if (_examsOn) ...[
        Padding(padding: const EdgeInsets.only(top: 16, bottom: 4), child: Text.verbatim(tr('Practice exams'), style: Theme.of(context).textTheme.titleSmall)),
        if (_past.isEmpty) HubQuiet(tr('No practice exams yet.'), key: const ValueKey('hub-no-mock-exams')) else if (past.isEmpty) HubQuiet(tr('Nothing matches')),
        for (final e in past)
          ListTile(
            key: ValueKey('hub-mock-${e.id}'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            leading: const Icon(Symbols.quiz),
            title: Text.verbatim(examName(e), maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text.verbatim(
                '${_planNameFor(e)}${e.startedAt == null ? '' : '${MaterialLocalizations.of(context).formatMediumDate(e.startedAt!)} · '}${e.score == null ? (e.finished ? tr('Not marked yet') : e.started ? tr('Under way') : tr('Not started')) : '${(e.score! * 100).round()} %'}',
                key: ValueKey('hub-mock-line-${e.id}'),
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            trailing: PopupMenuButton<String>(
              key: ValueKey('hub-mock-menu-${e.id}'),
              tooltip: tr('More'),
              onSelected: (v) => switch (v) {
                'rename' => _rename(e),
                'retake' => _then(retakeMockExam(context, exam: e, cards: widget.cards!, exams: widget.exams!, courses: widget.courses!, tools: widget.examTools, clock: widget.clock)),
                'questions' => _then(editExamQuestions(context, exam: e, cards: widget.cards!, exams: widget.exams!, courses: widget.courses!, tools: widget.examTools, clock: widget.clock)),
                _ => _delete(e),
              },
              itemBuilder: (_) => [
                const PopupMenuItem(key: ValueKey('mock-rename'), value: 'rename', child: Text('Rename...')),
                if (e.marked) const PopupMenuItem(key: ValueKey('mock-retake'), value: 'retake', child: Text('Retake')),
                const PopupMenuItem(key: ValueKey('mock-questions'), value: 'questions', child: Text('Edit questions...')),
                const PopupMenuItem(key: ValueKey('mock-delete'), value: 'delete', child: Text('Delete')),
              ],
            ),
            onTap: () => _then(openMockExam(context, exam: e, cards: widget.cards!, exams: widget.exams!, courses: widget.courses!, tools: widget.examTools, clock: widget.clock)),
          ),
      ],
    ]);
  }

  /// Under a plan of a course: its latest practice exam, or the way to start one; null when there are none to offer.
  Widget? _practiceOf(StudyPlanEntry plan) {
    final course = _examsOn ? widget.courses!.courses.values.where((c) => c.plans.contains(plan.id)).firstOrNull : null;
    if (course == null) return null;
    final latest = _past.where((e) => e.courseId == course.folderId).firstOrNull;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        key: ValueKey('hub-plan-practice-${plan.id}'),
        icon: const Icon(Symbols.quiz),
        onPressed: () => latest == null
            ? unawaited(_newPracticeExam(course))
            : unawaited(_then(openMockExam(context, exam: latest, cards: widget.cards!, exams: widget.exams!, courses: widget.courses!, tools: widget.examTools, clock: widget.clock))),
        label: Text.verbatim(latest == null
            ? tr('Practice exam')
            : tr('Latest practice exam: {result}', {'result': latest.score == null ? (latest.finished ? tr('Not marked yet') : latest.started ? tr('Under way') : tr('Not started')) : '${(latest.score! * 100).round()} %'})),
      ),
    );
  }

  /// Before the line of a practice exam of a course: the name of the plan for the course's next exam ('' when there is none).
  String _planNameFor(MockExam e) {
    final planner = widget.planner, course = widget.courses?.of(e.courseId);
    if (planner == null || course == null) return '';
    final now = (widget.clock ?? DateTime.now)();
    for (final d in deadlinesOf([course])) {
      final plan = d.part.kind == 'exam' && daysUntil(d.due, now) >= 0 ? linkedPlan(course, d.part, widget.courses!.links, planner.plans) : null;
      if (plan != null) return '${tr('For {name}', {'name': plan.name})} · ';
    }
    return '';
  }

  /// Reads the exams again once [work] is done.
  Future<void> _then(Future<void> work) async {
    await work;
    if (mounted) await _load();
  }

  Future<void> _rename(MockExam e) async {
    final title = await askExamTitle(context, e.named ? e.title : widget.scope.folderNames[e.courseId] ?? e.title);
    if (title == null) return;
    // (as it is now: the list may be older than the exam)
    final now = await widget.exams!.load(e.id);
    if (now == null) return;
    await widget.exams!.save(now.copyWith(title: title, named: true));
    final course = widget.courses!.of(now.courseId);
    if (course != null) await widget.courses!.save(course.copyWith(parts: [for (final p in course.parts) p.id == 'mock-${now.id}' ? p.copyWith(name: title) : p]));
    if (mounted) await _load();
  }

  Future<void> _delete(MockExam e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: const Text('Delete this practice exam?'),
        content: const Text('The exam and its result are deleted on all your devices. The questions you got wrong stay as cards.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('mock-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    final now = await widget.exams!.load(e.id) ?? e;
    await deleteMockExam(widget.cards!, widget.exams!, now);
    final course = widget.courses!.of(now.courseId);
    if (course != null && course.parts.any((p) => p.id == 'mock-${now.id}')) {
      await widget.courses!.save(course.copyWith(parts: [for (final p in course.parts) if (p.id != 'mock-${now.id}') p]));
    }
    if (mounted) await _load();
  }

  /// Starts a practice exam for the course the hub is narrowed to, else for the course or the decks that are asked for.
  Future<void> _newPracticeExam([Course? of]) async {
    final courses = widget.courses!.courses.values.toList();
    final names = widget.scope.folderNames;
    final notes = await widget.repository.listNotes();
    final folders = await widget.repository.listFolders();
    final info = await widget.cards!.decks();
    // the notes of a course: those in its folder and its subfolders
    List<String> notesOf(Course c) {
      final scope = HubScope(courseId: c.folderId, notes: notes, folders: folders);
      return [for (final n in notes) if (scope.hasNote(n.id)) n.id];
    }

    var course = of ?? widget.scope.course;
    var decks = const <String>{};
    if (course == null) {
      final loaded = await loadHubDecks(widget.cards!, (widget.clock ?? DateTime.now)());
      if (!mounted) return;
      final titles = {for (final n in notes) n.id: n.shownTitle};
      final choices = [for (final d in loaded.decks) if (d.count > 0) (group: d.group, name: deckName(d.group, titles, info))]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      // (the one course goes straight to the setup when there is no card outside it)
      final only = courses.length == 1 ? courses.single : null;
      final inOnly = only == null ? const <String>{} : courseDecks(info, only.folderId, notesOf(only));
      if (only != null && choices.every((d) => inOnly.contains(d.group))) {
        course = only;
      } else if (courses.isNotEmpty) {
        final answer = await showDialog<({Course? course})>(
          context: context,
          builder: (context) => SimpleDialog(
            title: const Text('Which course?'),
            children: [
              for (final c in courses)
                SimpleDialogOption(key: ValueKey('mock-course-${c.folderId}'), onPressed: () => Navigator.pop(context, (course: c)), child: Text.verbatim(names[c.folderId] ?? tr('A deleted folder'))),
              if (choices.isNotEmpty) SimpleDialogOption(key: const ValueKey('mock-course-none'), onPressed: () => Navigator.pop(context, (course: null)), child: const Text('No course: choose decks...')),
            ],
          ),
        );
        if (answer == null) return;
        course = answer.course;
      }
      if (course == null && choices.isNotEmpty) {
        if (!mounted) return;
        final chosen = await pickExamDecks(context, choices);
        if (chosen == null) return;
        decks = chosen;
      }
      if (course == null) {
        final one = decks.length == 1 ? [for (final d in choices) if (d.group == decks.single) d.name].firstOrNull : null;
        if (!mounted) return;
        await _then(startMockExam(context,
            title: one == null ? tr('Practice exam') : tr('Practice exam: {name}', {'name': one}),
            decks: decks,
            cards: widget.cards!,
            exams: widget.exams!,
            courses: widget.courses!,
            tools: widget.examTools,
            clock: widget.clock));
        return;
      }
    }
    if (!mounted) return;
    final noteIds = notesOf(course);
    await _then(startMockExam(context,
        course: course,
        title: tr('Practice exam: {name}', {'name': names[course.folderId] ?? ''}),
        noteIds: noteIds,
        decks: courseDecks(info, course.folderId, noteIds),
        cards: widget.cards!,
        exams: widget.exams!,
        courses: widget.courses!,
        tools: widget.examTools,
        clock: widget.clock));
  }
}
