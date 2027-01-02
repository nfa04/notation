import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../app/app_services.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../l10n/dates.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../navigation/navigation_requests.dart';
import '../review/course.dart';
import '../review/timetable.dart';
import '../style/platform_dialog.dart';
import '../templates/templates.dart';

/// Opens the note of the lecture of [o] (`<course> – <date>` in the course's folder, made when there is none) and offers to record it.
/// The recording starts only when the person presses the button of the offer. Returns the note's id.
Future<String> openLectureNote(NoteRepository repository, NavigationRequests navigation, TimetableRepository timetable, Occurrence o, {TemplateService? templates}) async {
  await timetable.refreshNames();
  final course = timetable.nameOf(o.folderId);
  final found = await openOrCreateLectureNote(repository, folderId: o.folderId, course: course.isEmpty ? o.slot.kind.label : course, day: o.day, templates: templates, templateId: timetable.of(o.folderId)?.templateId);
  navigation.publish(OpenNoteRequest(found.id));
  navigation.go(AtRecordingOffer(found.id));
  return found.id;
}

/// The templates of this app's notes, for making the note of a lecture from the course's saved template (null: not available here).
TemplateService? lectureTemplates(AppServices app) => app.noteFiles == null ? null : TemplateService(app.repository, app.noteFiles!);

/// Opens the whole-week timetable (from the Learning hub); [addToCalendar] only where there is a calendar to write to.
Future<void> openTimetable(BuildContext context, AppServices app, {Future<void> Function(Timetable table, String course)? addToCalendar}) {
  return Navigator.push<void>(
    context,
    MaterialPageRoute(builder: (_) => TimetableScreen(timetable: app.timetable!, repository: app.repository, courses: app.courses, navigation: app.navigation, templates: lectureTemplates(app), addToCalendar: addToCalendar)),
  );
}

String _span(BuildContext context, TimetableSlot s) {
  final l = MaterialLocalizations.of(context);
  String t(int m) => l.formatTimeOfDay(TimeOfDay(hour: m ~/ 60, minute: m % 60), alwaysUse24HourFormat: true);
  return '${t(s.startMinutes)}–${t(s.endMinutes)}';
}

/// The slot that is on now (or about to begin) with the button to open its lecture note; nothing when there is none.
class LectureNowCard extends StatelessWidget {
  final TimetableRepository timetable;
  final NoteRepository repository;
  final NavigationRequests navigation;
  final TemplateService? templates;
  final DateTime Function()? clock;
  const LectureNowCard({super.key, required this.timetable, required this.repository, required this.navigation, this.templates, this.clock});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: timetable,
        builder: (context, _) {
          final o = timetable.current((clock ?? DateTime.now)());
          if (o == null) return const SizedBox.shrink();
          final name = timetable.nameOf(o.folderId);
          return Card(
            key: const ValueKey('lecture-now'),
            margin: const EdgeInsets.only(bottom: 16),
            child: ListTile(
              leading: const Icon(Symbols.school),
              title: Text.verbatim('${name.isEmpty ? '' : '$name · '}${tr(o.slot.kind.label)}'),
              subtitle: Text.verbatim([_span(context, o.slot), if (o.slot.room.isNotEmpty) o.slot.room].join(' · ')),
              trailing: FilledButton.tonal(
                key: const ValueKey('lecture-now-open'),
                onPressed: () => openLectureNote(repository, navigation, timetable, o, templates: templates),
                child: const Text("Open today's lecture note"),
              ),
            ),
          );
        },
      );
}

/// The whole week of every course's slots, with the slot that is on now at the top.
class TimetableScreen extends StatefulWidget {
  final TimetableRepository timetable;
  final NoteRepository repository;
  final CourseRepository? courses;
  final NavigationRequests? navigation;
  final TemplateService? templates;

  /// Writes the slots of a course into one of the person's own calendars as repeating events (null: not offered here).
  final Future<void> Function(Timetable table, String course)? addToCalendar;
  final DateTime Function()? clock;

  const TimetableScreen({super.key, required this.timetable, required this.repository, this.courses, this.navigation, this.templates, this.addToCalendar, this.clock});

  @override
  State<TimetableScreen> createState() => _TimetableScreenState();
}

class _TimetableScreenState extends State<TimetableScreen> {
  @override
  void initState() {
    super.initState();
    widget.timetable.addListener(_changed);
    unawaited(widget.timetable.refreshNames().then((_) => _changed()));
  }

  @override
  void dispose() {
    widget.timetable.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  DateTime _now() => (widget.clock ?? DateTime.now)();

  Future<void> _edit(String folderId) => showTimetableEditor(context, widget.timetable, folderId, templates: widget.repository, addToCalendar: widget.addToCalendar);

  Future<void> _addCourse() async {
    final folders = await widget.repository.listFolders();
    final courses = widget.courses?.courses ?? const {};
    final list = [for (final f in folders) if (courses.containsKey(f.id)) f];
    if (!mounted) return;
    if (list.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Mark a folder as a course first (Course details in the folder)'))));
      return;
    }
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(title: const Text('Which course?'), children: [
        for (final f in list) SimpleDialogOption(key: ValueKey('timetable-course-${f.id}'), onPressed: () => Navigator.pop(context, f.id), child: Text.verbatim(f.name)),
      ]),
    );
    if (picked != null && mounted) await _edit(picked);
  }

  @override
  Widget build(BuildContext context) {
    final now = _now();
    final monday = mondayOf(now);
    final week = widget.timetable.occurrencesIn(monday, DateTime(monday.year, monday.month, monday.day + 7));
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Timetable')),
      floatingActionButton: FloatingActionButton.extended(key: const ValueKey('timetable-add-course'), onPressed: _addCourse, icon: const Icon(Symbols.add), label: const Text('Add a course')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 96), children: [
        if (widget.navigation != null) LectureNowCard(timetable: widget.timetable, repository: widget.repository, navigation: widget.navigation!, templates: widget.templates, clock: widget.clock),
        if (widget.timetable.tables.isEmpty)
          Padding(padding: const EdgeInsets.all(24), child: Text.verbatim(tr('No lectures yet. Add a course to set its weekly slots.'), key: const ValueKey('timetable-empty'), textAlign: TextAlign.center)),
        for (var d = 0; d < 7; d++)
          if ([for (final o in week) if (o.start.weekday == d + 1) o] case final day when day.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(top: 16, bottom: 4),
              child: Text.verbatim(weekdayName(d + 1, short: false), style: TextStyle(fontWeight: FontWeight.w600, color: now.weekday == d + 1 ? scheme.primary : null)),
            ),
            for (final o in day)
              ListTile(
                key: ValueKey('timetable-slot-${o.slot.id}'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Text.verbatim(_span(context, o.slot)),
                title: Text.verbatim(widget.timetable.nameOf(o.folderId).isEmpty ? tr(o.slot.kind.label) : widget.timetable.nameOf(o.folderId)),
                subtitle: Text.verbatim([tr(o.slot.kind.label), if (o.slot.room.isNotEmpty) o.slot.room].join(' · ')),
                onTap: () => _edit(o.folderId),
              ),
          ],
        // courses whose slots are all outside this week (a term that has not begun, skipped weeks) are still listed so that they can be changed
        for (final t in widget.timetable.tables.values)
          if (!week.any((o) => o.folderId == t.folderId))
            ListTile(
              key: ValueKey('timetable-course-row-${t.folderId}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Symbols.school),
              title: Text.verbatim(widget.timetable.nameOf(t.folderId)),
              subtitle: const Text('Nothing this week'),
              onTap: () => _edit(t.folderId),
            ),
      ]),
    );
  }
}

/// Edits the weekly slots of one course. Saved when closed with Save.
Future<void> showTimetableEditor(BuildContext context, TimetableRepository timetable, String folderId, {NoteRepository? templates, Future<void> Function(Timetable table, String course)? addToCalendar}) async {
  await timetable.refreshNames();
  final saved = templates == null ? const <SavedTemplate>[] : await templates.templates.list();
  if (!context.mounted) return;
  final result = await showDialog<Timetable>(
    context: context,
    builder: (_) => _TimetableDialog(table: timetable.of(folderId) ?? Timetable(folderId: folderId), course: timetable.nameOf(folderId), templates: saved, addToCalendar: addToCalendar),
  );
  if (result != null) await timetable.save(result);
}

class _TimetableDialog extends StatefulWidget {
  final Timetable table;
  final String course;
  final List<SavedTemplate> templates;
  final Future<void> Function(Timetable table, String course)? addToCalendar;
  const _TimetableDialog({required this.table, required this.course, required this.templates, this.addToCalendar});

  @override
  State<_TimetableDialog> createState() => _TimetableDialogState();
}

class _TimetableDialogState extends State<_TimetableDialog> {
  late Timetable _t = widget.table;

  Future<void> _editSlot([TimetableSlot? slot]) async {
    final result = await showDialog<TimetableSlot>(context: context, builder: (_) => _SlotDialog(slot: slot));
    if (result == null) return;
    setState(() => _t = _t.copyWith(slots: [for (final s in _t.slots) if (s.id != result.id) s, result]..sort((a, b) => (a.weekday * 1440 + a.startMinutes).compareTo(b.weekday * 1440 + b.startMinutes))));
  }

  @override
  Widget build(BuildContext context) {
    final lead = const [5, 10, 15, 30, 60];
    return PlatformAlertDialog(
      title: Text.verbatim(widget.course.isEmpty ? tr('Timetable') : tr('Timetable: {course}', {'course': widget.course})),
      scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final s in _t.slots)
          ListTile(
            key: ValueKey('slot-${s.id}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text.verbatim('${weekdayName(s.weekday, short: false)} ${_span(context, s)}'),
            subtitle: Text.verbatim([tr(s.kind.label), if (s.room.isNotEmpty) s.room, if (s.from != null || s.until != null) '${s.from == null ? '' : MaterialLocalizations.of(context).formatShortDate(s.from!)} – ${s.until == null ? '' : MaterialLocalizations.of(context).formatShortDate(s.until!)}', if (s.skipped.isNotEmpty) trCount(s.skipped.length, '{n} week skipped', '{n} weeks skipped')].join(' · ')),
            onTap: () => _editSlot(s),
            trailing: IconButton(key: ValueKey('slot-delete-${s.id}'), tooltip: tr('Remove'), icon: const Icon(Symbols.delete_outline), onPressed: () => setState(() => _t = _t.copyWith(slots: [for (final o in _t.slots) if (o.id != s.id) o]))),
          ),
        TextButton.icon(key: const ValueKey('slot-add'), onPressed: _editSlot, icon: const Icon(Symbols.add), label: const Text('Add a slot')),
        const Divider(),
        SwitchListTile(
          key: const ValueKey('timetable-remind'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Remind me before each slot'),
          value: _t.remind,
          onChanged: (v) => setState(() => _t = _t.copyWith(remind: v)),
        ),
        if (_t.remind)
          DropdownButton<int>(
            key: const ValueKey('timetable-lead'),
            value: lead.contains(_t.remindMinutes) ? _t.remindMinutes : Timetable.defaultLead,
            items: [for (final m in lead) DropdownMenuItem(value: m, child: Text.verbatim(trCount(m, '{n} minute before', '{n} minutes before')))],
            onChanged: (v) => setState(() => _t = _t.copyWith(remindMinutes: v)),
          ),
        if (widget.templates.isNotEmpty)
          DropdownButton<String?>(
            key: const ValueKey('timetable-template'),
            value: widget.templates.any((s) => s.id == _t.templateId) ? _t.templateId : null,
            hint: const Text('New lecture notes start from'),
            items: [
              DropdownMenuItem<String?>(value: null, child: Text.verbatim(tr('A blank note'))),
              for (final s in widget.templates) DropdownMenuItem<String?>(value: s.id, child: Text.verbatim(s.name)),
            ],
            onChanged: (v) => setState(() => _t = _t.copyWith(templateId: () => v)),
          ),
        if (widget.addToCalendar != null && _t.slots.isNotEmpty)
          TextButton.icon(
            key: const ValueKey('timetable-to-calendar'),
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              await widget.addToCalendar!(_t, widget.course);
              messenger.showSnackBar(SnackBar(content: Text(tr('Added to your calendar'))));
            },
            icon: const Icon(Symbols.event_repeat),
            label: const Text('Add to my calendar'),
          ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('timetable-save'), onPressed: () => Navigator.pop(context, _t), child: const Text('Save')),
      ],
    );
  }
}

class _SlotDialog extends StatefulWidget {
  final TimetableSlot? slot;
  const _SlotDialog({this.slot});

  @override
  State<_SlotDialog> createState() => _SlotDialogState();
}

class _SlotDialogState extends State<_SlotDialog> {
  late int _weekday = widget.slot?.weekday ?? 1;
  late int _start = widget.slot?.startMinutes ?? 10 * 60, _end = widget.slot?.endMinutes ?? 12 * 60;
  late SlotKind _kind = widget.slot?.kind ?? SlotKind.lecture;
  late DateTime? _from = widget.slot?.from, _until = widget.slot?.until;
  late List<DateTime> _skipped = [...?widget.slot?.skipped];
  late final _room = TextEditingController(text: widget.slot?.room ?? '');

  @override
  void dispose() {
    _room.dispose();
    super.dispose();
  }

  Future<void> _time(bool start) async {
    final at = start ? _start : _end;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: at ~/ 60, minute: at % 60));
    if (t == null) return;
    setState(() {
      final m = t.hour * 60 + t.minute;
      if (start) {
        _end = _end - _start + m; // (the length stays)
        _start = m;
        if (_end > 24 * 60) _end = 24 * 60;
      } else {
        _end = m;
      }
    });
  }

  Future<DateTime?> _date(DateTime? initial) => showDatePicker(context: context, initialDate: initial ?? DateTime.now(), firstDate: DateTime(2000), lastDate: DateTime(2100));

  @override
  Widget build(BuildContext context) {
    final l = MaterialLocalizations.of(context);
    String time(int m) => l.formatTimeOfDay(TimeOfDay(hour: m ~/ 60, minute: m % 60), alwaysUse24HourFormat: true);
    return PlatformAlertDialog(
      title: const Text('Slot'),
      scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        DropdownButton<int>(
          key: const ValueKey('slot-weekday'),
          value: _weekday,
          items: [for (var d = 1; d <= 7; d++) DropdownMenuItem(value: d, child: Text.verbatim(weekdayName(d, short: false)))],
          onChanged: (v) => setState(() => _weekday = v ?? _weekday),
        ),
        Row(children: [
          TextButton(key: const ValueKey('slot-start'), onPressed: () => _time(true), child: Text.verbatim(time(_start))),
          const Text.verbatim('–'),
          TextButton(key: const ValueKey('slot-end'), onPressed: () => _time(false), child: Text.verbatim(time(_end))),
        ]),
        DropdownButton<SlotKind>(
          key: const ValueKey('slot-kind'),
          value: _kind,
          items: [for (final k in SlotKind.values) DropdownMenuItem(value: k, child: Text.verbatim(tr(k.label)))],
          onChanged: (v) => setState(() => _kind = v ?? _kind),
        ),
        TextField(key: const ValueKey('slot-room'), controller: _room, decoration: InputDecoration(labelText: tr('Room'))),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          ActionChip(
            key: const ValueKey('slot-from'),
            label: Text.verbatim(_from == null ? tr('Term starts: any time') : tr('From {date}', {'date': l.formatShortDate(_from!)})),
            onPressed: () async {
              final d = await _date(_from);
              if (d != null) setState(() => _from = d);
            },
          ),
          ActionChip(
            key: const ValueKey('slot-until'),
            label: Text.verbatim(_until == null ? tr('Term ends: no end') : tr('Until {date}', {'date': l.formatShortDate(_until!)})),
            onPressed: () async {
              final d = await _date(_until);
              if (d != null) setState(() => _until = d);
            },
          ),
          if (_from != null || _until != null) ActionChip(key: const ValueKey('slot-clear-term'), label: const Text('Whole year'), onPressed: () => setState(() => _from = _until = null)),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          for (final s in _skipped) InputChip(key: ValueKey('skip-${s.millisecondsSinceEpoch}'), label: Text.verbatim(tr('No class: week of {date}', {'date': l.formatShortDate(s)})), onDeleted: () => setState(() => _skipped.remove(s))),
          ActionChip(
            key: const ValueKey('slot-skip-week'),
            avatar: const Icon(Symbols.add, size: 16),
            label: const Text('Skip a week'),
            onPressed: () async {
              final d = await _date(null);
              if (d != null && !_skipped.contains(mondayOf(d))) setState(() => _skipped = [..._skipped, mondayOf(d)]);
            },
          ),
        ]),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('slot-save'),
          onPressed: _end <= _start
              ? null
              : () => Navigator.pop(
                  context,
                  TimetableSlot(
                    id: widget.slot?.id ?? NoteRepository.newId(),
                    weekday: _weekday,
                    startMinutes: _start,
                    endMinutes: _end,
                    room: _room.text.trim(),
                    kind: _kind,
                    from: _from,
                    until: _until,
                    skipped: _skipped,
                  )),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
