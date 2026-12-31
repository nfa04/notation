import 'package:caldav/caldav.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:xml/xml.dart';

import '../models/day_event.dart';
import 'ics.dart';

import 'task_sync.dart';

export '../models/day_event.dart';

/// The day a to-do is due, as the user sees it.
DateTime? dueDayOf(CalendarTodo t) {
  final d = t.due;
  if (d == null) return null;
  // all-day dues are plain dates (kept as UTC midnight); timed ones are moments
  final day = t.isAllDay ? d : d.toLocal();
  return DateTime(day.year, day.month, day.day);
}

/// One server calendar's to-dos, for [syncTasks].
class CalDavRemoteTodos implements RemoteTodos {
  final CalDavClient client;
  final Calendar calendar;

  CalDavRemoteTodos(this.client, this.calendar);

  static RemoteTodo _remote(CalendarTodo t) => RemoteTodo(
        uid: t.uid,
        href: t.href.toString(),
        etag: t.etag,
        title: t.summary,
        dueDate: dueDayOf(t),
        done: t.isCompleted,
        notes: t.description,
        handle: t,
      );

  @override
  Future<List<RemoteTodo>> list() async => [
        for (final t in await client.getTodos(calendar))
          // a modified single occurrence of a repeating to-do is not a task of its own
          if (t.recurrenceId == null) _remote(t),
      ];

  @override
  Future<RemoteTodo> create(String uid, TodoFields f) async {
    final due = f.dueDate;
    final created = await client.createTodo(
      calendar,
      CalendarTodo(
        uid: uid,
        calendarId: calendar.uid,
        summary: f.title,
        due: due == null ? null : DateTime.utc(due.year, due.month, due.day),
        isAllDay: due != null,
        status: f.done ? TodoStatus.completed : TodoStatus.needsAction,
        percentComplete: f.done ? 100 : null,
        completed: f.done ? DateTime.now().toUtc() : null,
      ),
    );
    return _remote(created);
  }

  /// Writes only what this app edits and keeps the rest of the to-do (notes,
  /// priority, repeat rule). Properties the library does not model, like
  /// sub-task links or alarms, are not preserved by it.
  @override
  Future<RemoteTodo> update(RemoteTodo existing, TodoFields f) async {
    final base = existing.handle as CalendarTodo;
    final due = f.dueDate;
    final dueChanged = due != dueDayOf(base);

    final updated = await client.updateTodo(CalendarTodo(
      uid: base.uid,
      calendarId: base.calendarId,
      href: base.href,
      etag: base.etag,
      summary: f.title,
      description: f.notes ?? base.description,
      location: base.location,
      // an unchanged due date keeps its original time; a changed one is a plain date
      dtstart: dueChanged ? null : base.dtstart,
      due: !dueChanged ? base.due : (due == null ? null : DateTime.utc(due.year, due.month, due.day)),
      isAllDay: dueChanged ? due != null : base.isAllDay,
      status: f.done ? TodoStatus.completed : (base.status == TodoStatus.completed ? TodoStatus.needsAction : base.status),
      completed: f.done ? (base.completed ?? DateTime.now().toUtc()) : null,
      percentComplete: f.done ? 100 : (base.percentComplete == 100 ? null : base.percentComplete),
      priority: base.priority,
      rrule: base.rrule,
      recurrenceId: base.recurrenceId,
      exdate: base.exdate,
      isReadOnly: base.isReadOnly,
    ));
    return _remote(updated);
  }

  @override
  Future<void> delete(RemoteTodo existing) => client.deleteTodo(existing.handle as CalendarTodo);
}

/// A calendar, as far as looks are concerned.
class CalendarInfo {
  /// Same as [DayEvent.calendarKey].
  final String key;
  final String name;
  final String? color;

  /// Events cannot be added to it.
  final bool readOnly;

  const CalendarInfo(this.key, this.name, this.color, {this.readOnly = false});
}

/// An event the person makes (see `CalDavService.createEvent`).
class NewEvent {
  final String title;

  /// Local time; for an all-day event the first day.
  final DateTime start;

  /// Local time; for an all-day event the last day (inclusive); null: a single day, or no end.
  final DateTime? end;
  final bool allDay;
  final String description;

  /// Place and link of the event; null: leave as they are (a change) or none (a new event); '' takes it away.
  final String? location;
  final String? url;

  /// Minutes before the start at which to be reminded; null: leave as they are, empty: none.
  final List<int>? alarms;

  /// Email addresses of the people invited; null: leave as they are, empty: none.
  final List<String>? attendees;

  /// The repeat rule (RRULE without the prefix); null: leave as it is, '': does not repeat.
  final String? rrule;

  /// A change that does not touch the notes ([description] is then not what the event has).
  final bool keepNotes;

  /// The event's UID where the calendar lets it be chosen (a server calendar): an event made twice with the same UID is one event, so two
  /// devices that both write it do not make it twice. Null: a new one is made up.
  final String? uid;

  const NewEvent({
    required this.title,
    required this.start,
    this.end,
    this.allDay = false,
    this.description = '',
    this.uid,
    this.location,
    this.url,
    this.alarms,
    this.attendees,
    this.rrule,
    this.keepNotes = false,
  });
}

/// The iCalendar texts (`calendar-data`) in the answer of a calendar-query REPORT.
List<String> calendarDataOf(String multistatus) => [
      for (final e in XmlDocument.parse(multistatus).descendantElements.where((e) => e.name.local == 'calendar-data'))
        if (e.innerText.trim().isNotEmpty) e.innerText,
    ];

/// Where each event of a calendar-query answer lives on the server: its UID (as in the file's first VEVENT) to the address of
/// its file. Changing or deleting an event needs it, and [expandServerEvents] only sees the texts.
Map<String, String> eventAddressesOf(String multistatus) {
  final found = <String, String>{};
  for (final r in XmlDocument.parse(multistatus).descendantElements.where((e) => e.name.local == 'response')) {
    final href = r.childElements.where((e) => e.name.local == 'href').map((e) => e.innerText.trim()).firstOrNull;
    final data = r.descendantElements.where((e) => e.name.local == 'calendar-data').map((e) => e.innerText).firstOrNull;
    if (href == null || href.isEmpty || data == null || data.trim().isEmpty) continue;
    try {
      for (final e in parseIcs(data).events) {
        if (e.uid.isNotEmpty) found.putIfAbsent(e.uid, () => href);
      }
    } catch (_) {}
  }
  return found;
}

/// [e] as the event the app shows.
DayEvent dayEventFrom(CalendarEvent e, Calendar calendar) {
  // all-day events are plain dates (UTC midnight): do not shift them by the time zone
  DateTime conv(DateTime d) => e.isAllDay ? DateTime(d.year, d.month, d.day) : d.toLocal();
  return DayEvent(
    title: e.summary,
    start: conv(e.start),
    end: e.end == null ? null : conv(e.end!),
    allDay: e.isAllDay,
    calendarName: calendar.displayName,
    color: calendar.color,
    repeats: e.rrule != null,
    calendarKey: calendar.href.toString(),
    uid: e.uid,
    href: e.href?.toString() ?? '',
  );
}

/// The events of one server calendar between [from] and [to] out of the raw [texts] the server sent.
///
/// The `caldav` package reads only the first event of a file and does not repeat anything, so a weekly
/// meeting showed once and a changed occurrence not at all. This reads every event, repeats them, and
/// applies the changes and cancellations ([expandIcs]).
///
/// [addresses] (see [eventAddressesOf]) gives the events the address of their file on the server.
List<DayEvent> expandServerEvents(List<String> texts, DateTime from, DateTime to, Calendar calendar, {Map<String, String> addresses = const {}}) {
  final events = <IcsEvent>[];
  for (final text in texts) {
    try {
      events.addAll(parseIcs(text).events);
    } catch (e) {
      debugPrint('reading one event of ${calendar.displayName} failed: $e');
    }
  }
  final expanded = expandIcs(IcsCalendar(events: events), from, to,
      calendarName: calendar.displayName, key: calendar.href.toString(), color: calendar.color);
  if (addresses.isEmpty) return expanded;
  return [for (final e in expanded) e.href.isEmpty && addresses.containsKey(e.uid) ? e.withHref(addresses[e.uid]!) : e];
}
