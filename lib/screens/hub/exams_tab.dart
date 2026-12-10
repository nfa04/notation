import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../data/card_repository.dart';
import '../../data/note_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../review/course.dart';
import '../../review/mock_exam.dart';
import '../../review/study_planner.dart';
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
    final courses = widget.courses?.courses.values.toList() ?? const <Course>[];
    final plans = planner == null ? const <StudyPlanEntry>[] : [for (final p in planner.plans) if (scope.hasPlan(p) && hubMatches(p.name, _query)) p];
    String examName(MockExam e) => scope.folderNames[e.courseId] ?? e.title;
    final past = [for (final e in _past) if ((scope.all || e.courseId == scope.courseId) && hubMatches('${examName(e)} ${e.title}', _query)) e];
    final ways = <HubNew>[
      if (planner != null) (key: 'new-study-plan', icon: Symbols.event_note, label: tr('New plan'), onPressed: () => newStudyPlan(context, planner, widget.repository, clock: widget.clock)),
      if (_examsOn && courses.isNotEmpty) (key: 'new-mock-exam', icon: Symbols.quiz, label: tr('New practice exam'), onPressed: _newPracticeExam),
    ];
    return HubList(children: [
      HubToolbar(name: 'exams', onSearch: (q) => setState(() => _query = q), newButton: ways.isEmpty ? null : HubNewButton(name: 'exams', ways: ways)),
      if (planner != null) ...[
        if (planner.plans.isEmpty)
          HubQuiet(tr('Say what the exam is, when it is and what to study for it. The app cuts the material into parts, finds free times in your calendar and shows you the sessions. Nothing goes in your calendar until you approve it.'),
              key: const ValueKey('study-plans-empty'))
        else if (plans.isEmpty)
          HubQuiet(tr('Nothing matches')),
        for (final p in plans)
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
      ],
      if (_examsOn && (courses.isNotEmpty || _past.isNotEmpty)) ...[
        Padding(padding: const EdgeInsets.only(top: 16, bottom: 4), child: Text.verbatim(tr('Practice exams'), style: Theme.of(context).textTheme.titleSmall)),
        if (_past.isEmpty) HubQuiet(tr('No practice exams yet.'), key: const ValueKey('hub-no-mock-exams')) else if (past.isEmpty) HubQuiet(tr('Nothing matches')),
        for (final e in past)
          ListTile(
            key: ValueKey('hub-mock-${e.id}'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            leading: const Icon(Symbols.quiz),
            title: Text.verbatim(examName(e), maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text.verbatim(
                '${e.startedAt == null ? '' : '${MaterialLocalizations.of(context).formatMediumDate(e.startedAt!)} · '}${e.score == null ? (e.finished ? tr('Not marked yet') : tr('Under way')) : '${(e.score! * 100).round()} %'}',
                key: ValueKey('hub-mock-line-${e.id}'),
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            trailing: const Icon(Symbols.chevron_right),
            onTap: () async {
              await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MockExamScreen(exam: e, cards: widget.cards!, exams: widget.exams!, courses: widget.courses!, mastery: widget.examTools.mastery, clock: widget.clock)));
              unawaited(_load());
            },
          ),
      ],
    ]);
  }

  /// Starts a practice exam for the course the hub is narrowed to, else for one that is asked for.
  Future<void> _newPracticeExam() async {
    final courses = widget.courses!.courses.values.toList();
    if (courses.isEmpty) return;
    final names = widget.scope.folderNames;
    Course? course = widget.scope.course ?? (courses.length == 1 ? courses.single : null);
    course ??= await showDialog<Course>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Which course?'),
        children: [
          for (final c in courses)
            SimpleDialogOption(key: ValueKey('mock-course-${c.folderId}'), onPressed: () => Navigator.pop(context, c), child: Text.verbatim(names[c.folderId] ?? tr('A deleted folder'))),
        ],
      ),
    );
    if (course == null || !mounted) return;
    // the notes of the course: those in its folder and its subfolders
    final scope = HubScope(courseId: course.folderId, notes: await widget.repository.listNotes(), folders: await widget.repository.listFolders());
    if (!mounted) return;
    await startMockExam(context,
        course: course,
        title: tr('Practice exam: {name}', {'name': scope.folderNames[course.folderId] ?? ''}),
        noteIds: [for (final n in scope.notes) if (scope.hasNote(n.id)) n.id],
        cards: widget.cards!,
        exams: widget.exams!,
        courses: widget.courses!,
        tools: widget.examTools,
        clock: widget.clock);
    unawaited(_load());
  }
}
