import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/ai_switch.dart';
import '../app/app_services.dart';
import '../data/card_repository.dart';
import '../data/settings_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/ai_role.dart';
import '../review/course.dart';
import '../review/course_outline.dart';
import '../review/course_plans.dart';
import '../review/mastery.dart';
import '../review/deadlines.dart';
import '../review/study_progress.dart';
import '../style/paper_tokens.dart';
import 'course_outline_screen.dart';
import 'course_plan_actions.dart';
import '../review/grades.dart';
import '../review/mastery_service.dart';
import '../sync/caldav_remote.dart' show DayEvent;
import '../review/mock_exam.dart';
import '../review/timetable.dart';
import 'timetable_screen.dart';
import 'exam_sheet_screen.dart';
import 'mock_exam_screen.dart';
import 'past_papers_screen.dart';
import 'place_finder.dart';
import 'problem_strip.dart';
import 'review_view.dart';

/// The badge of a course whose folder is shared with people: who gave it, or that the person gives it. [owner] is who gave a received share.
String sharedCourseLabel({required bool given, String owner = ''}) => given
    ? tr('Shared course · you give it to others; your grades and answers stay yours')
    : owner.isEmpty
        ? tr('Shared course · your grades and answers stay yours')
        : tr('Shared course from {owner} · your grades and answers stay yours', {'owner': owner});

/// A grade as it is written on [scale] (rounded to two places, without zeros at the end).
String gradeText(GradeScale scale, double grade) {
  final s = grade.toStringAsFixed(scale.step >= 1 ? 0 : 2);
  return s.contains('.') ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '') : s;
}

/// What a student needs on what is left of a course, in words.
String neededText(Course c) {
  final goal = gradeText(c.scale, c.goal);
  return switch (c.grades.neededFor(c.goal)) {
    AlreadyReached() => tr('{goal} is reached whatever comes.', {'goal': goal}),
    NotReachable(:final best) => tr('{goal} is out of reach: the best still possible is {best}.', {'goal': goal, 'best': gradeText(c.scale, best)}),
    NeedGrade(:final grade) => tr('For {goal}: {need} on average on what is left.', {'goal': goal, 'need': gradeText(c.scale, grade)}),
  };
}

/// Above the notes of a folder that is a course: the term and who teaches it, the next lecture, what is due next, the cards of its notes
/// that are due, and how the grade stands.
class CourseHeader extends StatefulWidget {
  final Course course;
  final CourseRepository courses;

  /// The notes in the folder (and its subfolders): their cards are the course's.
  final List<String> noteIds;
  final CardRepository? cards;

  /// The events between two times (for the next lecture); null: no calendar.
  final Future<List<DayEvent>> Function(DateTime from, DateTime to)? events;

  /// Puts a task with a due date in the to-dos; null: not offered.
  final Future<void> Function(String title, DateTime due)? onAddTask;
  final DateTime Function()? clock;

  /// The folder's name (for the title of a practice exam) and where practice exams are kept; null: no practice exams.
  final String name;
  final MockExamRepository? exams;

  /// What a practice exam can use besides the cards (see [startMockExam]).
  final ExamTools examTools;

  /// What is known of the course's notes, for its recall next to the grade; null: not shown.
  final MasteryService? mastery;

  /// Studies the course's notes step by step without a plan ("Study now"); null: not offered.
  final VoidCallback? onStudyNow;

  /// Asks the assistant with the course's notes as what it looks in ("Ask this course"); null: not offered.
  final VoidCallback? onAsk;

  /// The study plans of the course's exams ("Make a study plan", "Open the study plan"); null: none.
  final CoursePlanning? planning;

  /// What to say when the folder of the course is shared with people (see [sharedCourseLabel]); null: it is not.
  final String? shared;

  const CourseHeader({super.key, this.shared, required this.course, required this.courses, required this.noteIds, this.onStudyNow, this.onAsk, this.cards, this.events, this.onAddTask, this.clock, this.name = '', this.exams, this.examTools = const ExamTools(), this.mastery, this.planning});

  @override
  State<CourseHeader> createState() => _CourseHeaderState();
}

class _CourseHeaderState extends State<CourseHeader> {
  int? _due;

  /// How many cards a practice exam could ask.
  int _cards = 0;
  Set<String> _decks = const {};
  DayEvent? _lecture;
  StreamSubscription<void>? _sub;

  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _sub = widget.cards?.changes.listen((_) => _load());
    _load();
  }

  @override
  void didUpdateWidget(CourseHeader old) {
    super.didUpdateWidget(old);
    if (old.noteIds.length != widget.noteIds.length || old.course.eventPattern != widget.course.eventPattern) _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final cards = widget.cards;
    var due = 0, count = 0;
    var decks = const <String>{};
    if (cards != null) {
      decks = await _decksHere(cards);
      due = await cards.dueCount(now: _now(), decks: decks);
      if (widget.exams != null) count = (await examPool(cards, noteIds: widget.noteIds, decks: decks)).length;
    }
    DayEvent? lecture;
    final events = widget.events;
    if (events != null && widget.course.eventPattern.trim().isNotEmpty) {
      try {
        final now = _now();
        final found = [for (final e in await events(now, now.add(const Duration(days: 14)))) if (!e.allDay && e.start.isAfter(now) && widget.course.isEvent(e.title)) e]
          ..sort((a, b) => a.start.compareTo(b.start));
        lecture = found.firstOrNull;
      } catch (_) {
        // (a calendar that cannot be read: no lecture shown)
      }
    }
    if (!mounted) return;
    setState(() {
      _due = due;
      _cards = count;
      _decks = decks;
      _lecture = lecture;
    });
  }

  /// "Timetable" (the weekly slots of the course) and, on a day it has a slot, "Today's lecture note".
  Widget _timetableRow(BuildContext context, AppServices app) => ListenableBuilder(
        listenable: app.timetable!,
        builder: (context, _) {
          final table = app.timetable!.of(widget.course.folderId);
          final today = table?.occurrencesOn(_now()) ?? const <Occurrence>[];
          return Wrap(children: [
            TextButton.icon(
              key: const ValueKey('course-timetable'),
              onPressed: () => showTimetableEditor(context, app.timetable!, widget.course.folderId, templates: app.repository),
              icon: const Icon(Symbols.calendar_view_week),
              label: const Text('Timetable'),
            ),
            if (today.isNotEmpty)
              TextButton.icon(
                key: const ValueKey('course-lecture-note'),
                onPressed: () => openLectureNote(app.repository, app.navigation, app.timetable!, today.first, templates: lectureTemplates(app)),
                icon: const Icon(Symbols.edit_note),
                label: const Text("Open today's lecture note"),
              ),
          ]);
        },
      );

  /// Opens the past papers of the course by question; null: they cannot be read here.
  VoidCallback? get _pastPapers {
    final app = AppScope.maybeOf(context);
    final cards = widget.cards, exams = widget.exams, tools = widget.examTools;
    if (app == null || cards == null || exams == null || tools.papers == null || widget.noteIds.isEmpty) return null;
    return () => Navigator.push(
        context,
        MaterialPageRoute<void>(
            builder: (_) => PastPapersScreen(
                notes: app.repository,
                cards: cards,
                exams: exams,
                courses: widget.courses,
                course: widget.course,
                name: widget.name,
                noteIds: widget.noteIds,
                tools: tools,
                index: () => widget.mastery?.index ?? MasteryIndex.empty,
                find: appPlaceFinder(app),
                clock: widget.clock)));
  }

  /// The decks of this course, as the learning hub has them.
  Future<Set<String>> _decksHere(CardRepository cards) async => courseDecks(await cards.decks(), widget.course.folderId, widget.noteIds);

  /// How well the notes of the course are known today, or that nothing was tested yet; follows the index as it is made again.
  Widget _recall(BuildContext context, TextStyle quiet) => ListenableBuilder(
        listenable: widget.mastery!,
        builder: (context, _) {
          final r = widget.mastery!.index.forNotes(widget.noteIds, _now()).recall;
          return Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text.verbatim(r == null ? tr('Not tested yet') : tr('Recall {r} %', {'r': (r * 100).round()}), key: const ValueKey('course-recall'), style: quiet),
          );
        },
      );

  /// Under an exam of "Next up": the way to make its study plan, or the plan with its readiness (as the plan's own screens work it out),
  /// and the question whether to move it when the exam's day changed.
  Widget _plan(BuildContext context, CoursePlanning planning, Assessment p, TextStyle quiet) => ListenableBuilder(
        listenable: Listenable.merge([planning.courses, planning.planner, ?planning.planner.mastery]),
        builder: (context, _) {
          final planner = planning.planner;
          final course = planning.courses.of(widget.course.folderId) ?? widget.course;
          final plan = linkedPlan(course, p, planning.courses.links, planner.plans);
          final now = planning.now();
          if (plan == null) {
            if (!canPlanFor(course, p, now)) return const SizedBox.shrink();
            return TextButton.icon(
                key: ValueKey('course-plan-make-${p.id}'),
                onPressed: () => planning.make(context, course, p, widget.name),
                icon: const Icon(Symbols.event_note),
                label: const Text('Make a study plan'));
          }
          final current = planner.current();
          final progress = PlanProgress.of(plan, now, current: current?.plan.id == plan.id ? current!.session : null, index: planner.mastery?.index);
          final moved = movedDay(plan, p, planning.courses.links[plan.id], now);
          return Padding(
            padding: const EdgeInsets.only(bottom: Paper.gapS),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: Paper.gapM, children: [
                TextButton.icon(
                    key: ValueKey('course-plan-open-${p.id}'),
                    onPressed: () => planning.open(context, plan.id),
                    icon: const Icon(Symbols.event_note),
                    label: const Text('Open the study plan')),
                if (progress.hasParts)
                  Text.verbatim(tr('Readiness {r} %', {'r': (progress.readiness * 100).round()}), key: ValueKey('course-plan-readiness-${p.id}'), style: quiet),
              ]),
              if (moved != null) ...[
                Text.verbatim(tr('The exam moved to {day}. Change the study plan too?', {'day': MaterialLocalizations.of(context).formatMediumDate(moved)}),
                    key: ValueKey('course-plan-moved-${p.id}')),
                Wrap(spacing: Paper.gapM, children: [
                  TextButton(key: ValueKey('course-plan-move-${p.id}'), onPressed: () => planning.move(context, plan, moved), child: const Text('Change the plan')),
                  TextButton(key: ValueKey('course-plan-keep-${p.id}'), onPressed: () => planning.courses.seenDay(plan.id, moved), child: const Text('Keep the plan')),
                ]),
              ],
            ]),
          );
        },
      );

  @override
  Widget build(BuildContext context) {
    final c = widget.course;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l = MaterialLocalizations.of(context);
    final quiet = TextStyle(color: scheme.onSurfaceVariant, fontSize: 13);
    final avg = c.grades.average;
    final next = c.upcoming(_now()).take(3).toList();
    final facts = [
      if (c.term.isNotEmpty) c.term,
      if (c.credits > 0) trCount(c.credits.round(), '{n} credit', '{n} credits'),
      if (c.teacher.isNotEmpty) c.teacher,
      if (c.room.isNotEmpty) c.room,
    ];
    return Card(
      key: const ValueKey('course-header'),
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // (the button goes on a line of its own, and breaks its words, where large text leaves no room beside the facts)
          SizedBox(
            width: double.infinity,
            child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Symbols.school, color: scheme.primary),
                const SizedBox(width: 8),
                Flexible(child: Text.verbatim(facts.isEmpty ? tr('Course') : facts.join(' · '), style: theme.textTheme.titleSmall)),
              ]),
              TextButton(
                key: const ValueKey('course-details'),
                onPressed: () => showCourseDialog(context, widget.courses, c, onAddTask: widget.onAddTask),
                child: const Text('Course details'),
              ),
            ]),
          ),
          if (widget.shared case final label?)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(children: [
                Icon(Symbols.group, size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(child: Text.verbatim(label, key: const ValueKey('course-shared'), style: quiet)),
              ]),
            ),
          if (_lecture case final e?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text.verbatim(tr('Next lecture: {when}', {'when': '${l.formatMediumDate(e.start)}, ${l.formatTimeOfDay(TimeOfDay.fromDateTime(e.start))}'}),
                  key: const ValueKey('course-next-lecture'), style: quiet),
            ),
          if (AppScope.maybeOf(context) case final app? when app.timetable != null) _timetableRow(context, app),
          CourseSheetLines(course: c, noteIds: widget.noteIds, clock: _now),
          if (widget.onStudyNow != null || widget.onAsk != null || _pastPapers != null)
            Wrap(spacing: 8, children: [
              if (_pastPapers case final open?) TextButton.icon(key: const ValueKey('course-past-papers'), onPressed: open, icon: const Icon(Symbols.history_edu), label: const Text('Past papers')),
              if (widget.onStudyNow != null) TextButton.icon(key: const ValueKey('course-study-now'), onPressed: widget.onStudyNow, icon: const Icon(Symbols.play_arrow), label: const Text('Study now')),
              if (widget.onAsk != null) TextButton.icon(key: const ValueKey('course-ask'), onPressed: widget.onAsk, icon: const Icon(Symbols.auto_awesome), label: const Text('Ask this course')),
            ]),
          const SizedBox(height: 12),
          // (the columns are 260 and 200 wide where there is room, and as wide as the card where there is not: a narrow phone)
          LayoutBuilder(
            builder: (context, box) => Wrap(spacing: 24, runSpacing: 12, children: [
            // the grade
            SizedBox(
              width: math.min(260, box.maxWidth),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Grade', style: quiet),
                Text.verbatim(avg == null ? tr('Nothing graded yet') : gradeText(c.scale, avg),
                    key: const ValueKey('course-grade'),
                    style: theme.textTheme.headlineSmall?.copyWith(color: avg == null ? null : (c.scale.passes(avg) ? scheme.primary : scheme.error))),
                if (avg != null && c.scale.className(avg) != null) Text.verbatim(tr(c.scale.className(avg)!), style: quiet),
                if (c.parts.isNotEmpty) Text.verbatim(neededText(c), key: const ValueKey('course-needed'), style: quiet),
                if (widget.mastery != null) _recall(context, quiet),
              ]),
            ),
            // what comes next
            if (next.isNotEmpty)
              SizedBox(
                width: math.min(260, box.maxWidth),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Next up', style: quiet),
                  for (final p in next) ...[
                    Text.verbatim(p.due == null ? p.name : '${p.name} · ${l.formatShortDate(p.due!)}', key: ValueKey('course-next-${p.id}')),
                    if (widget.planning case final planning? when !isPracticePart(p)) _plan(context, planning, p, quiet),
                    if (p.kind == 'exam' && !isPracticePart(p) && AppScope.maybeOf(context) != null)
                      TextButton(
                          key: ValueKey('course-exam-sheet-${p.id}'),
                          onPressed: () => unawaited(openExamSheet(context,
                              folderId: widget.course.folderId,
                              partId: p.id,
                              title: tr('{name}: exam sheet', {'name': p.name}),
                              noteIds: widget.noteIds,
                              index: widget.mastery == null ? null : () => widget.mastery!.index)),
                          child: const Text('Exam sheet')),
                  ],
                ]),
              ),
            // the cards
            if (widget.cards != null && ((_due ?? 0) > 0 || (widget.exams != null && _cards > 0)))
              SizedBox(
                width: math.min(200, box.maxWidth),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Cards', style: quiet),
                  if ((_due ?? 0) > 0) ...[
                    Text.verbatim(trCount(_due!, '{n} card to review', '{n} cards to review'), key: const ValueKey('course-cards-due')),
                    const SizedBox(height: 4),
                    FilledButton.tonal(
                      key: const ValueKey('course-review'),
                      onPressed: () async {
                        await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: widget.cards!, decks: _decks, clock: widget.clock)));
                        _load();
                      },
                      child: const Text('Review'),
                    ),
                  ],
                  if (widget.exams != null)
                    TextButton(
                      key: const ValueKey('course-mock-exam'),
                      onPressed: () => startMockExam(context,
                          course: c, title: tr('Practice exam: {name}', {'name': widget.name}), noteIds: widget.noteIds, decks: _decks, cards: widget.cards!, exams: widget.exams!, courses: widget.courses, tools: widget.examTools, clock: widget.clock),
                      child: const Text('Practice exam'),
                    ),
                ]),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// The details of a course: the term, the credits, how it is graded, its graded parts, its lectures in the calendar. Saved when closed
/// with Save. With the AI features on it also asks how the assistant helps in the course (see [AiRoleRepository], made here from the
/// settings of [courses]). [outline] is what reading a course outline needs (as the app's services give it when it is left out).
Future<void> showCourseDialog(BuildContext context, CourseRepository courses, Course course,
    {Future<void> Function(String title, DateTime due)? onAddTask, CourseOutlineHost? outline}) async {
  final host = outline ?? CourseOutlineHost.of(context, courses);
  // (the app's own, so that what is chosen here is known everywhere at once)
  final shared = AppScope.maybeOf(context)?.aiRoles;
  final saved = await showDialog<_Saved>(context: context, builder: (_) => _CourseDialog(course: course, settings: courses.settings, onAddTask: onAddTask, outline: host));
  if (saved == null) return;
  if (saved.role case final role?) {
    final roles = shared ?? AiRoleRepository(courses.settings);
    await roles.save(saved.course.folderId, role);
    if (shared == null) roles.dispose();
  }
  await courses.save(saved.course);
  if (saved.read case final read? when context.mounted) await afterOutline(context, host!, saved.course, read);
}

/// What the dialog gives back: the details, the role when it was changed there, and what was read from an outline.
typedef _Saved = ({Course course, AiRole? role, OutlineReading? read});

class _CourseDialog extends StatefulWidget {
  final Course course;
  final SettingsRepository settings;
  final Future<void> Function(String title, DateTime due)? onAddTask;

  final CourseOutlineHost? outline;

  const _CourseDialog({required this.course, required this.settings, this.onAddTask, this.outline});

  @override
  State<_CourseDialog> createState() => _CourseDialogState();
}

class _CourseDialogState extends State<_CourseDialog> {
  late final _term = TextEditingController(text: widget.course.term);
  late final _credits = TextEditingController(text: widget.course.credits > 0 ? gradeText(GradeScale.swiss, widget.course.credits) : '');
  late final _teacher = TextEditingController(text: widget.course.teacher);
  late final _room = TextEditingController(text: widget.course.room);
  late final _events = TextEditingController(text: widget.course.eventPattern);
  late final _target = TextEditingController(text: widget.course.target == null ? '' : gradeText(widget.course.scale, widget.course.target!));
  late var _scale = widget.course.scale;
  late var _parts = [...widget.course.parts];

  /// The role as it was kept and as chosen here; null until it is read, and with the AI features off (the choice is then left out).
  AiRole? _keptRole, _role;

  /// The role to write; null when it was not changed here (one that came by sync meanwhile stays).
  AiRole? get _changedRole => _role == _keptRole ? null : _role;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRole());
  }

  Future<void> _loadRole() async {
    final ai = AiSwitch(widget.settings);
    final roles = AiRoleRepository(widget.settings);
    await ai.load();
    await roles.load();
    if (mounted && ai.enabled) setState(() => _keptRole = _role = roles.roleOf(widget.course.folderId));
    ai.dispose();
    roles.dispose();
  }

  @override
  void dispose() {
    for (final c in [_term, _credits, _teacher, _room, _events, _target]) {
      c.dispose();
    }
    super.dispose();
  }

  static double? _number(String s) => double.tryParse(s.trim().replaceAll(',', '.'));

  Course get _course => widget.course.copyWith(
        term: _term.text.trim(),
        credits: _number(_credits.text) ?? 0,
        teacher: _teacher.text.trim(),
        room: _room.text.trim(),
        scale: _scale,
        target: () => _number(_target.text) == null ? null : _scale.clamp(_number(_target.text)!),
        parts: _parts,
        eventPattern: _events.text.trim(),
      );

  /// What the outline says is confirmed on its own screen, which saves; leaving it changes nothing here.
  Future<void> _readOutline() async {
    final read = await readCourseOutline(context, widget.outline!, _course);
    if (read == null || !mounted) return;
    Navigator.pop<_Saved>(context, (course: read.course, role: _changedRole, read: read.reading));
  }

  Future<void> _editPart([Assessment? part]) async {
    final edited = await showDialog<Assessment>(context: context, builder: (_) => _PartDialog(part: part, scale: _scale));
    if (edited == null) return;
    setState(() {
      final i = _parts.indexWhere((p) => p.id == edited.id);
      i >= 0 ? _parts[i] = edited : _parts.add(edited);
    });
  }

  Widget _field(TextEditingController c, String label, {Key? key, TextInputType? keyboard, String? hint}) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: TextField(key: key, controller: c, keyboardType: keyboard, decoration: InputDecoration(labelText: tr(label), hintText: hint == null ? null : tr(hint), border: const OutlineInputBorder(), isDense: true)),
      );

  /// A dropdown's box, as high as its value needs: with `isDense: false` and `itemHeight: null` a long value wraps (in the box and in
  /// the menu) instead of being cut. The box is as high as a text field while the value takes one line.
  static InputDecoration _choice(String label) =>
      InputDecoration(labelText: tr(label), border: const OutlineInputBorder(), isDense: true, contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2));

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l = MaterialLocalizations.of(context);
    final course = _course;
    final avg = course.grades.average;
    return AlertDialog(
      title: const Text('Course details'),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.outline != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(key: const ValueKey('course-outline'), icon: const Icon(Symbols.document_scanner), label: const Text('Read a course outline'), onPressed: _readOutline),
            ),
          _field(_term, 'Term', key: const ValueKey('course-term'), hint: 'Autumn 2026'),
          Row(children: [
            Expanded(child: _field(_credits, 'Credits', key: const ValueKey('course-credits'), keyboard: const TextInputType.numberWithOptions(decimal: true))),
            const SizedBox(width: 8),
            Expanded(child: _field(_room, 'Room', key: const ValueKey('course-room'))),
          ]),
          _field(_teacher, 'Teacher', key: const ValueKey('course-teacher')),
          _field(_events, 'Its events in the calendar are called', key: const ValueKey('course-events'), hint: 'Linear Algebra*  (* stands for anything)'),
          const SizedBox(height: 8),
          DropdownButtonFormField<GradeScale>(
            key: const ValueKey('course-scale'),
            initialValue: _scale,
            isExpanded: true,
            isDense: false,
            itemHeight: null,
            decoration: _choice('Grades'),
            items: [for (final s in GradeScale.values) DropdownMenuItem(value: s, child: Text(s.label))],
            onChanged: (s) => setState(() => _scale = s ?? _scale),
          ),
          const SizedBox(height: 8),
          _field(_target, 'Grade I aim for', key: const ValueKey('course-target'), keyboard: const TextInputType.numberWithOptions(decimal: true), hint: 'empty: passing'),
          if (_role case final role?) ...[
            const SizedBox(height: Paper.gapM),
            DropdownButtonFormField<AiRole>(
              key: const ValueKey('course-ai-role'),
              initialValue: role,
              isExpanded: true,
              isDense: false,
              itemHeight: null,
              decoration: _choice('How the assistant helps'),
              items: [for (final r in AiRole.values) DropdownMenuItem(value: r, child: Text(r.title))],
              onChanged: (r) => setState(() => _role = r ?? _role),
            ),
            const SizedBox(height: Paper.gapS),
            Text(role.description, key: const ValueKey('course-ai-role-hint'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          ],
          const SizedBox(height: Paper.gapM),
          Row(children: [
            Expanded(child: Text('Graded parts', style: Theme.of(context).textTheme.titleSmall)),
            TextButton.icon(key: const ValueKey('course-add-part'), icon: const Icon(Symbols.add), label: const Text('Add'), onPressed: _editPart),
          ]),
          if (_parts.isEmpty)
            Text('Add the exams, assignments and other parts that make the grade, with how much each counts.', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
          for (final p in _parts)
            ListTile(
              key: ValueKey('course-part-${p.id}'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text.verbatim(p.name),
              subtitle: Text.verbatim([
                '${gradeText(GradeScale.percent, p.weight)} %',
                if (p.due != null) l.formatShortDate(p.due!),
                if (p.gradeOn(_scale) case final g?) tr('grade {g}', {'g': gradeText(_scale, g)}),
                if (!p.counts) tr('practice'),
              ].join(' · ')),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (widget.onAddTask != null && p.due != null && p.gradeOn(_scale) == null)
                  IconButton(
                    tooltip: tr('Add to my tasks'),
                    icon: const Icon(Symbols.add_task),
                    onPressed: () async {
                      await widget.onAddTask!(p.name, p.due!);
                      if (context.mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text.verbatim(tr('"{name}" is in your tasks', {'name': p.name}))));
                    },
                  ),
                IconButton(tooltip: tr('Remove'), icon: const Icon(Symbols.delete_outline), onPressed: () => setState(() => _parts = [for (final x in _parts) if (x.id != p.id) x])),
              ]),
              onTap: () => _editPart(p),
            ),
          if (avg != null) ...[
            const SizedBox(height: 8),
            Text.verbatim('${tr('Grade so far: {g}', {'g': gradeText(_scale, avg)})}. ${neededText(course)}', key: const ValueKey('course-dialog-grade')),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('course-save'), onPressed: () => Navigator.pop<_Saved>(context, (course: _course, role: _changedRole, read: null)), child: const Text('Save')),
      ],
    );
  }
}

/// One graded part: its name, kind, weight, day, and the grade (or the points) it got.
class _PartDialog extends StatefulWidget {
  final Assessment? part;
  final GradeScale scale;

  const _PartDialog({this.part, required this.scale});

  @override
  State<_PartDialog> createState() => _PartDialogState();
}

class _PartDialogState extends State<_PartDialog> {
  static const kinds = ['exam', 'assignment', 'quiz', 'lab', 'other'];
  late final _name = TextEditingController(text: widget.part?.name ?? '');
  late final _weight = TextEditingController(text: widget.part == null ? '' : gradeText(GradeScale.percent, widget.part!.weight));
  late final _grade = TextEditingController(text: widget.part?.grade == null ? '' : gradeText(widget.scale, widget.part!.grade!));
  late final _points = TextEditingController(text: widget.part?.points == null ? '' : gradeText(GradeScale.swiss, widget.part!.points!));
  late final _max = TextEditingController(text: widget.part?.maxPoints == null ? '' : gradeText(GradeScale.swiss, widget.part!.maxPoints!));
  late var _kind = widget.part?.kind ?? 'exam';
  late var _due = widget.part?.due;
  late var _counts = widget.part?.counts ?? true;

  @override
  void dispose() {
    for (final c in [_name, _weight, _grade, _points, _max]) {
      c.dispose();
    }
    super.dispose();
  }

  static double? _number(String s) => double.tryParse(s.trim().replaceAll(',', '.'));

  static String _kindLabel(String k) => switch (k) {
        'exam' => tr('Exam'),
        'assignment' => tr('Assignment'),
        'quiz' => tr('Quiz'),
        'lab' => tr('Lab'),
        _ => tr('Other'),
      };

  @override
  Widget build(BuildContext context) {
    final l = MaterialLocalizations.of(context);
    InputDecoration deco(String label, {String? hint}) => InputDecoration(labelText: tr(label), hintText: hint == null ? null : tr(hint), border: const OutlineInputBorder(), isDense: true);
    const numbers = TextInputType.numberWithOptions(decimal: true);
    return AlertDialog(
      title: Text(widget.part == null ? 'New graded part' : 'Graded part'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(key: const ValueKey('part-name'), controller: _name, autofocus: widget.part == null, decoration: deco('Name', hint: 'Midterm'), onChanged: (_) => setState(() {})),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _kind,
                isExpanded: true,
                decoration: deco('Kind'),
                items: [for (final k in kinds) DropdownMenuItem(value: k, child: Text.verbatim(_kindLabel(k)))],
                onChanged: (k) => setState(() => _kind = k ?? _kind),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(child: TextField(key: const ValueKey('part-weight'), controller: _weight, keyboardType: numbers, decoration: deco('Counts (%)'))),
          ]),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('part-due'),
            icon: const Icon(Symbols.event, size: 18),
            label: Text.verbatim(_due == null ? tr('No date') : l.formatMediumDate(_due!)),
            onPressed: () async {
              final now = DateTime.now();
              final d = await showDatePicker(context: context, initialDate: _due ?? now, firstDate: DateTime(now.year - 5), lastDate: DateTime(now.year + 5));
              if (d != null) setState(() => _due = d);
            },
          ),
          const SizedBox(height: 12),
          Text.verbatim(tr('The grade it got ({scale}), or the points:', {'scale': tr(widget.scale.label)}), style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: TextField(key: const ValueKey('part-grade'), controller: _grade, keyboardType: numbers, decoration: deco('Grade'))),
            const SizedBox(width: 8),
            Expanded(child: TextField(key: const ValueKey('part-points'), controller: _points, keyboardType: numbers, decoration: deco('Points'))),
            const SizedBox(width: 4),
            const Text('/'),
            const SizedBox(width: 4),
            Expanded(child: TextField(key: const ValueKey('part-max'), controller: _max, keyboardType: numbers, decoration: deco('of'))),
          ]),
          SwitchListTile.adaptive(
            key: const ValueKey('part-counts'),
            contentPadding: EdgeInsets.zero,
            value: _counts,
            onChanged: (v) => setState(() => _counts = v),
            title: const Text('Counts towards the grade'),
            subtitle: const Text('Off for a practice exam.'),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('part-save'),
          onPressed: _name.text.trim().isEmpty
              ? null
              : () => Navigator.pop(
                    context,
                    Assessment(
                      id: widget.part?.id ?? DateTime.now().microsecondsSinceEpoch.toRadixString(36),
                      name: _name.text.trim(),
                      kind: _kind,
                      weight: (_number(_weight.text) ?? 1).clamp(0, 1000).toDouble(),
                      due: _due,
                      grade: _number(_grade.text),
                      points: _number(_points.text),
                      maxPoints: _number(_max.text),
                      counts: _counts,
                    ),
                  ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
