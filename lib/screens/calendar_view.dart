import '../widgets/delete_rule.dart';
import '../util/user_message.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'dart:async';
import '../l10n/language.dart';
import '../l10n/dates.dart';

import 'package:flutter/material.dart' hide Text;
import '../l10n/text.dart';

import '../data/live_query.dart';
import '../data/repo_changes.dart';
import '../data/event_repository.dart';
import '../sync/local_events.dart';
import '../data/task_repository.dart';
import '../sync/caldav_remote.dart';
import '../sync/caldav_service.dart';
import '../sync/device_calendar_service.dart';
import '../sync/ics_service.dart';
import '../data/style_repository.dart';
import '../style/calendar_style.dart';
import '../style/style_dialog.dart';
import '../style/style_service.dart';
import '../style/styled_box.dart';
import '../app/app_services.dart';
import 'package:notation_content/data/note_data.dart';
import '../features/feature.dart';
import '../review/course.dart';
import '../review/deadlines.dart';
import '../review/timetable.dart';
import 'course_plan_actions.dart';
import 'deadline_sheet.dart';
import 'study_session_screen.dart' show OpenNoteAt;
import 'timetable_screen.dart';
import 'calendar_customize_screen.dart';
import 'caldav_settings_screen.dart';
import 'week_view.dart';
import 'event_dialogs.dart';
import '../sync/task_calendar_mirror.dart';
import '../reminders/reminder.dart';
import '../reminders/reminder_service.dart';
import 'reminders_screen.dart';
import '../style/motion.dart';
import '../style/platform_dialog.dart';
import '../style/touch_size.dart';

/// Month calendar on the left, tasks on the right.
class CalendarView extends StatefulWidget {
  /// Tells the page it was brought to the front again (it was kept, out of sight): it reads what changed meanwhile.
  final TaskRepository repository;

  /// Optional: without it the calendar works on local tasks only.
  final CalDavService? caldav;

  /// Optional: events from the phone's own calendars (Android and iOS).
  final DeviceCalendarService? device;
  final IcsCalendarService? ics;

  /// Colours, borders and emoji; without it the calendar keeps the classic look.
  final StyleService? style;

  /// Puts tasks on a calendar as events; null: not offered.
  final TaskCalendarMirror? mirror;

  /// "Remind me" on a task (it can come back every day, week...); null: not offered.
  final ReminderService? reminders;

  /// The app's own calendars; null: only the calendars of a server, the phone and subscribed ones are shown.
  final EventRepository? local;

  /// The app's services, for the timetable of the courses (shown as a read-only layer, with "Add to my calendar"); null: no timetable.
  final AppServices? app;

  /// Opens a course (its folder) from a deadline; null: not offered.
  final void Function(String folderId)? onOpenCourse;

  /// Opens a note at a page (an item of a study plan opened from a deadline); null: not offered.
  final OpenNoteAt? onOpenNoteAt;

  const CalendarView({super.key, required this.repository, this.local, this.caldav, this.device, this.ics, this.style, this.mirror, this.reminders, this.app, this.onOpenCourse, this.onOpenNoteAt});

  @override
  State<CalendarView> createState() => _CalendarViewState();
}

/// The calendar key of the events of the timetable layer (followed by the course's folder id).
const timetableKeyPrefix = 'timetable:';

/// Whether the timetable layer is shown in the calendar ('0': hidden). A setting of this device (it is not synced).
const timetableLayerKey = 'calendar_timetable_layer';

/// The calendar key of the events of the deadlines layer (followed by the course's folder id).
const deadlineKeyPrefix = 'deadline:';

/// Whether the deadlines layer is shown in the calendar ('0': hidden). A setting of this device (it is not synced).
const deadlineLayerKey = 'calendar_deadline_layer';

String _formatDay(DateTime d) => tr('{weekday}, {day} {month} {year}',
    {'weekday': weekdayName(d.weekday), 'day': d.day, 'month': monthName(d.month), 'year': d.year});

class _CalendarViewState extends State<CalendarView> {
  List<Task> _tasks = [];
  bool _loaded = false;
  late DateTime _month = DateTime(dayOf(DateTime.now()).year, dayOf(DateTime.now()).month);
  DateTime _selected = dayOf(DateTime.now());
  final _newTask = TextEditingController();

  List<DayEvent> _events = [];
  bool _weekMode = false;
  int _loadToken = 0;
  Timer? _syncTimer;
  DateTime? _seenSync;

  CalDavService? get _caldav => widget.caldav;

  late final StyleService _style = widget.style ?? StyleService.inMemory();

  TaskRepository get _repo => widget.repository;

  /// Loads the tasks again when they change under the list (an agent, a sync).
  late final LiveQuery<void> _live = LiveQuery<void>(query: _reload, onResult: (_) {}, relevant: LiveQuery.ofKinds(const {RepoKind.task}));
  StreamSubscription<void>? _localLive;

  @override
  void initState() {
    super.initState();
    FirstWeekday.instance.addListener(_weekdayChanged);
    _live.start();
    _seenSync = _caldav?.lastSync;
    _caldav?.addListener(_onServiceChanged);
    widget.device?.addListener(_loadEvents);
    widget.ics?.addListener(_loadEvents);
    widget.app?.timetable?.addListener(_loadEvents);
    unawaited(_readTimetableLayer());
    _courses?.addListener(_loadFolderNames);
    if (_courses != null) {
      _folderLive.start();
      unawaited(_readDeadlineLayer());
    }
    _localLive = widget.local?.changes.listen((_) {
      if (mounted) _loadEvents();
    });
    widget.ics?.refreshStale(); // followed calendars that got old
    _style.addListener(_onStyleChanged);
    // catch up when the tab is opened; after this frame, because syncing tells its listeners at once and a listener may be
    // building right now ("setState() called during build")
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _caldav?.isConnected == true) _caldav!.sync();
    });
    _loadEvents(revalidate: true);
    widget.mirror?.addListener(_onStyleChanged);
    widget.mirror?.runSoon();
  }

  @override
  void dispose() {
    FirstWeekday.instance.removeListener(_weekdayChanged);
    _live.dispose();
    _localLive?.cancel();
    widget.mirror?.removeListener(_onStyleChanged);
    _syncTimer?.cancel();
    _caldav?.removeListener(_onServiceChanged);
    widget.device?.removeListener(_loadEvents);
    widget.ics?.removeListener(_loadEvents);
    widget.app?.timetable?.removeListener(_loadEvents);
    _courses?.removeListener(_loadFolderNames);
    if (_courses != null) _folderLive.dispose();
    _style.removeListener(_onStyleChanged);
    _newTask.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final tasks = await _repo.listTasks();
    if (mounted) {
      setState(() {
      _tasks = tasks;
      _loaded = true;
    });
    }
  }

  void _onStyleChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _openCustomize() => Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => CalendarCustomizeScreen(style: _style, caldav: _caldav, device: widget.device, ics: widget.ics)));

  // ---- custom looks ----------------------------------------------------------

  Future<void> _styleEvent(DayEvent e) async {
    if (e.uid.isEmpty) return;
    final key = StyleService.eventKey(e);
    final result = await showStyleDialog(
      context,
      title: 'Style this event',
      sample: e.title,
      initial: _style.styleOf(StyleScope.event, key) ?? const ItemStyle(),
      base: _style.defaultEventStyle(e),
    );
    if (result != null) await _style.setStyle(StyleScope.event, key, result);
  }

  Future<void> _styleTask(Task t) async {
    final result = await showStyleDialog(
      context,
      title: 'Style this task',
      sample: t.title,
      initial: _style.styleOf(StyleScope.task, t.id) ?? const ItemStyle(),
      base: _style.defaultItemStyle,
    );
    if (result != null) await _style.setStyle(StyleScope.task, t.id, result);
  }

  Future<void> _styleDay(DateTime day) async {
    final key = StyleService.dayKey(day);
    final result = await showStyleDialog(
      context,
      title: 'Decorate this day',
      sample: _formatDay(day),
      initial: _style.styleOf(StyleScope.day, key) ?? const ItemStyle(),
      base: _style.defaultItemStyle,
      showBorder: false,
    );
    if (result != null) await _style.setStyle(StyleScope.day, key, result);
  }

  /// Long press (touch) or right click (mouse) opens the style dialog.
  Widget _stylable(VoidCallback onStyle, Widget child) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: onStyle,
        onSecondaryTap: onStyle,
        child: child,
      );

  /// A sync finished (or the account changed): show what it brought.
  void _onServiceChanged() {
    if (!mounted) return;
    final sync = _caldav!.lastSync;
    if (sync != _seenSync || !_caldav!.isConnected) {
      _seenSync = sync;
      _reload();
      _loadEvents();
    }
    setState(() {});
  }

  void _weekdayChanged() {
    if (!mounted) return;
    setState(() {});
    _loadEvents();
  }

  /// The first day of the week that contains the selected day (Monday, Sunday or Saturday, as set).
  DateTime get _weekStart => weekStartOf(_selected, FirstWeekday.instance.weekday);

  /// The days the current view shows: the month grid or the week.
  (DateTime, DateTime) get _visibleRange {
    if (_weekMode) {
      final start = _weekStart;
      return (start, DateTime(start.year, start.month, start.day + 7));
    }
    final days = monthGrid(_month, FirstWeekday.instance.weekday);
    return (days.first, days.last.add(const Duration(days: 1)));
  }

  /// Calendars that events can be added to (server and phone), as far as known.
  List<CalendarInfo> _writable = [];

  /// Loads the events of the days shown. What the server answered last time comes first, from the database, so that the
  /// calendar is not empty while the server is asked; the answer then replaces it ([revalidate]: whatever was kept in memory is not trusted).
  Future<void> _loadEvents({bool revalidate = false}) async {
    final caldav = _caldav?.isConnected == true ? _caldav : null;
    final device = widget.device;
    final (from, to) = _visibleRange;
    final token = ++_loadToken; // a newer request makes this answer obsolete
    final others = Future.wait([
      if (device != null) device.events(from, to),
      if (widget.ics != null) widget.ics!.events(from, to),
      if (widget.local != null) _localEvents(from, to),
      if (widget.app?.timetable != null && _showTimetable) Future.value(_timetableEvents(from, to)),
    ]);
    List<DayEvent> merge(List<DayEvent> served, List<List<DayEvent>> rest) =>
        [...served, for (final l in rest) ...l]..sort((a, b) => a.start.compareTo(b.start));
    if (caldav != null && (revalidate || _events.isEmpty)) {
      final kept = await caldav.cachedEvents(from, to);
      if (kept != null) {
        final rest = await others;
        if (mounted && token == _loadToken) setState(() => _events = merge(kept, rest));
      }
    }
    final fresh = caldav == null ? const <DayEvent>[] : await caldav.events(from, to, fresh: revalidate);
    final events = merge(fresh, await others);
    if (mounted && token == _loadToken) setState(() => _events = [for (final e in events) if (!_isMirrorOf(e)) e]);
    _loadWritable();
  }

  bool _showTimetable = true;

  Future<void> _readTimetableLayer() async {
    final saved = await widget.app?.timetable?.settings.get(timetableLayerKey);
    if (saved == '0' && mounted) {
      _showTimetable = false;
      unawaited(_loadEvents());
    }
  }

  Future<void> _toggleTimetableLayer() async {
    setState(() => _showTimetable = !_showTimetable);
    unawaited(widget.app!.timetable!.settings.set(timetableLayerKey, _showTimetable ? '1' : '0'));
    await _loadEvents();
  }

  /// The courses whose deadlines are shown; null: none (courses go with learning, and are not there when that is switched off).
  CourseRepository? get _courses {
    final app = widget.app;
    if (app == null) return null;
    final learning = app.planner != null || (app.cards != null && (app.features?.on(Feature.flashcards) ?? true));
    return learning ? app.courses : null;
  }

  /// What the sheet of a deadline needs for study plans; null: there are none.
  CoursePlanning? get _planning {
    final app = widget.app, courses = _courses;
    if (app == null || courses == null || app.planner == null) return null;
    return CoursePlanning(
        planner: app.planner!,
        courses: courses,
        repository: app.repository,
        cards: app.cards,
        onOpenNoteAt: widget.onOpenNoteAt);
  }

  /// The names of the folders, for the names of the courses (a course whose folder is gone shows nothing).
  Map<String, String> _folderNames = const {};

  /// Reads the folders again when they change (a course renamed, here or by a sync).
  late final LiveQuery<void> _folderLive = LiveQuery<void>(query: _loadFolderNames, onResult: (_) {}, relevant: LiveQuery.ofKinds(const {RepoKind.folder}));

  Future<void> _loadFolderNames() async {
    final List<FolderEntry> folders = await widget.app!.repository.listFolders();
    if (mounted) setState(() => _folderNames = {for (final f in folders) f.id: f.name});
  }

  bool _showDeadlines = true;

  Future<void> _readDeadlineLayer() async {
    final saved = await widget.app!.repository.settings.get(deadlineLayerKey);
    if (saved == '0' && mounted) setState(() => _showDeadlines = false);
  }

  void _toggleDeadlineLayer() {
    setState(() => _showDeadlines = !_showDeadlines);
    unawaited(widget.app!.repository.settings.set(deadlineLayerKey, _showDeadlines ? '1' : '0'));
  }

  /// The deadlines of the read-only "Deadlines" layer. One that is on the calendar already, as a task or an event of the same name on
  /// the same day (the part's name, or "course · part"), is not shown a second time.
  List<DayEvent> _deadlineEvents() {
    final courses = _courses;
    if (courses == null || !_showDeadlines) return const [];
    String key(String title, DateTime day) => '${title.trim().toLowerCase()}|${day.year}-${day.month}-${day.day}';
    final there = {
      for (final t in _tasks)
        if (t.dueDate != null) key(t.title, t.dueDate!),
      for (final e in _events) key(e.title, e.start),
    };
    final out = <DayEvent>[];
    for (final d in deadlinesOf(courses.courses.values)) {
      final course = _folderNames[d.course.folderId];
      if (course == null) continue;
      final title = '$course · ${d.part.name}';
      if (there.contains(key(title, d.due)) || there.contains(key(d.part.name, d.due))) continue;
      out.add(DayEvent(
        title: title,
        start: d.due,
        allDay: !d.timed,
        calendarName: tr('Deadlines'),
        calendarKey: '$deadlineKeyPrefix${d.course.folderId}',
        uid: d.part.id,
      ));
    }
    return out;
  }

  /// What the page shows: the events of the calendars with the deadlines among them (made again at every build, so that a task or a
  /// course that changed counts at once).
  List<DayEvent> _shownEvents = const [];

  Future<void> _deadlineDetails(DayEvent e) async {
    final folderId = e.calendarKey.substring(deadlineKeyPrefix.length);
    final deadline = deadlinesOf([?_courses?.of(folderId)]).where((d) => d.part.id == e.uid).firstOrNull;
    if (deadline == null) return;
    await showDeadlineSheet(context, deadline: deadline, courseName: _folderNames[folderId] ?? '', onOpenCourse: widget.onOpenCourse, planning: _planning);
  }

  /// The slots of the courses' timetables in [from, to) as events of the read-only "Timetable" layer.
  List<DayEvent> _timetableEvents(DateTime from, DateTime to) {
    final table = widget.app!.timetable!;
    return [
      for (final o in table.occurrencesIn(from, to))
        DayEvent(
          title: table.nameOf(o.folderId).isEmpty ? tr(o.slot.kind.label) : '${table.nameOf(o.folderId)} · ${tr(o.slot.kind.label)}',
          start: o.start,
          end: o.end,
          allDay: false,
          calendarName: tr('Timetable'),
          calendarKey: '$timetableKeyPrefix${o.folderId}',
          uid: o.slot.id,
          location: o.slot.room,
        ),
    ];
  }

  /// Writes the slots of [t] into one of the writable calendars as repeating events (the one the person picks when there are several).
  Future<void> _addTimetable(Timetable t, String course) async {
    if (_writable.isEmpty) return;
    var target = _writable.first;
    if (_writable.length > 1) {
      final picked = await showDialog<CalendarInfo>(
        context: context,
        builder: (context) => SimpleDialog(title: const Text('Which calendar?'), children: [
          for (final c in _writable) SimpleDialogOption(key: ValueKey('timetable-target-${c.key}'), onPressed: () => Navigator.pop(context, c), child: Text.verbatim(c.name)),
        ]),
      );
      if (picked == null) return;
      target = picked;
    }
    final now = DateTime.now();
    for (final e in calendarEventsOf(t, course, DateTime(now.year, now.month, now.day))) {
      await _writeNew(target, e);
    }
    _loadEvents(revalidate: true);
  }

  Future<void> _openTimetable() => openTimetable(context, widget.app!, addToCalendar: _writable.isEmpty ? null : _addTimetable);

  /// The events of the app's own calendars in [from, to) as the list shows them, repeats expanded.
  Future<List<DayEvent>> _localEvents(DateTime from, DateTime to) async {
    final repo = widget.local!;
    final calendars = {for (final c in await repo.calendars()) c.id: c};
    final result = <DayEvent>[];
    for (final e in await repo.eventsIn(from, to)) {
      final calendar = calendars[e.calendarId];
      if (calendar == null) continue;
      result.addAll(expandLocalEvent(e, from, to, calendarName: calendar.name, key: 'local:${calendar.id}', color: _hexOf(calendar.color)));
    }
    return result;
  }

  static String? _hexOf(int? argb) => argb == null ? null : '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  Future<void> _loadWritable() async {
    final caldav = _caldav?.isConnected == true ? _caldav : null;
    final list = [
      if (widget.local != null)
        for (final c in await widget.local!.calendars()) CalendarInfo('local:${c.id}', c.name, _hexOf(c.color)),
      ...?await caldav?.writableCalendars(),
      ...?await widget.device?.writableCalendars(),
    ];
    if (mounted && (list.length != _writable.length || [for (final c in list) c.key].join() != [for (final c in _writable) c.key].join())) {
      setState(() => _writable = list);
    }
  }

  Future<void> _newEvent() async {
    final added = await newEventDialog(context, day: _selected, targets: _writable, save: _writeNew);
    if (added) _loadEvents(revalidate: true);
  }

  /// Writes [event] into the app's own calendar [key] (`local:<id>`); with [id], the event of that id is changed.
  ///
  /// [old] is the event as the list showed it: of a series that is one day of it, and the series moves by as far as that day did.
  Future<void> _saveLocal(String key, NewEvent event, {String? id, DayEvent? old}) async {
    final repo = widget.local!;
    final previous = id == null ? null : await repo.event(id);
    final firstDay = dayOf(event.start);
    final lastDay = dayOf(event.end ?? event.start);
    final spanDays = lastDay.difference(firstDay).inHours ~/ 24 + 1; // (calendar days: an hour of summer time is no day)
    final minutes = (event.end ?? event.start.add(const Duration(hours: 1))).difference(event.start).inMinutes;
    var start = event.allDay ? firstDay : event.start;
    if (previous != null && previous.repeats && old != null) {
      final days = (dayOf(event.start).difference(dayOf(old.start)).inHours / 24).round();
      final moved = event.allDay ? 0 : (event.start.hour * 60 + event.start.minute) - (old.start.hour * 60 + old.start.minute);
      final p = previous.start;
      start = DateTime(p.year, p.month, p.day + days, p.hour, p.minute + moved);
    }
    final made = LocalEvent(
      id: id ?? '',
      calendarId: key.substring('local:'.length),
      title: event.title,
      start: start,
      // (all-day: stored as the start of the day after the last one)
      end: event.allDay ? DateTime(start.year, start.month, start.day + spanDays) : DateTime(start.year, start.month, start.day, start.hour, start.minute + minutes),
      allDay: event.allDay,
      location: event.location == null ? previous?.location : (event.location!.isEmpty ? null : event.location),
      url: event.url == null ? previous?.url : (event.url!.isEmpty ? null : event.url),
      notes: event.keepNotes ? previous?.notes : (event.description.isEmpty ? null : event.description),
      rrule: event.rrule == null ? previous?.rrule : (event.rrule!.isEmpty ? null : event.rrule),
      exdates: previous?.exdates ?? const [],
      overrides: previous?.overrides ?? const {},
      alarms: event.alarms ?? previous?.alarms ?? const [],
      attendees: event.attendees ?? previous?.attendees ?? const [],
    );
    if (previous == null) {
      await repo.createEvent(made);
    } else {
      await repo.updateEvent(made);
    }
  }

  /// Whether the event can be changed from here: it is in a calendar this app may write to, and it is known where it is. A series
  /// is changed as a whole (not on a phone calendar, where this app cannot write a series).
  bool _canEdit(DayEvent e) {
    if (!_writable.any((c) => c.key == e.calendarKey)) return false;
    if (e.calendarKey.startsWith('local:')) return widget.local != null && e.uid.isNotEmpty;
    return e.calendarKey.startsWith('phone:') ? widget.device != null && e.uid.isNotEmpty && !e.repeats : _caldav != null && e.href.isNotEmpty;
  }

  Future<void> _editEvent(DayEvent e) async {
    final changed = await newEventDialog(context, day: e.start, targets: _writable, existing: e, save: (target, event) async {
      if (target.key != e.calendarKey) {
        // a different calendar: the event is made there first, and only when that worked taken out of the old one
        await _writeNew(target, event);
        await _deleteEvent(e);
        return;
      }
      if (e.calendarKey.startsWith('local:')) {
        await _saveLocal(e.calendarKey, event, id: e.uid, old: e);
      } else if (e.calendarKey.startsWith('phone:')) {
        await widget.device!.updateEvent(e.uid, event);
      } else {
        await _caldav!.updateEvent(e.calendarKey, e.href, event, old: e);
      }
    });
    if (changed) _loadEvents(revalidate: true);
  }

  /// Makes [event] in [target], whatever kind of calendar that is.
  Future<void> _writeNew(CalendarInfo target, NewEvent event) async {
    if (target.key.startsWith('local:')) {
      await _saveLocal(target.key, event);
    } else if (target.key.startsWith('phone:')) {
      await widget.device!.createEvent(target.key.substring('phone:'.length), event);
    } else {
      await _caldav!.createEvent(target.key, event);
    }
  }

  /// Takes [e] out of its calendar.
  Future<void> _deleteEvent(DayEvent e) async {
    if (e.calendarKey.startsWith('local:')) {
      await widget.local!.deleteEvent(e.uid);
    } else if (e.calendarKey.startsWith('phone:')) {
      await widget.device!.deleteEvent(e.uid);
    } else {
      await _caldav!.deleteEvent(e.calendarKey, e.href);
    }
  }

  /// Events that only show a task that was put on a calendar are not shown twice: the task is shown.
  bool _isMirrorOf(DayEvent e) {
    final target = widget.mirror?.target;
    if (target == null || !e.allDay) return false;
    final here = e.calendarKey.startsWith('phone:') ? e.calendarKey : 'caldav:${e.calendarKey}';
    if (here != target) return false;
    return _tasks.any((t) => !t.done && t.title == e.title && t.dueDate != null && t.dueDate == dayOf(e.start));
  }

  void _setWeekMode(bool week) {
    setState(() {
      _weekMode = week;
      // the month grid follows the selected day
      _month = DateTime(_selected.year, _selected.month);
    });
    _loadEvents();
  }

  /// Moves the selected day by whole weeks.
  void _goToWeek(int weeks) {
    setState(() {
      _selected = DateTime(_selected.year, _selected.month, _selected.day + 7 * weeks);
      _month = DateTime(_selected.year, _selected.month);
    });
    _loadEvents();
  }

  String get _weekTitle {
    final start = _weekStart;
    final end = DateTime(start.year, start.month, start.day + 6);
    final startMonth = monthName(start.month);
    final endMonth = monthName(end.month);
    if (start.month == end.month) return tr('{d1} - {d2} {m2} {y2}', {'d1': start.day, 'd2': end.day, 'm2': endMonth, 'y2': end.year});
    String short(String m) => monthName(m == startMonth ? start.month : end.month, short: true);
    return start.year == end.year
        ? tr('{d1} {m1} - {d2} {m2} {y2}',
            {'d1': start.day, 'm1': short(startMonth), 'd2': end.day, 'm2': short(endMonth), 'y2': end.year})
        : tr('{d1} {m1} {y1} - {d2} {m2} {y2}', {
            'd1': start.day, 'm1': short(startMonth), 'y1': start.year, 'd2': end.day, 'm2': short(endMonth), 'y2': end.year});
  }

  void _goToMonth(DateTime month) {
    setState(() => _month = DateTime(month.year, month.month));
    _loadEvents();
  }

  /// Local changes reach the server a moment after the last edit.
  void _scheduleSync() {
    if (_caldav?.isConnected != true) return;
    _syncTimer?.cancel();
    _syncTimer = Timer(const Duration(seconds: 2), () => _caldav?.sync());
  }

  Future<void> _openSettings() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => CalDavSettingsScreen(device: widget.device, ics: widget.ics)));
    _onServiceChanged();
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context,).showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    }
    await _reload();
    _scheduleSync();
  }

  Future<void> _add() async {
    final title = _newTask.text.trim();
    if (title.isEmpty) return;
    _newTask.clear();
    await _run(() => _repo.createTask(title, dueDate: _selected));
  }

  Future<void> _edit(Task t) async {
    final title = TextEditingController(text: t.title);
    var due = t.dueDate;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => PlatformAlertDialog(
          title: const Text('Edit task'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: title, autofocus: true, decoration: InputDecoration(labelText: tr('Task'))),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: Text(due == null ? 'No due date' : _formatDay(due!))),
              TextButton(
                child: const Text('Pick date'),
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: due ?? _selected,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (d != null) setLocal(() => due = dayOf(d));
                },
              ),
              if (due != null) IconButton(icon: const Icon(Symbols.clear), tooltip: tr('No date'), onPressed: () => setLocal(() => due = null)),
            ]),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    final newTitle = title.text.trim();
    // The dialog is still animating out and its TextField reads the controller, so it is let go of once it is gone.
    Future<void>.delayed(const Duration(milliseconds: 600), title.dispose);
    if (saved == true && newTitle.isNotEmpty) {
      await _run(() => _repo.updateTask(t.id, title: newTitle, dueDate: due));
    }
  }

  // ---- derived data --------------------------------------------------------

  List<Task> _on(DateTime day) => _tasks.where((t) => t.dueDate == day).toList();

  List<Task> get _overdue {
    final today = dayOf(DateTime.now());
    return _tasks.where((t) => !t.done && t.dueDate != null && t.dueDate!.isBefore(today)).toList();
  }

  List<Task> get _undated => _tasks.where((t) => t.dueDate == null).toList();

  // ---- UI ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator.adaptive());
    final deadlines = _deadlineEvents();
    _shownEvents = deadlines.isEmpty ? _events : ([..._events, ...deadlines]..sort((a, b) => a.start.compareTo(b.start)));
    return Appear(rise: 0, child: Scaffold(
      backgroundColor: _style.backgroundFor(Theme.of(context).brightness),
      appBar: AppBar(
        title: const Text('Calendar'),
        backgroundColor: _style.backgroundFor(Theme.of(context).brightness),
        actions: _narrow ? _compactActions() : [
          if (widget.mirror != null)
            IconButton(
              key: const ValueKey('tasks-on-calendar'),
              icon: Icon(widget.mirror!.target == null ? Symbols.event_repeat : Symbols.event_repeat),
              tooltip: tr('Put tasks on a calendar'),
              onPressed: () => mirrorDialog(context, widget.mirror!),
            ),
          if (widget.app?.timetable != null)
            IconButton(
              key: const ValueKey('timetable-layer-toggle'),
              icon: Icon(_showTimetable ? Symbols.visibility : Symbols.visibility_off),
              tooltip: tr(_showTimetable ? 'Hide the timetable' : 'Show the timetable'),
              onPressed: _toggleTimetableLayer,
            ),
          if (_courses != null)
            IconButton(
              key: const ValueKey('deadline-layer-toggle'),
              icon: Icon(Symbols.flag, fill: _showDeadlines ? 1 : 0),
              tooltip: tr(_showDeadlines ? 'Hide the deadlines' : 'Show the deadlines'),
              onPressed: _toggleDeadlineLayer,
            ),
          if (widget.app?.timetable != null) IconButton(key: const ValueKey('open-timetable'), icon: const Icon(Symbols.calendar_view_week), tooltip: tr('Timetable'), onPressed: _openTimetable),
          IconButton(
            icon: const Icon(Symbols.palette),
            tooltip: tr('Make it cute'),
            onPressed: _openCustomize,
          ),
          if (_caldav != null) ...[
            if (_caldav!.isConnected)
              _caldav!.syncing
                  ? const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 14),
                      child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator.adaptive(strokeWidth: 2))),
                    )
                  : IconButton(
                      icon: Icon(_caldav!.lastSyncFailed ? Symbols.sync_problem : Symbols.sync,
                          color: _caldav!.lastSyncFailed ? Theme.of(context).colorScheme.error : null),
                      tooltip: tr('Sync now'),
                      onPressed: _caldav!.sync,
                    ),
            IconButton(
              icon: const Icon(Symbols.cloud),
              tooltip: tr('Calendar sync settings'),
              onPressed: _openSettings,
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
      // (the one thing to do on this page, with its name on it)
      floatingActionButton: _writable.isEmpty
          ? null
          : FloatingActionButton.extended(key: const ValueKey('new-event'), heroTag: 'new-event', onPressed: _newEvent, icon: const Icon(Symbols.add), label: const Text('New event')),
      body: _narrow
          // a phone: the day's list sits under the calendar instead of beside it
          ? Column(
              children: [
                Expanded(flex: 11, child: _buildCalendar()),
                const Divider(height: 1, thickness: 1),
                Expanded(flex: 9, child: _buildTaskPanel()),
              ],
            )
          : Row(
              children: [
                Expanded(child: _buildCalendar()),
                const VerticalDivider(width: 1, thickness: 1),
                SizedBox(width: 380, child: _buildTaskPanel()),
              ],
            ),
    ));
  }

  /// A phone's app bar has room for a sync button and a menu with the rest (the new-event button is at the foot of the page).
  List<Widget> _compactActions() => [
        if (_caldav?.isConnected == true)
          _caldav!.syncing
              ? const Padding(padding: EdgeInsets.symmetric(horizontal: 14), child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator.adaptive(strokeWidth: 2))))
              : IconButton(
                  icon: Icon(_caldav!.lastSyncFailed ? Symbols.sync_problem : Symbols.sync, color: _caldav!.lastSyncFailed ? Theme.of(context).colorScheme.error : null),
                  tooltip: tr('Sync now'),
                  onPressed: _caldav!.sync,
                ),
        PopupMenuButton<VoidCallback>(
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            if (widget.mirror != null) PopupMenuItem(value: () => mirrorDialog(context, widget.mirror!), child: Text(tr('Put tasks on a calendar'))),
            if (widget.app?.timetable != null) PopupMenuItem(value: _openTimetable, child: Text(tr('Timetable'))),
            if (widget.app?.timetable != null) PopupMenuItem(value: _toggleTimetableLayer, child: Text(tr(_showTimetable ? 'Hide the timetable' : 'Show the timetable'))),
            if (_courses != null) PopupMenuItem(value: _toggleDeadlineLayer, child: Text(tr(_showDeadlines ? 'Hide the deadlines' : 'Show the deadlines'))),
            PopupMenuItem(value: _openCustomize, child: Text(tr('Make it cute'))),
            if (_caldav != null) PopupMenuItem(value: _openSettings, child: Text(tr('Calendar sync settings'))),
          ],
        ),
      ];

  bool get _narrow => MediaQuery.sizeOf(context).width < 700;

  Widget _calendarTitle() => Text(
        _weekMode ? _weekTitle : '${monthName(_month.month)} ${_month.year}',
        overflow: TextOverflow.ellipsis,
        style: (_narrow ? Theme.of(context).textTheme.titleLarge : Theme.of(context).textTheme.headlineSmall)?.copyWith(fontWeight: FontWeight.w300),
      );

  Widget _modeSwitch() => SegmentedButton<bool>(
        showSelectedIcon: false,
        style: ButtonStyle(visualDensity: compactForMouse(context), minimumSize: fingerFriendly(context) ? const WidgetStatePropertyAll(Size(0, kMinInteractiveDimension)) : null),
        segments: const [
          ButtonSegment(value: false, label: Text('Month')),
          ButtonSegment(value: true, label: Text('Week')),
        ],
        selected: {_weekMode},
        onSelectionChanged: (v) => _setWeekMode(v.first),
      );

  List<Widget> _navButtons(DateTime today) => [
        IconButton(
          tooltip: tr(_weekMode ? 'Previous week' : 'Previous month'),
          icon: const Icon(Symbols.chevron_left),
          onPressed: () => _weekMode ? _goToWeek(-1) : _goToMonth(DateTime(_month.year, _month.month - 1)),
        ),
        TextButton(
          onPressed: () {
            setState(() => _selected = today);
            _goToMonth(today);
          },
          child: const Text('Today'),
        ),
        IconButton(
          tooltip: tr(_weekMode ? 'Next week' : 'Next month'),
          icon: const Icon(Symbols.chevron_right),
          onPressed: () => _weekMode ? _goToWeek(1) : _goToMonth(DateTime(_month.year, _month.month + 1)),
        ),
      ];

  Widget _buildCalendar() {
    final today = dayOf(DateTime.now());
    final days = monthGrid(_month, FirstWeekday.instance.weekday);
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.all(_narrow ? 8 : 24),
      child: Column(
        children: [
          if (_narrow) ...[
            Row(children: [
              Expanded(child: _calendarTitle()),
              _modeSwitch(),
            ]),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: _navButtons(today)),
          ] else
            Row(children: [
              Expanded(child: _calendarTitle()),
              _modeSwitch(),
              const SizedBox(width: 8),
              ..._navButtons(today),
            ]),
          const SizedBox(height: 8),
          if (_weekMode)
            Expanded(
              child: FadeOnChange(
                token: _weekStart,
                child: WeekView(
                weekStart: _weekStart,
                selected: _selected,
                today: today,
                events: _shownEvents,
                tasks: _tasks,
                onSelectDay: (day) => setState(() => _selected = day),
                onToggleTask: (task, done) => _run(() => _repo.setDone(task.id, done)),
                onEditTask: _edit,
                onOpenEvent: _eventDetails,
                style: _style,
                onStyleEvent: _styleEvent,
                onStyleTask: _styleTask,
                onStyleDay: _styleDay,
              )),
            )
          else ...[
            Row(children: [
              for (var i = 0; i < 7; i++)
                Expanded(child: Center(child: Text.verbatim(weekdayName((FirstWeekday.instance.weekday + i - 1) % 7 + 1), style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12)))),
            ]),
            const SizedBox(height: 4),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(border: BorderDirectional(top: BorderSide(color: scheme.outlineVariant), start: BorderSide(color: scheme.outlineVariant))),
                child: FadeOnChange(token: _month, child: Column(children: [
                for (var week = 0; week < 6; week++)
                  Expanded(
                    child: Row(children: [
                      for (var i = 0; i < 7; i++) Expanded(child: _dayCell(days[week * 7 + i], today, scheme)),
                    ]),
                  ),
              ])),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _dayCell(DateTime day, DateTime today, ColorScheme scheme) {
    final inMonth = day.month == _month.month;
    final isSelected = day == _selected;
    final isToday = day == today;
    final look = _style.dayStyle(day);
    const radius = 0.0; // (one ruled grid, not a field of boxes: the lines are between the days)

    // what to show in the cell: all-day events, timed events, then tasks
    final events = _shownEvents.where((e) => e.occursOn(day)).toList()
      ..sort((a, b) => a.allDay == b.allDay ? a.start.compareTo(b.start) : (a.allDay ? -1 : 1));
    final tasks = _on(day);
    final total = events.length + tasks.length;
    void select() {
      setState(() => _selected = day);
      if (!inMonth) _goToMonth(day);
    }

    return Padding(
      padding: EdgeInsets.zero,
      // (one thing to focus and tap per day: the whole date first, as the number alone says little, then what is planned)
      child: MergeSemantics(child: Semantics(
        label: MaterialLocalizations.of(context).formatFullDate(day),
        button: true,
        selected: isSelected,
        onTap: select,
        child: _stylable(
        () => _styleDay(day),
        InkWell(
          excludeFromSemantics: true,
          borderRadius: BorderRadius.circular(radius),
          onTap: select,
          child: AnimatedContainer(
            duration: Motion.of(context, Motion.fast),
            padding: EdgeInsets.all(_narrow ? 3 : 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              color: isSelected ? scheme.primaryContainer : look?.color?.withValues(alpha: 0.3),
              border: Border(right: BorderSide(color: scheme.outlineVariant), bottom: BorderSide(color: scheme.outlineVariant)),
            ),
            child: _narrow
                // too small for the chips: the day number and a dot for each thing planned
                ? ClipRect(
                    child: Stack(children: [
                      PositionedDirectional(
                        start: 0,
                        top: 0,
                        child: Text.verbatim('${day.day}',
                            style: TextStyle(fontSize: 13, height: 1, fontWeight: isToday ? FontWeight.w500 : null, color: inMonth ? null : scheme.onSurfaceVariant)),
                      ),
                      if (look?.emoji != null) PositionedDirectional(end: 0, top: 0, child: Text.verbatim(look!.emoji!, style: const TextStyle(fontSize: 10, height: 1))),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          for (var i = 0; i < total.clamp(0, 4); i++)
                            Container(
                              margin: const EdgeInsets.symmetric(horizontal: 1),
                              width: 5,
                              height: 5,
                              decoration: BoxDecoration(shape: BoxShape.circle, color: i < events.length ? scheme.tertiary : scheme.primary),
                            ),
                        ]),
                      ),
                    ]),
                  )
                : LayoutBuilder(builder: (context, box) {
              const header = 20.0, chipHeight = 19.0;
              final fit = ((box.maxHeight - header) / chipHeight).floor();
              // when not everything fits, the last slot says how many more there are
              final shown = total <= fit ? total : (fit - 1).clamp(0, total);
              final items = <Widget>[];
              for (var i = 0; i < shown; i++) {
                items.add(i < events.length ? _eventChip(events[i]) : _taskChip(tasks[i - events.length]));
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: header,
                    child: Row(children: [
                      // (today: the number in an ink disc, the one mark that is not a line)
                      Container(
                        constraints: const BoxConstraints(minWidth: 20),
                        height: 20,
                        alignment: Alignment.center,
                        decoration: isToday ? BoxDecoration(shape: BoxShape.circle, color: scheme.onSurface) : null,
                        child: Text.verbatim('${day.day}',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: isToday ? FontWeight.w500 : null,
                              color: isToday ? scheme.surface : (inMonth ? null : scheme.onSurfaceVariant),
                            )),
                      ),
                      const Spacer(),
                      if (look?.emoji != null) Text.verbatim(look!.emoji!, style: const TextStyle(fontSize: 14)),
                    ]),
                  ),
                  ...items,
                  if (shown < total)
                    Text(fit >= 1 ? tr('+{n} more', {'n': total - shown}) : '$total', style: TextStyle(fontSize: 10, color: Theme.of(context,).colorScheme.onSurfaceVariant)),
                ],
              );
            }),
          ),
        )),
      )),
    );
  }

  Widget _eventChip(DayEvent e) {
    final st = _style.resolveEvent(e);
    return _stylable(
      () => _styleEvent(e),
      Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Tooltip(
          message: '${e.title}\n${e.calendarName}',
          child: StyledBox(
            style: st,
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            child: Text.verbatim(st.label(e.title), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, height: 1.25)),
          ),
        ),
      ),
    );
  }

  Widget _taskChip(Task t) {
    final st = _style.resolveTask(t);
    return _stylable(
      () => _styleTask(t),
      Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: StyledBox(
          style: st,
          fillOpacity: t.done ? 0.12 : 0.28,
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          child: Row(children: [
            Icon(t.done ? Symbols.check_circle : Symbols.radio_button_unchecked, size: 10, color: st.color),
            const SizedBox(width: 3),
            Expanded(
              child: Text.verbatim(
                st.label(t.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.25,
                  decoration: t.done ? TextDecoration.lineThrough : null,
                  color: t.done ? Colors.grey : null,
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _buildTaskPanel() {
    final selected = _on(_selected);
    final dayEvents = _shownEvents.where((e) => e.occursOn(_selected)).toList();
    final overdue = _overdue.where((t) => t.dueDate != _selected).toList();
    final undated = _undated;

    return ListView(
      padding: EdgeInsets.all(_narrow ? 12 : 20),
      children: [
        Row(children: [
          if (_style.dayStyle(_selected)?.emoji != null) ...[
            Text.verbatim(_style.dayStyle(_selected)!.emoji!, style: const TextStyle(fontSize: 22)),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(_formatDay(_selected), style: Theme.of(context,).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w300)),
          ),
          IconButton(
            tooltip: tr('Decorate this day'),
            icon: const Icon(Symbols.auto_awesome),
            onPressed: () => _styleDay(_selected),
          ),
        ]),
        const SizedBox(height: 12),
        TextField(
          controller: _newTask,
          decoration: InputDecoration(
            hintText: tr('Add a task for this day'),
            prefixIcon: const Icon(Symbols.add_task),
            suffixIcon: IconButton(icon: const Icon(Symbols.send_rounded), tooltip: tr('Add'), onPressed: _add),
            border: UnderlineInputBorder(borderSide: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: Theme.of(context).colorScheme.onSurface)),
          ),
          onSubmitted: (_) => _add(),
        ),
        const SizedBox(height: 8),
        if (dayEvents.isNotEmpty) ...[
          _sectionTitle('Events'),
          for (final e in dayEvents) _eventTile(e),
          _sectionTitle('Tasks'),
        ],
        if (selected.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text('Nothing planned.', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
        for (final t in selected) _taskTile(t),
        if (overdue.isNotEmpty) ...[
          _sectionTitle('Overdue', color: Theme.of(context).colorScheme.error),
          for (final t in overdue) _taskTile(t, showDate: true),
        ],
        if (undated.isNotEmpty) ...[
          _sectionTitle('No due date'),
          for (final t in undated) _taskTile(t),
        ],
        if (_caldav?.isConnected == true && _caldav!.lastMessage != null) ...[
          const SizedBox(height: 24),
          Text(
            _caldav!.lastMessage!,
            style: TextStyle(
              fontSize: 12,
              color: _caldav!.lastSyncFailed ? Theme.of(context).colorScheme.error : Colors.grey[600],
            ),
          ),
        ],
      ],
    );
  }

  Widget _eventTile(DayEvent e) {
    final st = _style.resolveEvent(e);
    return _stylable(
      () => _styleEvent(e),
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: StyledBox(
          style: st,
          padding: EdgeInsets.zero,
          child: InkWell(
            key: ValueKey('event-${e.uid}'),
            borderRadius: BorderRadius.circular(st.radius),
            onTap: () => _eventDetails(e),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim(st.label(e.title), style: const TextStyle(fontWeight: FontWeight.w500)),
                Text.verbatim('${_eventTime(e)}  -  ${e.calendarName}${e.repeats ? '  -  ${tr('repeats')}' : ''}',
                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  String _eventTime(DayEvent e) {
    String two(int n) => n.toString().padLeft(2, '0');
    if (e.allDay) return tr('All day');
    final end = e.end;
    return '${two(e.start.hour)}:${two(e.start.minute)}${end == null ? '' : ' - ${two(end.hour)}:${two(end.minute)}'}';
  }

  Widget _detailRow(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(child: SelectableText(text)),
        ]),
      );

  /// Whether the event can be deleted from here: it is in a calendar this app may write to, it is not one of a series (deleting
  /// would take all of them: that is for the calendar app), and it is known where it is.
  bool _canDelete(DayEvent e) {
    if (e.repeats || !_writable.any((c) => c.key == e.calendarKey)) return false;
    if (e.calendarKey.startsWith('local:')) return widget.local != null && e.uid.isNotEmpty;
    return e.calendarKey.startsWith('phone:') ? widget.device != null && e.uid.isNotEmpty : _caldav != null && e.href.isNotEmpty;
  }

  /// What an event is (tapped in the list of the day), with a way to delete it.
  Future<void> _eventDetails(DayEvent e) async {
    if (e.calendarKey.startsWith(deadlineKeyPrefix)) return _deadlineDetails(e);
    final canDelete = _canDelete(e);
    final canEdit = _canEdit(e);
    var edit = false;
    final delete = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(e.title.isEmpty ? tr('Event') : e.title),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.verbatim(_eventTime(e)),
          const SizedBox(height: 4),
          Text.verbatim(e.calendarName, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          if (e.location?.isNotEmpty == true) _detailRow(Symbols.location_on, e.location!),
          if (e.url?.isNotEmpty == true) _detailRow(Symbols.link, e.url!),
          if (e.alarms?.isNotEmpty == true) _detailRow(Symbols.notifications, [for (final m in e.alarms!) alarmLabel(m)].join(', ')),
          if (e.attendees?.isNotEmpty == true) _detailRow(Symbols.group, e.attendees!.join(', ')),
          if (e.notes?.isNotEmpty == true) _detailRow(Symbols.notes, e.notes!),
          if (e.repeats) ...[
            const SizedBox(height: 12),
            Text('This event repeats. Changing it changes every event of the series; to delete it, use your calendar app.', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ],
        ]),
        actions: [
          if (e.calendarKey.startsWith(timetableKeyPrefix) && widget.app?.timetable != null)
            TextButton(
              key: const ValueKey('event-lecture-note'),
              onPressed: () {
                final app = widget.app!;
                final o = app.timetable!.occurrenceAt(e.calendarKey.substring(timetableKeyPrefix.length), e.uid, e.start);
                Navigator.pop(context, false);
                if (o != null) openLectureNote(app.repository, app.navigation, app.timetable!, o, templates: lectureTemplates(app));
              },
              child: const Text("Open today's lecture note"),
            ),
          if (canEdit)
            TextButton(
              key: const ValueKey('event-edit'),
              onPressed: () {
                edit = true;
                Navigator.pop(context, false);
              },
              child: const Text('Edit'),
            ),
          if (canDelete)
            TextButton(
              key: const ValueKey('event-delete'),
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete event'),
            ),
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Close')),
        ],
      ),
    );
    if (edit && mounted) return _editEvent(e);
    if (delete != true || !mounted) return;
    // (gone from the calendar for everyone who shares it, and nothing here can bring it back: asked once more)
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(tr('Delete "{title}"?', {'title': e.title})),
        content: Text.verbatim(tr('It is deleted from the calendar {calendar}, on every device that shows it.', {'calendar': e.calendarName})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('event-delete-sure'), onPressed: () => Navigator.pop(context, true), child: const Text('Delete event')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _deleteEvent(e);
      if (mounted) setState(() => _events = [for (final x in _events) if (!identical(x, e)) x]);
      _loadEvents(revalidate: true);
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('The event could not be deleted. Check the connection and try again.'))));
    }
  }

  Widget _sectionTitle(String text, {Color? color}) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 4),
        child: Text(text, style: TextStyle(fontWeight: FontWeight.w500, color: color)),
      );

  Widget _taskTile(Task t, {bool showDate = false}) {
    final st = _style.resolveTask(t);
    return _stylable(
      () => _styleTask(t),
      Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: StyledBox(
          style: st,
          fillOpacity: t.done ? 0.1 : 0.22,
          padding: EdgeInsets.zero,
          child: InkWell(
            borderRadius: BorderRadius.circular(st.radius),
            onTap: () => _edit(t),
            child: Row(children: [
              Checkbox.adaptive(
                value: t.done,
                activeColor: st.color,
                onChanged: (v) => _run(() => _repo.setDone(t.id, v ?? false)),
              ),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text.verbatim(
                    st.label(t.title),
                    style: t.done ? TextStyle(decoration: TextDecoration.lineThrough, color: Theme.of(context,).colorScheme.onSurfaceVariant) : null,
                  ),
                  if (showDate && t.dueDate != null)
                    Text.verbatim(_formatDay(t.dueDate!), style: TextStyle(fontSize: 12, color: Theme.of(context,).colorScheme.onSurfaceVariant)),
                ]),
              ),
              if (widget.reminders != null && !t.done)
                IconButton(
                  key: ValueKey('remind-task-${t.id}'),
                  icon: const Icon(Symbols.add_alert, size: 20),
                  tooltip: tr('Remind me'),
                  onPressed: () => showRemindDialog(context, widget.reminders!, kind: ReminderKind.task, refId: t.id, title: t.title),
                ),
              IconButton(
                icon: const Icon(Symbols.delete_outline, size: 20),
                tooltip: tr('Delete'),
                onPressed: () => deleteWithUndo(context, message: tr('To-do deleted'), remove: () => _run(() => _repo.trashTask(t.id)), restore: () => _run(() => _repo.restoreTask(t.id))),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
