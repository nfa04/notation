/// An event of a server calendar, for display.
class DayEvent {
  final String title;
  final DateTime start; // local time
  final DateTime? end; // local time; for all-day events the last day (inclusive)
  final bool allDay;
  final String calendarName;
  final String? color;
  final bool repeats;

  /// Which calendar and event this is, for looks the user attached to them
  /// (empty when unknown). The calendar key is the calendar's address on the
  /// server, or `phone:<id>` for a phone calendar.
  final String calendarKey;
  final String uid;

  /// Where the event is on the server (empty for a phone event, or when unknown): what deleting it needs.
  final String href;

  /// The event's notes where they are known (an event of the app's own calendar); null: not known, so an edit leaves them alone.
  final String? notes;

  /// What the event says about itself where it is known (null: not known); see [NewEvent].
  final String? location;
  final String? url;
  final List<String>? attendees;
  final List<int>? alarms;

  /// The repeat rule as written (RRULE without the prefix); null for an event that does not repeat or where it is not known.
  final String? rrule;

  const DayEvent({
    required this.title,
    required this.start,
    this.end,
    required this.allDay,
    required this.calendarName,
    this.color,
    this.repeats = false,
    this.calendarKey = '',
    this.uid = '',
    this.href = '',
    this.notes,
    this.location,
    this.url,
    this.attendees,
    this.alarms,
    this.rrule,
  });

  Map<String, Object?> toJson() => {
        't': title,
        's': start.millisecondsSinceEpoch,
        'e': end?.millisecondsSinceEpoch,
        'a': allDay,
        'n': calendarName,
        'c': color,
        'r': repeats,
        'k': calendarKey,
        'u': uid,
        'h': href,
        if (notes != null) 'd': notes,
        if (location != null) 'l': location,
        if (url != null) 'x': url,
        if (attendees != null) 'p': attendees,
        if (alarms != null) 'm': alarms,
        if (rrule != null) 'z': rrule,
      };

  static DayEvent fromJson(Map<String, Object?> j) => DayEvent(
        title: j['t'] as String,
        start: DateTime.fromMillisecondsSinceEpoch(j['s'] as int),
        end: j['e'] == null ? null : DateTime.fromMillisecondsSinceEpoch(j['e'] as int),
        allDay: j['a'] as bool,
        calendarName: j['n'] as String,
        color: j['c'] as String?,
        repeats: j['r'] as bool,
        calendarKey: j['k'] as String,
        uid: j['u'] as String,
        href: j['h'] as String? ?? '', // (not in events kept by an older version)
        notes: j['d'] as String?,
        location: j['l'] as String?,
        url: j['x'] as String?,
        attendees: (j['p'] as List?)?.cast<String>(),
        alarms: (j['m'] as List?)?.cast<int>(),
        rrule: j['z'] as String?,
      );

  DayEvent withHref(String href) => copyWith(href: href);

  DayEvent copyWith({String? href, String? notes, String? location, String? url}) => DayEvent(
        title: title,
        start: start,
        end: end,
        allDay: allDay,
        calendarName: calendarName,
        color: color,
        repeats: repeats,
        calendarKey: calendarKey,
        uid: uid,
        href: href ?? this.href,
        notes: notes ?? this.notes,
        location: location ?? this.location,
        url: url ?? this.url,
        attendees: attendees,
        alarms: alarms,
        rrule: rrule,
      );

  /// Whether the event is on [day] (a date without time).
  bool occursOn(DateTime day) {
    final first = DateTime(start.year, start.month, start.day);
    final lastSource = end ?? start;
    var last = DateTime(lastSource.year, lastSource.month, lastSource.day);
    // a timed event ending exactly at midnight does not reach into that day
    if (!allDay && end != null && end!.hour == 0 && end!.minute == 0 && last.isAfter(first)) {
      last = DateTime(last.year, last.month, last.day - 1);
    }
    return !day.isBefore(first) && !day.isAfter(last);
  }
}
