/// The ready-made jobs of an empty conversation, and what one of them will do, shown before it starts. Nothing is sent to any model from
/// here until "Start" is tapped.
library;

import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/assistant_chat.dart';
import '../ai/student_context.dart';
import '../ai/study_makers.dart';
import 'package:notation_content/data/note_data.dart';
import '../jobs/job.dart';
import '../jobs/ready_jobs.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../util/user_message.dart';
import 'job_desk.dart';
import '../widgets/note_picker_dialog.dart';

/// An exam that is ahead: what it is called, when, and the notes of its topics.
class JobExam {
  final String name;
  final DateTime day;
  final int days;
  final Set<String> notes;
  const JobExam(this.name, this.day, this.days, this.notes);
}

/// What is known when the ready-made jobs are offered.
class JobFacts {
  /// Every note that is not in the trash, locked ones too (they are counted, never named).
  final Map<String, NoteSummary> all;

  /// The notes that may be read and are sources of the chat.
  final Set<String> open;
  final String? noteId;
  final JobExam? exam;

  /// The weak places, worked out on the device also when the tutor is not to use them.
  final List<WeakPlace> weak;

  /// The notes changed in the last seven days.
  final Set<String> week;

  /// Whether what is remembered of the person may show ("Let the tutor use this").
  final bool recall;

  const JobFacts({required this.all, required this.open, this.noteId, this.exam, this.weak = const [], this.week = const {}, this.recall = true});
}

/// The notes of the course the note [noteId] is in (its folder and the folders under it); empty when it is in none.
Future<({String name, Set<String> notes})> _courseOf(JobDesk desk, Map<String, NoteSummary> all, String noteId) async {
  const none = (name: '', notes: <String>{});
  final courses = desk.courses;
  if (courses == null) return none;
  final folders = {for (final f in await desk.notes.listFolders()) f.id: f};
  var at = all[noteId]?.folderId;
  final seen = <String>{};
  while (at != null && seen.add(at) && courses.of(at) == null) {
    at = folders[at]?.parentId;
  }
  if (at == null || courses.of(at) == null) return none;
  final inside = {at};
  var grown = true;
  while (grown) {
    grown = false;
    for (final f in folders.values) {
      if (f.parentId != null && inside.contains(f.parentId) && inside.add(f.id)) grown = true;
    }
  }
  return (name: folders[at]?.name ?? '', notes: {for (final n in all.values) if (inside.contains(n.folderId)) n.id});
}

/// Reads what the ready-made jobs go by. [within]: the sources of the chat (null: all notes).
Future<JobFacts> readJobFacts(JobDesk desk, {String? noteId, Set<String>? within}) async {
  final all = {for (final n in await desk.notes.listNotes()) n.id: n};
  final open = (await desk.makers.readable({...all.keys})).where((id) => within == null || within.contains(id)).toSet();
  final here = noteId != null && open.contains(noteId) ? noteId : null;
  final now = desk.now();
  final today = DateTime(now.year, now.month, now.day);
  final recall = await desk.notes.settings.get(StudentContextSource.settingKey) != '0';

  JobExam? exam;
  final planner = desk.planner;
  if (planner != null) {
    await planner.ensureLoaded();
    final locked = [for (final n in all.values) if (n.locked && n.title.trim().length >= 3) StudentContextSource.oneLine(n.title).toLowerCase()];
    final ahead = [for (final e in planner.plans) if (e.exam.isAfter(today)) e]..sort((a, b) => a.exam.compareTo(b.exam));
    for (final e in ahead) {
      var notes = {for (final u in e.units) if (u.included) u.noteId, ...?e.cardSources}.where(all.containsKey).toSet();
      // (an exam without topics: the open note's course, else the open note)
      if (notes.isEmpty && here != null) notes = (await _courseOf(desk, all, here)).notes;
      if (notes.isEmpty && here != null) notes = {here};
      if (notes.isNotEmpty && !notes.any(open.contains)) continue;
      if (notes.isEmpty) continue;
      var name = StudentContextSource.oneLine(e.name);
      if (name.isEmpty || locked.any(name.toLowerCase().contains)) name = tr('Exam');
      final days = DateTime.utc(e.exam.year, e.exam.month, e.exam.day).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
      exam = JobExam(name, DateTime(e.exam.year, e.exam.month, e.exam.day), days, notes);
      break;
    }
  }

  final source = StudentContextSource(notes: desk.notes, cards: desk.cards, log: desk.mastery, asked: true, now: desk.now);
  final List<WeakPlace> weak;
  try {
    weak = (await source.read(noteId: here, within: open)).weak;
  } finally {
    source.dispose();
  }
  final since = now.subtract(const Duration(days: 7));
  final week = {for (final n in all.values) if (open.contains(n.id) && n.updatedAt.isAfter(since)) n.id};
  return JobFacts(all: all, open: open, noteId: here, exam: exam, weak: weak, week: week.take(MakerCall.maxAtOnce).toSet(), recall: recall);
}

String _examLine(JobExam e) => tr(e.days == 1 ? '{name}, in {n} day' : '{name}, in {n} days', {'name': e.name, 'n': e.days});

/// The ready-made job of [kind] over the notes [notes] (all of them readable); null when there is nothing to do.
StudyJob? readyJob(JobKind kind, JobFacts facts, Set<String> notes, DateTime now, {bool sessions = true}) {
  final title = notes.length == 1 ? StudentContextSource.oneLine(facts.all[notes.single]?.title ?? '') : '';
  return switch (kind) {
    JobKind.exam => examJob(now: now, notes: notes, course: facts.exam?.name ?? '', examDay: sessions ? facts.exam?.day : null, weak: facts.weak),
    JobKind.lecture => lectureJob(now: now, notes: notes, title: title),
    JobKind.studySet => studySetJob(now: now, noteId: notes.firstOrNull ?? '', title: title),
    JobKind.weekly => weeklyJob(now: now, notes: notes, weak: facts.weak, examDay: sessions ? facts.exam?.day : null),
    JobKind.asked => null,
  };
}

/// The notes a ready-made job is offered with (null: it is not offered). [beside]: the chat is beside a note.
Set<String>? _offered(JobKind kind, JobFacts facts, bool beside) => switch (kind) {
      JobKind.exam => facts.exam?.notes,
      // (in a chat over many notes the person picks them)
      JobKind.lecture => beside ? (facts.noteId == null ? null : {facts.noteId!}) : const {},
      JobKind.studySet => beside && facts.noteId != null ? {facts.noteId!} : null,
      JobKind.weekly => facts.week.isNotEmpty || (facts.recall && facts.weak.isNotEmpty)
          ? (facts.week.isNotEmpty ? facts.week : {for (final w in facts.weak) w.noteId})
          : null,
      JobKind.asked => null,
    };

class JobStart extends StatefulWidget {
  final JobDesk desk;
  final AssistantChat chat;

  /// Whether a model can be asked now.
  final bool ready;

  /// Whether what the steps read is sent off the device.
  final bool sends;

  /// The line that invites, over the rows, and what stands under them.
  final String intro;
  final List<Widget> after;

  /// What stands in place of the rows when none of them makes sense.
  final Widget otherwise;

  const JobStart({super.key, required this.desk, required this.chat, required this.ready, required this.sends, required this.intro, required this.otherwise, this.after = const []});

  @override
  State<JobStart> createState() => _JobStartState();
}

class _JobStartState extends State<JobStart> {
  JobFacts? _facts;

  /// Whether what is known could not be read: the usual starters stand there then.
  bool _failed = false;
  int _run = 0;
  String? _scope;
  StreamSubscription<void>? _locks;

  /// The job looked at before it starts (null: the rows), the notes chosen for it and the steps that are unticked.
  JobKind? _kind;
  Set<String> _chosen = {};
  final _off = <MakerKind>{};
  bool _starting = false;
  String? _error;

  String? get _noteId => widget.chat.scoping?.here ?? widget.chat.openNote;

  @override
  void initState() {
    super.initState();
    _scope = '${widget.chat.scope?.toJson()}';
    widget.chat.addListener(_scopeChanged);
    // (a name goes at once; what is known is read again)
    _locks = widget.desk.lockChanges.listen((_) {
      setState(() => _facts = null);
      _read();
    });
    _read();
  }

  @override
  void dispose() {
    widget.chat.removeListener(_scopeChanged);
    _locks?.cancel();
    super.dispose();
  }

  void _scopeChanged() {
    final scope = '${widget.chat.scope?.toJson()}';
    if (scope == _scope) return;
    _scope = scope;
    setState(() {
      _facts = null;
      _kind = null;
    });
    _read();
  }

  Future<void> _read() async {
    final run = ++_run;
    try {
      final facts = await readJobFacts(widget.desk, noteId: _noteId, within: await widget.chat.jobSources());
      if (mounted && run == _run) {
        setState(() {
          _facts = facts;
          _failed = false;
        });
      }
    } catch (e) {
      debugPrint('what the ready-made jobs go by could not be read: $e');
      if (mounted && run == _run) setState(() => _failed = true);
    }
  }

  void _look(JobKind kind, Set<String> notes) {
    setState(() {
      _kind = kind;
      _chosen = notes;
      _off.clear();
      _error = null;
    });
    if (notes.isEmpty) unawaited(_change());
  }

  @override
  Widget build(BuildContext context) {
    final facts = _facts;
    if (facts != null && _kind != null) return _plan(context, facts, _kind!);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final beside = _noteId != null;
    final rows = <Widget>[
      if (facts != null)
        for (final (kind, icon, label, line) in [
          (JobKind.exam, Symbols.event, tr('Prepare for an exam'), facts.exam == null ? '' : _examLine(facts.exam!)),
          (JobKind.lecture, Symbols.menu_book, tr('Catch up on a lecture'), tr('Summary, cards and a short quiz')),
          (JobKind.studySet, Symbols.style, tr('Turn this note into a study set'), tr('Study guide, cards and a quiz')),
          (JobKind.weekly, Symbols.history, tr('Weekly review'), tr('What is fading, and a quiz on it')),
        ])
          if (_offered(kind, facts, beside) case final notes?) _row(context, kind, icon, label, line, notes),
    ];
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text.verbatim(widget.intro, style: TextStyle(color: scheme.onSurfaceVariant)),
      const SizedBox(height: 12),
      if (rows.isNotEmpty) ...[Divider(height: 1, color: scheme.outlineVariant), ...rows] else if (facts != null || _failed) widget.otherwise,
      ...widget.after,
    ]);
  }

  Widget _row(BuildContext context, JobKind kind, IconData icon, String label, String line, Set<String> notes) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant))),
      child: InkWell(
        key: ValueKey('job-ready-${kind.name}'),
        onTap: widget.ready ? () => _look(kind, notes) : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 62),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: MergeSemantics(
              child: Semantics(
                button: true,
                child: Row(children: [
                  Icon(icon, size: 20, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text.verbatim(label, style: theme.textTheme.bodyMedium),
                      Text.verbatim(line, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ]),
                  ),
                  Icon(Symbols.chevron_right, size: 18, color: scheme.onSurfaceVariant),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The notes of the job that may be read. (Beside a note that is only about that note, an exam's topics may reach further: the person
  /// sees them before anything starts.)
  Set<String> _readable(JobFacts facts) => _chosen.where((id) => facts.all[id]?.locked == false && facts.open.contains(id)).toSet();

  Widget _plan(BuildContext context, JobFacts facts, JobKind kind) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final quiet = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final notes = _readable(facts);
    final steps = readyJob(kind, facts, notes, widget.desk.now(), sessions: widget.desk.planner != null)?.steps ?? const <JobStep>[];
    final ticked = [for (final s in steps) if (!_off.contains(s.call.kind)) s];
    final locked = _chosen.where((id) => facts.all[id]?.locked ?? false).length;
    final tooMany = notes.length > MakerCall.maxAtOnce;
    final head = switch (kind) {
      JobKind.exam => (tr('Prepare for an exam'), facts.exam == null ? '' : _examLine(facts.exam!)),
      JobKind.lecture => (tr('Catch up on a lecture'), ''),
      JobKind.studySet => (tr('Turn this note into a study set'), ''),
      _ => (tr('Weekly review'), ''),
    };
    final from = notes.isEmpty
        ? tr('Choose the notes')
        : notes.length == 1 && notes.single == _noteId
            ? tr('From this note')
            : trCount(notes.length, 'From {n} note', 'From {n} notes');
    return ListView(key: const ValueKey('job-plan'), padding: const EdgeInsets.all(16), children: [
      Divider(height: 1, color: scheme.outlineVariant),
      const SizedBox(height: 14),
      Semantics(header: true, child: Text.verbatim(head.$1, style: theme.textTheme.titleSmall)),
      if (head.$2.isNotEmpty) Text.verbatim(head.$2, style: quiet),
      const SizedBox(height: 12),
      Divider(height: 1, color: scheme.outlineVariant),
      for (final step in steps) _tick(context, step),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.verbatim(from, key: const ValueKey('job-plan-from'), style: theme.textTheme.bodyMedium),
            Text.verbatim(
              [
                widget.sends ? tr('Their text goes to your AI service.') : tr('Their text stays on this device.'),
                if (locked > 0) trCount(locked, '{n} locked note is left out.', '{n} locked notes are left out.'),
                if (tooMany) tr('Choose {n} notes at most.', {'n': MakerCall.maxAtOnce}),
              ].join(' '),
              key: const ValueKey('job-plan-sent'),
              style: quiet,
            ),
          ]),
        ),
        TextButton(key: const ValueKey('job-plan-change'), style: TextButton.styleFrom(minimumSize: const Size(44, 40)), onPressed: _change, child: const Text('Change')),
      ]),
      if (_error != null) Text.verbatim(_error!, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton(
          key: const ValueKey('job-plan-start'),
          onPressed: _starting || !widget.ready || !widget.chat.mayEdit || tooMany || ticked.isEmpty || notes.isEmpty ? null : () => _start(facts, kind, notes),
          child: const Text('Start'),
        ),
        OutlinedButton(key: const ValueKey('job-plan-cancel'), onPressed: () => setState(() => _kind = null), child: const Text('Cancel')),
      ]),
    ]);
  }

  Widget _tick(BuildContext context, JobStep step) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final call = step.call;
    final on = !_off.contains(call.kind);
    final amount = switch (call.kind) {
      MakerKind.cards => call.count == null ? '' : '${call.count}',
      MakerKind.quiz => call.count == null ? '' : trCount(call.count!, '{n} question', '{n} questions'),
      MakerKind.exam => call.minutes == null ? '' : tr('{n} min', {'n': call.minutes!}),
      MakerKind.sessions => tr('you approve'),
      _ => '',
    };
    return DecoratedBox(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant))),
      child: MergeSemantics(
        child: InkWell(
          key: ValueKey('job-plan-step-${call.kind.name}'),
          onTap: () => setState(() => on ? _off.add(call.kind) : _off.remove(call.kind)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Checkbox(value: on, onChanged: (v) => setState(() => v == true ? _off.remove(call.kind) : _off.add(call.kind))),
                const SizedBox(width: 4),
                Expanded(child: Text.verbatim(step.label, style: theme.textTheme.bodyMedium?.copyWith(color: on ? null : scheme.onSurfaceVariant))),
                if (amount.isNotEmpty) ...[const SizedBox(width: 8), Flexible(child: Text.verbatim(amount, textAlign: TextAlign.end, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)))],
              ]),
            ),
          ),
        ),
      ),
    );
  }

  /// The person chooses the notes (those that are locked are not offered).
  Future<void> _change() async {
    final facts = _facts;
    if (facts == null) return;
    final kind = _kind;
    final choices = [
      for (final n in facts.all.values)
        if (!n.locked && facts.open.contains(n.id)) n,
    ];
    final picked = await showDialog<Object>(
      context: context,
      builder: (_) => NotePickerDialog(notes: choices, title: tr('Which notes?'), chosen: kind == JobKind.studySet ? null : _readable(facts)),
    );
    if (!mounted || kind != _kind) return;
    setState(() {
      if (picked is Set<String>) _chosen = picked;
      if (picked is String) _chosen = {picked};
    });
  }

  Future<void> _start(JobFacts facts, JobKind kind, Set<String> notes) async {
    setState(() {
      _starting = true;
      _error = null;
    });
    final chat = widget.chat, desk = widget.desk;
    final off = {..._off};
    try {
      // (the steps read the note from the database)
      await chat.saveOpenNote?.call();
      // (asked afresh: a note may be locked since the list was shown)
      final open = await desk.makers.readable(notes);
      final planned = readyJob(kind, facts, open, desk.now(), sessions: desk.planner != null);
      final steps = [for (final s in planned?.steps ?? const <JobStep>[]) if (!off.contains(s.call.kind)) s];
      if (planned == null || steps.isEmpty) throw StateError(tr('None of these notes can be read: they are locked or gone.'));
      // (an exam's name may come from any note of its topics, also one that was not chosen)
      final named = kind == JobKind.exam ? await desk.makers.readable({...?facts.exam?.notes}) : const <String>{};
      final job = StudyJob(id: planned.id, title: planned.title, kind: kind, steps: steps, startedAt: planned.startedAt, chatNoteId: _noteId, drew: {...open, ...named});
      if (!await desk.runner.start(job)) throw StateError(tr('The job could not be started.'));
      chat.addJob(job);
    } catch (e) {
      if (mounted) setState(() => _error = userMessage(e));
    }
    if (mounted) setState(() => _starting = false);
  }
}
