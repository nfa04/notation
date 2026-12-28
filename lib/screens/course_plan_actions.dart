import 'package:flutter/material.dart' hide Text;

import '../ai/chat_scope.dart';
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/course.dart';
import '../review/course_plans.dart';
import '../review/grades.dart';
import '../review/study_planner.dart';
import '../style/platform_dialog.dart';
import 'study_plan_detail.dart';
import 'study_plan_screen.dart';
import 'study_session_screen.dart' show OpenNoteAt;

/// What the screens of a course's exams need of the study plans (see [planActions]).
class CoursePlanning {
  final StudyPlanner planner;
  final CourseRepository courses;
  final NoteRepository repository;
  final CardRepository? cards;
  final OpenNoteAt? onOpenNoteAt;
  final DateTime Function()? clock;

  const CoursePlanning({required this.planner, required this.courses, required this.repository, this.cards, this.onOpenNoteAt, this.clock});

  DateTime now() => (clock ?? DateTime.now)();

  /// Opens the page of the plan [planId].
  Future<void> open(BuildContext context, String planId) => Navigator.push(
      context, MaterialPageRoute<void>(builder: (_) => StudyPlanDetail(planner: planner, planId: planId, clock: clock, cards: cards, onOpenNoteAt: onOpenNoteAt)));

  /// The setup of a new plan for [part] of [course], called [courseName]: the name, the exam day and the course's notes are filled in.
  /// The plan is linked when it is saved; leaving without saving links nothing. A plan made by hand for that day is offered first.
  Future<void> make(BuildContext context, Course course, Assessment part, String courseName) async {
    await planner.ensureLoaded();
    final notes = await ChatScope([ScopeItem(ScopeKind.course, id: course.folderId)]).notes(repository);
    if (!context.mounted) return;
    final mine = planToLink(course, part, courses.links, planner.plans, notes);
    if (mine != null) {
      final link = await showDialog<bool>(
        context: context,
        builder: (context) => PlatformAlertDialog(
          title: const Text('There is a plan for that day'),
          content: Text.verbatim(tr('The study plan "{name}" is for the same day. Use it for this exam?', {'name': mine.name})),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            TextButton(key: const ValueKey('plan-make-new'), onPressed: () => Navigator.pop(context, false), child: const Text('Make a new one')),
            FilledButton(key: const ValueKey('plan-link'), onPressed: () => Navigator.pop(context, true), child: const Text('Use this plan')),
          ],
        ),
      );
      if (link == null || !context.mounted) return;
      if (link) return courses.linkPlan(course.folderId, part.id, mine.id, part.due!);
    }
    final due = part.due!;
    final at = due.hour * 60 + due.minute;
    await newStudyPlanFor(context, planner, repository,
        name: '$courseName · ${part.name}',
        exam: DateTime(due.year, due.month, due.day),
        examTime: at == 0 ? null : at,
        folderId: course.folderId,
        clock: clock,
        onSaved: (planId) => courses.linkPlan(course.folderId, part.id, planId, due));
  }

  /// Makes the plan again for the exam's new day [day], as the planner does: the sessions are proposed and nothing changes until approved.
  Future<void> move(BuildContext context, StudyPlanEntry plan, DateTime day) async {
    final proposal = await planner.propose(plan.copyWith(exam: day));
    if (!context.mounted) return;
    await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => StudyProposalPage(planner: planner, proposal: proposal, clock: clock)));
    if (planner.plans.any((e) => e.id == plan.id && e.exam == day)) await courses.seenDay(plan.id, day);
  }
}
