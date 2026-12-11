import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/study_edits.dart';
import '../review/study_material.dart';
import '../review/study_planner.dart';
import '../review/study_schedule.dart';
import '../style/platform_dialog.dart';
import '../widgets/paper.dart';

/// The shortest and the longest a session set by hand can be, in minutes.
const _minLength = 5, _maxLength = 600;

String _kindName(WorkKind k) => switch (k) {
      WorkKind.learn => tr('Learn'),
      WorkKind.review => tr('Go over'),
      WorkKind.cards => tr('Flashcards'),
      WorkKind.mistakes => tr('Mistakes'),
      WorkKind.quiz => tr('Quiz'),
      WorkKind.note => tr('Free note'),
      WorkKind.lastLook => tr('A last look at what is weak'),
    };

bool _hasPart(WorkKind k) => k == WorkKind.learn || k == WorkKind.review || k == WorkKind.mistakes || k == WorkKind.quiz;

/// What a session set by hand is called on the calendar.
String handSessionTitle(StudyPlanEntry plan, PlannedSession s) {
  if (s.items.any((i) => i.kind == WorkKind.learn || i.kind == WorkKind.review || i.kind == WorkKind.cards || i.kind == WorkKind.lastLook)) {
    return sessionTitleOf(plan.name, s, plan.unit);
  }
  final first = s.items.firstOrNull;
  final part = first == null ? null : (first.unitId == null ? first.note : plan.unit(first.unitId!)?.title);
  return part == null || part.isEmpty ? plan.name : tr('{plan}: {part}', {'plan': plan.name, 'part': part});
}

/// Whether [s] can still be changed by hand: it is to come and nothing was done or said about it.
bool canChangeSession(BookedSession s, DateTime now) => s.session.start.isAfter(now) && !s.credited && s.report == null && !s.gone;

/// Asks for the day, the time, the length and the items of a session, a new one or [was] changed, and returns the change (null: left as
/// it was). [taken] are the times other sessions of the plan start at ([sessionKey]), which this one cannot start at.
Future<UnitEdit?> editStudySessionByHand(BuildContext context, StudyPlanEntry plan, {BookedSession? was, Set<String> taken = const {}, DateTime Function()? clock}) =>
    Navigator.push<UnitEdit>(context, MaterialPageRoute(builder: (_) => StudySessionEditor(plan: plan, was: was, taken: taken, clock: clock)));

/// A session written or changed by hand.
class StudySessionEditor extends StatefulWidget {
  final StudyPlanEntry plan;
  final BookedSession? was;
  final Set<String> taken;
  final DateTime Function()? clock;

  const StudySessionEditor({super.key, required this.plan, this.was, this.taken = const {}, this.clock});

  @override
  State<StudySessionEditor> createState() => _StudySessionEditorState();
}

class _StudySessionEditorState extends State<StudySessionEditor> {
  late DateTime _day;
  late TimeOfDay _time;
  late final List<SessionItem> _items = [...?widget.was?.session.items];
  late final _length = TextEditingController(text: '${widget.was?.session.minutes ?? widget.plan.sessionLength}');

  /// The length was typed: it does not follow the items any more.
  late bool _typed = widget.was != null;

  DateTime _now() => (widget.clock ?? DateTime.now)();
  DateTime get _today => DateTime(_now().year, _now().month, _now().day);
  DateTime get _examDay => DateTime(widget.plan.exam.year, widget.plan.exam.month, widget.plan.exam.day);
  DateTime get _start => DateTime(_day.year, _day.month, _day.day, _time.hour, _time.minute);

  @override
  void initState() {
    super.initState();
    final was = widget.was?.session.start;
    var start = was;
    if (start == null) {
      // the first free time of the study hours, from tomorrow (the exam day at the latest)
      var d = DateTime(_today.year, _today.month, _today.day + 1);
      if (d.isAfter(_examDay)) d = _examDay;
      var minutes = widget.plan.windowStart;
      start = DateTime(d.year, d.month, d.day, minutes ~/ 60, minutes % 60);
      while (widget.taken.contains(sessionKey(start!)) && minutes < 23 * 60) {
        minutes += 60;
        start = DateTime(d.year, d.month, d.day, minutes ~/ 60, minutes % 60);
      }
    }
    _day = DateTime(start.year, start.month, start.day);
    _time = TimeOfDay.fromDateTime(start);
  }

  @override
  void dispose() {
    _length.dispose();
    super.dispose();
  }

  int? get _minutes {
    final m = int.tryParse(_length.text.trim());
    return m == null || m < _minLength || m > _maxLength ? null : m;
  }

  String? get _problem {
    if (!_start.isAfter(_now())) return tr('Pick a time that is still to come.');
    if (_day.isAfter(_examDay)) return tr('A session cannot be after the exam.');
    if (widget.taken.contains(sessionKey(_start))) return tr('Another session of this plan starts at that time.');
    if (_minutes == null) return tr('The length is from {min} to {max} minutes.', {'min': _minLength, 'max': _maxLength});
    if (_items.isEmpty) return tr('Add at least one thing to do.');
    return null;
  }

  void _follow() {
    if (!_typed && _items.isNotEmpty) _length.text = '${_items.fold<int>(0, (n, i) => n + i.minutes).clamp(_minLength, _maxLength)}';
  }

  Future<void> _edit(WorkKind kind, [int? at]) async {
    final item = await showDialog<SessionItem>(context: context, builder: (_) => _ItemDialog(plan: widget.plan, kind: kind, item: at == null ? null : _items[at]));
    if (item == null || !mounted) return;
    setState(() {
      at == null ? _items.add(item) : _items[at] = item;
      _follow();
    });
  }

  void _save() {
    final session = PlannedSession(_start, _minutes!, [..._items]);
    final was = widget.was;
    if (was != null && was.session.start == session.start && was.session.minutes == session.minutes && was.session.items.length == session.items.length &&
        was.session.items.indexed.every((i) => session.items[i.$1] == i.$2)) {
      Navigator.pop(context);
      return;
    }
    final id = was?.id ?? was?.taskId ?? NoteRepository.newId();
    Navigator.pop(context, UnitEdit.put(NoteRepository.newId(), _now().millisecondsSinceEpoch, id, session, handSessionTitle(widget.plan, session), was: was));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = MaterialLocalizations.of(context);
    final problem = _problem;
    final parts = widget.plan.units.where((u) => u.included).toList();
    final kinds = [
      if (parts.isNotEmpty) ...[WorkKind.learn, WorkKind.review],
      WorkKind.cards,
      if (parts.any((u) => !u.manual)) ...[WorkKind.mistakes, WorkKind.quiz],
      WorkKind.note,
    ];
    return Scaffold(
      appBar: AppBar(title: Text.verbatim(widget.was == null ? tr('Add a session') : tr('Change the session'))),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(key: const ValueKey('session-editor'), padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
            Text('Change a session here. Its to-do and calendar event are written from the plan: a date or title changed in the to-do is put back. Nothing is written before you approve the plan.',
                style: theme.textTheme.bodySmall),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                key: const ValueKey('session-editor-day'),
                icon: const Icon(Symbols.calendar_today, size: 18),
                label: Text.verbatim(l.formatMediumDate(_day)),
                onPressed: () async {
                  final last = _examDay.isBefore(_today) ? _today : _examDay;
                  final initial = _day.isBefore(_today) ? _today : (_day.isAfter(last) ? last : _day);
                  final picked = await showDatePicker(context: context, initialDate: initial, firstDate: _today, lastDate: last);
                  if (picked != null) setState(() => _day = picked);
                },
              ),
              OutlinedButton.icon(
                key: const ValueKey('session-editor-time'),
                icon: const Icon(Symbols.schedule, size: 18),
                label: Text.verbatim(l.formatTimeOfDay(_time, alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))),
                onPressed: () async {
                  final picked = await showTimePicker(context: context, initialTime: _time);
                  if (picked != null) setState(() => _time = picked);
                },
              ),
            ]),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('session-editor-length'),
              controller: _length,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: tr('Length in minutes')),
              onChanged: (_) => setState(() => _typed = true),
            ),
            Padding(padding: const EdgeInsets.only(top: 20, bottom: 4), child: Text('What to do', style: PaperSection.style(context))),
            for (final (n, i) in _items.indexed)
              ListTile(
                key: ValueKey('session-editor-item-$n'),
                contentPadding: EdgeInsets.zero,
                title: Text.verbatim(itemText(i, i.unitId == null ? null : widget.plan.unit(i.unitId!))),
                subtitle: Text.verbatim(trCount(i.minutes, '{n} minute', '{n} minutes')),
                onTap: i.kind == WorkKind.lastLook ? null : () => _edit(i.kind, n),
                trailing: IconButton(
                  key: ValueKey('session-editor-remove-$n'),
                  tooltip: tr('Remove'),
                  icon: const Icon(Symbols.close),
                  onPressed: () => setState(() {
                    _items.removeAt(n);
                    _follow();
                  }),
                ),
              ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: PopupMenuButton<WorkKind>(
                key: const ValueKey('session-editor-add'),
                tooltip: tr('Add'),
                onSelected: _edit,
                itemBuilder: (_) => [for (final k in kinds) PopupMenuItem(key: ValueKey('session-editor-add-${k.name}'), value: k, child: Text.verbatim(_kindName(k)))],
                child: Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Row(mainAxisSize: MainAxisSize.min, children: [const Icon(Symbols.add), const SizedBox(width: 8), Text('Add')])),
              ),
            ),
            if (problem != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text.verbatim(problem, key: const ValueKey('session-editor-problem'), style: TextStyle(color: theme.colorScheme.error))),
            const SizedBox(height: 20),
            FilledButton(key: const ValueKey('session-editor-save'), onPressed: problem == null ? _save : null, child: Text('See the plan')),
          ]),
        ),
      ),
    );
  }
}

/// Asks what one item of a session is: its part, its minutes, or the note.
class _ItemDialog extends StatefulWidget {
  final StudyPlanEntry plan;
  final WorkKind kind;
  final SessionItem? item;
  const _ItemDialog({required this.plan, required this.kind, this.item});

  @override
  State<_ItemDialog> createState() => _ItemDialogState();
}

class _ItemDialogState extends State<_ItemDialog> {
  late final List<StudyUnit> _parts = [
    for (final u in widget.plan.units)
      if (u.included && !(u.manual && (widget.kind == WorkKind.mistakes || widget.kind == WorkKind.quiz)) || u.id == widget.item?.unitId) u,
  ];
  late String? _unit = widget.item?.unitId ?? (_hasPart(widget.kind) ? _parts.firstOrNull?.id : null);
  late final _note = TextEditingController(text: widget.item?.note ?? '');
  late final _minutes = TextEditingController(text: '${widget.item?.minutes ?? _usual()}');

  StudyUnit? get _chosen => _unit == null ? null : widget.plan.unit(_unit!);

  /// What of the part is left to learn or go over, from where, and how long all of it takes.
  (double, int) _left(StudyUnit u) {
    final p = widget.plan.progress[u.id];
    final done = widget.kind == WorkKind.learn ? p?.learned ?? 0 : p?.reviewed ?? 0;
    return (done >= 0.999 ? 0 : done, widget.kind == WorkKind.learn ? u.learnMinutes : u.reviewMinutes);
  }

  int _usual() {
    final u = _chosen;
    if (u != null && (widget.kind == WorkKind.learn || widget.kind == WorkKind.review)) {
      final (from, all) = _left(u);
      return math.max(_minLength, math.min(widget.plan.sessionLength, (all * (1 - from)).round()));
    }
    return widget.kind == WorkKind.note ? 15 : 10;
  }

  @override
  void dispose() {
    _note.dispose();
    _minutes.dispose();
    super.dispose();
  }

  SessionItem _made(int minutes) {
    final was = widget.item;
    var from = 0.0, to = 1.0;
    final u = _chosen;
    if (u != null && (widget.kind == WorkKind.learn || widget.kind == WorkKind.review)) {
      if (was != null && was.unitId == u.id && was.minutes > 0) {
        // (the share of the part grows and shrinks with the time)
        from = was.from;
        to = minutes == was.minutes ? was.to : math.min(1.0, from + (was.to - was.from) * minutes / was.minutes);
      } else {
        final (done, all) = _left(u);
        from = done;
        to = math.min(1.0, from + minutes / math.max(1, all));
      }
    } else if (was != null && was.unitId == _unit) {
      from = was.from;
      to = was.to;
    }
    return SessionItem(widget.kind, unitId: _hasPart(widget.kind) ? _unit : null, from: from, to: to, minutes: minutes, note: widget.kind == WorkKind.note ? _note.text.trim() : null);
  }

  @override
  Widget build(BuildContext context) {
    final minutes = int.tryParse(_minutes.text.trim());
    final ok = minutes != null && minutes >= 1 && minutes <= _maxLength && (!_hasPart(widget.kind) || _unit != null) && (widget.kind != WorkKind.note || _note.text.trim().isNotEmpty);
    return PlatformAlertDialog(
      scrollable: true,
      title: Text.verbatim(_kindName(widget.kind)),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_hasPart(widget.kind))
          DropdownButtonFormField<String>(
            key: const ValueKey('session-item-part'),
            isExpanded: true,
            initialValue: _unit,
            decoration: InputDecoration(labelText: tr('Part')),
            items: [for (final u in _parts) DropdownMenuItem(value: u.id, child: Text.verbatim(u.title, overflow: TextOverflow.ellipsis))],
            onChanged: (v) => setState(() {
              _unit = v;
              if (widget.item == null) _minutes.text = '${_usual()}';
            }),
          ),
        if (widget.kind == WorkKind.note)
          TextField(key: const ValueKey('session-item-note'), controller: _note, autofocus: true, maxLength: 200, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: tr('Note'))),
        const SizedBox(height: 8),
        TextField(key: const ValueKey('session-item-minutes'), controller: _minutes, keyboardType: TextInputType.number, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: tr('Minutes'))),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancel')),
        FilledButton(key: const ValueKey('session-item-save'), onPressed: ok ? () => Navigator.pop(context, _made(minutes)) : null, child: Text('Save')),
      ],
    );
  }
}

/// The times of [plan] that no session is planned in ("not at this time", removed sessions, events deleted in the calendar), each with a
/// button that frees it again (nothing when there are none to come).
class BlockedTimes extends StatelessWidget {
  final StudyPlanEntry plan;
  final DateTime now;
  final ValueChanged<UnitEdit>? onChange;

  const BlockedTimes({super.key, required this.plan, required this.now, this.onChange});

  @override
  Widget build(BuildContext context) {
    final times = [for (final b in plan.blocked) if (b.end.isAfter(now)) b]..sort((a, b) => a.start.compareTo(b.start));
    if (times.isEmpty) return const SizedBox();
    final l = MaterialLocalizations.of(context);
    String time(DateTime t) => l.formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    return Column(key: const ValueKey('blocked-times'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.only(top: 24, bottom: 4), child: Text('Times kept free', style: PaperSection.style(context))),
      for (final b in times)
        Row(key: ValueKey('blocked-${sessionKey(b.start)}'), children: [
          Expanded(child: Text.verbatim('${l.formatMediumDate(b.start)}, ${time(b.start)}-${time(b.end)}')),
          TextButton(
            key: ValueKey('unblock-${sessionKey(b.start)}'),
            onPressed: onChange == null ? null : () => onChange!(UnitEdit.free(NoteRepository.newId(), now.millisecondsSinceEpoch, b)),
            child: Text('Free again'),
          ),
        ]),
    ]);
  }
}
