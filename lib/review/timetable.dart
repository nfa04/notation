import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/note_repository.dart';
import '../data/settings_repository.dart';
import '../reminders/reminder.dart';
import '../sync/caldav_remote.dart' show NewEvent;
import '../sync/repeat_rule.dart';
import '../templates/templates.dart';

/// What a slot of the timetable is.
enum SlotKind {
  lecture('Lecture'),
  exercise('Exercise'),
  lab('Lab');

  final String label;
  const SlotKind(this.label);

  static SlotKind byName(String? name) => values.where((k) => k.name == name).firstOrNull ?? SlotKind.lecture;
}

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

/// The Monday of the week that holds [d].
DateTime mondayOf(DateTime d) => DateTime(d.year, d.month, d.day - (d.weekday - 1));

String _dateText(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime? _parseDate(Object? v) {
  if (v is! String) return null;
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(v);
  return m == null ? null : DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

/// One weekly slot of a course: a weekday, from when to when, where, and what kind. It runs every week from [from] to [until] (either may
/// be open) except in the weeks in [skipped] (each is the Monday of a week).
class TimetableSlot {
  final String id;

  /// 1 (Monday) to 7 (Sunday), as [DateTime.weekday].
  final int weekday;

  /// Minutes after midnight.
  final int startMinutes, endMinutes;
  final String room;
  final SlotKind kind;
  final DateTime? from, until;
  final List<DateTime> skipped;

  TimetableSlot({
    required this.id,
    required this.weekday,
    required this.startMinutes,
    required this.endMinutes,
    this.room = '',
    this.kind = SlotKind.lecture,
    DateTime? from,
    DateTime? until,
    List<DateTime> skipped = const [],
  })  : from = from == null ? null : _day(from),
        until = until == null ? null : _day(until),
        skipped = ([for (final s in skipped) mondayOf(s)]..sort());

  /// Whether the slot takes place on [day].
  bool occursOn(DateTime day) {
    final d = _day(day);
    if (d.weekday != weekday) return false;
    if (from != null && d.isBefore(from!)) return false;
    if (until != null && d.isAfter(until!)) return false;
    final monday = mondayOf(d);
    return !skipped.contains(monday);
  }

  DateTime startOn(DateTime day) => DateTime(day.year, day.month, day.day, startMinutes ~/ 60, startMinutes % 60);
  DateTime endOn(DateTime day) => DateTime(day.year, day.month, day.day, endMinutes ~/ 60, endMinutes % 60);

  TimetableSlot copyWith({int? weekday, int? startMinutes, int? endMinutes, String? room, SlotKind? kind, DateTime? Function()? from, DateTime? Function()? until, List<DateTime>? skipped}) => TimetableSlot(
        id: id,
        weekday: weekday ?? this.weekday,
        startMinutes: startMinutes ?? this.startMinutes,
        endMinutes: endMinutes ?? this.endMinutes,
        room: room ?? this.room,
        kind: kind ?? this.kind,
        from: from == null ? this.from : from(),
        until: until == null ? this.until : until(),
        skipped: skipped ?? this.skipped,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'day': weekday,
        'from': startMinutes,
        'to': endMinutes,
        if (room.isNotEmpty) 'room': room,
        'kind': kind.name,
        if (from != null) 'start': _dateText(from!),
        if (until != null) 'end': _dateText(until!),
        if (skipped.isNotEmpty) 'skip': [for (final s in skipped) _dateText(s)],
      };

  static TimetableSlot? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['day'] is! num || j['from'] is! num || j['to'] is! num) return null;
    final day = (j['day'] as num).toInt();
    if (day < 1 || day > 7) return null;
    return TimetableSlot(
      id: j['id'] as String,
      weekday: day,
      startMinutes: (j['from'] as num).toInt().clamp(0, 24 * 60 - 1),
      endMinutes: (j['to'] as num).toInt().clamp(1, 24 * 60),
      room: j['room'] is String ? j['room'] as String : '',
      kind: SlotKind.byName(j['kind'] as String?),
      from: _parseDate(j['start']),
      until: _parseDate(j['end']),
      skipped: [for (final s in (j['skip'] as List?) ?? const []) ?_parseDate(s)],
    );
  }
}

/// A slot on a given day.
class Occurrence {
  final String folderId;
  final TimetableSlot slot;
  final DateTime start, end;
  const Occurrence(this.folderId, this.slot, this.start, this.end);

  DateTime get day => _day(start);
}

/// The weekly timetable of a course (kept as `timetable:<folder id>` in the settings, synced like the courses).
class Timetable {
  /// The reminder goes off this long before a slot, when [remind] is on.
  static const defaultLead = 15;

  final String folderId;
  final List<TimetableSlot> slots;

  /// Reminders before the slots (opt-in, per course), and how many minutes before.
  final bool remind;
  final int remindMinutes;

  /// The saved template new lecture notes start from (null: a blank note).
  final String? templateId;

  final bool removed;

  const Timetable({required this.folderId, this.slots = const [], this.remind = false, this.remindMinutes = defaultLead, this.templateId, this.removed = false});

  List<Occurrence> occurrencesOn(DateTime day) => [
        for (final s in slots)
          if (s.occursOn(day)) Occurrence(folderId, s, s.startOn(day), s.endOn(day)),
      ]..sort((a, b) => a.start.compareTo(b.start));

  /// The slots that take place from [from] to [to] (exclusive), in order.
  List<Occurrence> occurrencesIn(DateTime from, DateTime to) {
    final out = <Occurrence>[];
    for (var d = _day(from); d.isBefore(to); d = DateTime(d.year, d.month, d.day + 1)) {
      for (final o in occurrencesOn(d)) {
        if (o.end.isAfter(from) && o.start.isBefore(to)) out.add(o);
      }
    }
    return out;
  }

  Timetable copyWith({List<TimetableSlot>? slots, bool? remind, int? remindMinutes, String? Function()? templateId}) => Timetable(
        folderId: folderId,
        slots: slots ?? this.slots,
        remind: remind ?? this.remind,
        remindMinutes: remindMinutes ?? this.remindMinutes,
        templateId: templateId == null ? this.templateId : templateId(),
      );

  Map<String, Object?> toJson() => removed
      ? {'folder': folderId, 'removed': true}
      : {
          'folder': folderId,
          'slots': [for (final s in slots) s.toJson()],
          'template': ?templateId,
        };

  static Timetable? fromJson(Object? j) {
    if (j is! Map || j['folder'] is! String) return null;
    return Timetable(
      folderId: j['folder'] as String,
      slots: [for (final s in (j['slots'] as List?) ?? const []) ?TimetableSlot.fromJson(s)],
      remind: j['remind'] is num,
      remindMinutes: j['remind'] is num ? (j['remind'] as num).toInt().clamp(1, 24 * 60) : defaultLead,
      templateId: j['template'] is String ? j['template'] as String : null,
      removed: j['removed'] == true,
    );
  }
}

/// A run of weeks of one slot as a repeating calendar event: the first day, and the last day it repeats to (null: for ever).
typedef CalendarRun = ({DateTime first, DateTime? last});

/// The runs of weeks of [slot], split where a week is skipped (a repeating event cannot leave a week out in what a calendar is written
/// with here). [from] is where it starts when the slot has no start date. A slot with no end date, no skipped week after [from] is one run
/// with no end.
List<CalendarRun> calendarRuns(TimetableSlot slot, DateTime from) {
  var d = _day(slot.from ?? from);
  while (d.weekday != slot.weekday) {
    d = DateTime(d.year, d.month, d.day + 1);
  }
  final runs = <CalendarRun>[];
  DateTime? first;
  final last = slot.until;
  // (after the last skipped week, or the end date, the weeks run on)
  final horizon = [?last, ...slot.skipped.where((s) => !s.isBefore(mondayOf(d)))].fold<DateTime?>(null, (m, x) => m == null || x.isAfter(m) ? x : m);
  final stop = horizon == null ? d : DateTime(horizon.year, horizon.month, horizon.day + 14);
  var cursor = d;
  DateTime? previous;
  while (!cursor.isAfter(stop)) {
    final skippedWeek = slot.skipped.contains(mondayOf(cursor));
    final over = last != null && cursor.isAfter(last);
    if (!skippedWeek && !over) {
      first ??= cursor;
      previous = cursor;
    } else if (first != null) {
      runs.add((first: first, last: previous));
      first = null;
    }
    cursor = DateTime(cursor.year, cursor.month, cursor.day + 7);
  }
  if (first != null) runs.add((first: first, last: last == null ? null : previous));
  return runs;
}

/// The repeating events that put the slots of [t] into one of the person's own calendars ("Add to my calendar"): one per run of weeks of
/// each slot (see [calendarRuns]), weekly, from [from] on when a slot has no start date.
List<NewEvent> calendarEventsOf(Timetable t, String course, DateTime from) {
  final out = <NewEvent>[];
  for (final slot in t.slots) {
    for (final (i, run) in calendarRuns(slot, from).indexed) {
      final rule = RepeatRule(frequency: RepeatFrequency.weekly, end: run.last == null ? RepeatEnd.never : RepeatEnd.onDay, until: run.last);
      out.add(NewEvent(
        title: course.isEmpty ? slot.kind.label : '$course · ${slot.kind.label}',
        start: slot.startOn(run.first),
        end: slot.endOn(run.first),
        location: slot.room,
        alarms: t.remind ? [t.remindMinutes] : null,
        rrule: rule.toRrule(),
        uid: 'timetable-${t.folderId}-${slot.id}-$i',
      ));
    }
  }
  return out;
}

/// The timetables of the courses, kept in the settings.
class TimetableRepository extends ChangeNotifier {
  static const keyPrefix = 'timetable:';

  /// The person's own reminder setting of a course (opt-in and minutes before), synced between their devices only. The timetable line is
  /// shared with the classmates of a shared course, so the reminder must not live in it.
  static const alarmPrefix = 'timetable_alarm:';

  final SettingsRepository settings;

  /// The names of the folders by id (the courses' names); null: no names.
  final Future<Map<String, String>> Function()? folderNames;
  StreamSubscription<String>? _sync;

  TimetableRepository(this.settings, {this.folderNames}) {
    _sync = settings.changedBySync.listen((key) {
      if (key.startsWith(keyPrefix) || key.startsWith(alarmPrefix)) unawaited(load());
    });
  }

  Map<String, Timetable> _tables = const {};
  Map<String, String> _names = const {};

  /// The timetables (not the removed ones), by folder.
  Map<String, Timetable> get tables => _tables;

  Timetable? of(String? folderId) => folderId == null ? null : _tables[folderId];

  /// The name of the course of a folder ('' when it is not known).
  String nameOf(String folderId) => _names[folderId] ?? '';

  Future<void> load() async {
    final all = await settings.allWhere((k) => k.startsWith(keyPrefix));
    final alarms = await settings.allWhere((k) => k.startsWith(alarmPrefix));
    final out = <String, Timetable>{};
    for (final e in all.entries) {
      try {
        var t = Timetable.fromJson(jsonDecode(e.value.value));
        if (t == null || t.removed) continue;
        final own = alarms['$alarmPrefix${t.folderId}'];
        if (own != null) {
          final a = _alarmFromJson(own.value);
          if (a != null) t = t.copyWith(remind: a.on, remindMinutes: a.minutes);
        } else if (t.remind) {
          // (an older timetable line still holds the flag: it becomes the person's own setting once)
          await settings.set('$alarmPrefix${t.folderId}', jsonEncode({'on': true, 'minutes': t.remindMinutes}));
        }
        out[t.folderId] = t;
      } on FormatException {
        // (a broken line is left out)
      }
    }
    _tables = out;
    await refreshNames();
    notifyListeners();
  }

  static ({bool on, int minutes})? _alarmFromJson(String text) {
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      final m = j['minutes'];
      return (on: j['on'] == true, minutes: m is num ? m.toInt().clamp(1, 24 * 60) : Timetable.defaultLead);
    } on FormatException {
      return null;
    }
  }

  /// Reads the course names again (a folder was renamed).
  Future<void> refreshNames() async {
    try {
      _names = await folderNames?.call() ?? _names;
    } catch (_) {
      // (the names stay as they were)
    }
  }

  Future<void> save(Timetable t) async {
    if (t.slots.isEmpty && !t.remind) return remove(t.folderId);
    await settings.set('$keyPrefix${t.folderId}', jsonEncode(t.toJson()));
    final own = '$alarmPrefix${t.folderId}';
    final alarm = jsonEncode({'on': t.remind, 'minutes': t.remindMinutes});
    if (await settings.get(own) != alarm) await settings.set(own, alarm);
    _tables = {..._tables, t.folderId: t};
    notifyListeners();
  }

  /// The course has no timetable any more (a line that says so stays, so that the other devices hear of it).
  Future<void> remove(String folderId) async {
    await settings.set('$keyPrefix$folderId', jsonEncode(Timetable(folderId: folderId, removed: true).toJson()));
    _tables = {..._tables}..remove(folderId);
    notifyListeners();
  }

  /// Every slot of every course from [from] to [to] (exclusive), in order.
  List<Occurrence> occurrencesIn(DateTime from, DateTime to) =>
      [for (final t in _tables.values) ...t.occurrencesIn(from, to)]..sort((a, b) => a.start.compareTo(b.start));

  /// The slot that is on now, or begins within [lead]: what "today's lecture" offers. A lecture comes before an exercise or a lab that
  /// overlaps it.
  Occurrence? current(DateTime now, {Duration lead = const Duration(minutes: 15)}) {
    final found = [
      for (final o in occurrencesIn(DateTime(now.year, now.month, now.day), DateTime(now.year, now.month, now.day + 1)))
        if (!now.isBefore(o.start.subtract(lead)) && now.isBefore(o.end)) o,
    ];
    if (found.isEmpty) return null;
    found.sort((a, b) {
      final k = a.slot.kind.index.compareTo(b.slot.kind.index);
      return k != 0 ? k : a.start.compareTo(b.start);
    });
    return found.first;
  }

  /// The slot [slotId] of the course of [folderId] that begins at [start], or null.
  Occurrence? occurrenceAt(String folderId, String slotId, DateTime start) {
    final t = _tables[folderId];
    if (t == null) return null;
    for (final o in t.occurrencesOn(start)) {
      if (o.slot.id == slotId) return o;
    }
    return null;
  }

  /// The reminders of the courses that ask for them, going off between [from] and [to].
  List<EventAlarm> alarms(DateTime from, DateTime to) {
    final out = <EventAlarm>[];
    for (final t in _tables.values) {
      if (!t.remind) continue;
      final name = nameOf(t.folderId);
      for (final o in t.occurrencesIn(from, to.add(const Duration(days: 1)))) {
        final at = o.start.subtract(Duration(minutes: t.remindMinutes));
        if (at.isBefore(from) || !at.isBefore(to)) continue;
        out.add(EventAlarm(key: 'timetable|${t.folderId}|${o.slot.id}|${o.start.millisecondsSinceEpoch}', title: name.isEmpty ? o.slot.kind.label : '$name · ${o.slot.kind.label}', at: at));
      }
    }
    return out;
  }

  @override
  void dispose() {
    _sync?.cancel();
    super.dispose();
  }
}

/// The title of the note of a lecture: `<course> – <date>`.
String lectureNoteTitle(String course, DateTime day) => '$course – ${_dateText(day)}';

/// The note of the lecture of [day] for the course of [folderId]: the one with that title in the folder, or a new one (from the saved
/// template of the timetable when it names one that can be opened, else a blank note, like every new note). Returns its id and whether it
/// was made now.
Future<({String id, bool created})> openOrCreateLectureNote(NoteRepository repository, {required String folderId, required String course, required DateTime day, TemplateService? templates, String? templateId}) async {
  final title = lectureNoteTitle(course, day);
  for (final n in await repository.listNotes()) {
    if (n.folderId == folderId && n.title.trim().toLowerCase() == title.toLowerCase()) return (id: n.id, created: false);
  }
  String? id;
  if (templateId != null && templates != null) {
    try {
      id = await templates.createFromSaved(templateId, folderId: folderId);
    } catch (_) {
      id = null; // (a template that cannot be opened: a blank note)
    }
    if (id != null) await repository.renameNote(id, title);
  }
  id ??= await repository.createNote(title: title, folderId: folderId);
  return (id: id, created: true);
}
