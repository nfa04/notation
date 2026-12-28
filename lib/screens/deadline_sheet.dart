import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/course_plans.dart';
import '../review/deadlines.dart';
import '../review/grades.dart';
import '../style/paper_tokens.dart';
import 'course_header.dart' show gradeText;
import 'course_plan_actions.dart';

/// What the person chose in the sheet of a deadline.
enum _DeadlineAction { openCourse, makePlan, openPlan, movePlan, keepPlan }

/// What a deadline is (tapped in the calendar or in "Due next"): the course, the part, when it is due and how much it counts, with
/// what can be done about it. [onOpenCourse] null: the course cannot be opened from here. [planning] null: no study plans.
Future<void> showDeadlineSheet(BuildContext context,
    {required Deadline deadline, required String courseName, void Function(String folderId)? onOpenCourse, CoursePlanning? planning, DateTime Function()? clock}) async {
  // (read when the app starts, so there is nothing to wait for; plans that cannot be read do not keep the sheet shut)
  try {
    await planning?.planner.ensureLoaded();
  } catch (e) {
    debugPrint('reading the study plans for a deadline failed: $e');
    planning = null;
  }
  if (!context.mounted) return;
  final course = deadline.course, part = deadline.part;
  final plan = planning == null ? null : linkedPlan(course, part, planning.courses.links, planning.planner.plans);
  final moved = plan == null ? null : movedDay(plan, part, planning!.courses.links[plan.id], planning.now());
  final action = await showModalBottomSheet<_DeadlineAction>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) {
      final l = MaterialLocalizations.of(context);
      final theme = Theme.of(context);
      final quiet = TextStyle(color: theme.colorScheme.onSurfaceVariant);
      final days = daysUntil(deadline.due, (clock ?? DateTime.now)());
      final when = [
        l.formatFullDate(deadline.due),
        if (deadline.timed) l.formatTimeOfDay(TimeOfDay.fromDateTime(deadline.due), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context)),
      ].join(', ');
      return SingleChildScrollView(
        key: const ValueKey('deadline-sheet'),
        padding: const EdgeInsets.fromLTRB(Paper.gapL, 0, Paper.gapL, Paper.gapXL),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text.verbatim(courseName, style: quiet),
          const SizedBox(height: Paper.gapS),
          Text.verbatim(deadline.part.name, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w300)),
          const SizedBox(height: Paper.gapM),
          Text.verbatim('$when · ${dueWords(days)}', key: const ValueKey('deadline-when')),
          const SizedBox(height: Paper.gapS),
          Text.verbatim(
              deadline.part.counts ? tr('Counts {w} %', {'w': gradeText(GradeScale.percent, deadline.part.weight)}) : tr('Does not count towards the grade'),
              key: const ValueKey('deadline-weight'),
              style: quiet),
          const SizedBox(height: Paper.gapL),
          if (moved != null) ...[
            Text.verbatim(tr('The exam moved to {day}. Change the study plan too?', {'day': l.formatMediumDate(moved)}), key: const ValueKey('deadline-moved')),
            const SizedBox(height: Paper.gapM),
          ],
          Wrap(spacing: Paper.gapM, runSpacing: Paper.gapM, children: [
            if (moved != null)
              FilledButton.tonal(key: const ValueKey('deadline-move-plan'), onPressed: () => Navigator.pop(context, _DeadlineAction.movePlan), child: Text('Change the plan')),
            if (moved != null) TextButton(key: const ValueKey('deadline-keep-plan'), onPressed: () => Navigator.pop(context, _DeadlineAction.keepPlan), child: Text('Keep the plan')),
            if (plan != null)
              TextButton.icon(
                  key: const ValueKey('deadline-open-plan'),
                  onPressed: () => Navigator.pop(context, _DeadlineAction.openPlan),
                  icon: const Icon(Symbols.event_note),
                  label: Text('Open the study plan'))
            else if (planning != null && canPlanFor(course, part, planning.now()))
              TextButton.icon(
                  key: const ValueKey('deadline-make-plan'),
                  onPressed: () => Navigator.pop(context, _DeadlineAction.makePlan),
                  icon: const Icon(Symbols.event_note),
                  label: Text('Make a study plan')),
            if (onOpenCourse != null)
              TextButton.icon(
                  key: const ValueKey('deadline-open-course'),
                  onPressed: () => Navigator.pop(context, _DeadlineAction.openCourse),
                  icon: const Icon(Symbols.folder_open),
                  label: Text('Open the course')),
          ]),
        ]),
      );
    },
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _DeadlineAction.openCourse:
      onOpenCourse!(course.folderId);
    case _DeadlineAction.makePlan:
      await planning!.make(context, course, part, courseName);
    case _DeadlineAction.openPlan:
      await planning!.open(context, plan!.id);
    case _DeadlineAction.movePlan:
      await planning!.move(context, plan!, moved!);
    case _DeadlineAction.keepPlan:
      await planning!.courses.seenDay(plan!.id, moved!);
  }
}
