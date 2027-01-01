import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;
import 'dart:async';

import '../../ai/student_context.dart';
import '../../data/card_repository.dart';
import '../../data/locked_outgoing.dart';
import '../../data/reminder_repository.dart';
import '../../reminders/local_notification_sink.dart';
import '../../reminders/reminder_service.dart';
import '../../review/ai_role.dart';
import '../../review/course.dart';
import '../../review/focus.dart';
import '../../review/mastery_repository.dart';
import '../../review/mastery_service.dart';
import '../../review/mock_paper.dart';
import '../../review/study_calendar.dart';
import '../../review/study_material_reader.dart';
import '../../review/study_planner.dart';
import '../../review/timetable.dart';
import '../../review/weekly_review.dart' show ReviewEvent;
import '../../review/weekly_review_service.dart';
import '../../screens/focus_widgets.dart';
import '../../sync/caldav_remote.dart' show DayEvent;
import '../../sync/local_events.dart';
import '../../sync/task_calendar_mirror.dart';
import '../../data/settings_repository.dart';
import '../../data/note_repository.dart';
import '../../data/task_repository.dart';
import '../../lock/note_lock_service.dart';
import '../../navigation/navigation_requests.dart';
import '../../sync/caldav_service.dart';
import '../../sync/device_calendar_service.dart';
import '../../sync/ics_service.dart';
import '../../data/event_repository.dart';
import '../../ai/ai_service.dart';
import '../../ai/ai_switch.dart';

/// Learning and what hangs on it: cards, courses, plans and their calendar, reminders, what is known, and the weekly review.
class StudyModule {
  final CardRepository cards;
  final MasteryRepository mastery;
  final CourseRepository courses;
  final AiRoleRepository aiRoles;
  final FocusService focus;
  final TimetableRepository timetable;
  final StudyPlanner planner;
  final TaskCalendarMirror mirror;
  final ReminderService reminders;
  final MasteryService masteryService;
  final StudentContextSource studentContext;
  final PaperReader papers;
  final WeeklyReviewService review;

  StudyModule._(this.cards, this.mastery, this.courses, this.aiRoles, this.focus, this.timetable, this.planner, this.mirror, this.reminders, this.masteryService, this.studentContext, this.papers, this.review);

  factory StudyModule({required Database db, required SettingsRepository settings, required NoteRepository repository, required TaskRepository tasks, required NoteLockService locks, required NavigationRequests navigation, required CalDavService caldav, required DeviceCalendarService device, required IcsCalendarService ics, required EventRepository eventRepository, required AiService ai, required AiSwitch aiSwitch}) {
    final cards = CardRepository(db, settings: settings);
    final mastery = MasteryRepository(db);
    final courses = CourseRepository(settings);
    final aiRoles = AiRoleRepository(settings)..load();
    final focus = FocusService(settings);
    final timetable = TimetableRepository(settings, folderNames: () async => {for (final f in await repository.listFolders()) f.id: f.name});
    final planner = StudyPlanner(
      settings,
      cards,
      tasks,
      calendar: AppStudyCalendar(caldav: caldav, device: device, ics: ics),
      readNote: (id) => readNoteShape(db, id, texts: repository.text),
      lockedNotes: () => LockedOutgoing.lockedNotes(db),
      noteRepository: repository,
      focusMinutes: focus.log.minutesForSession, // (the minutes of the focus timer count as time spent in a session)
    );
    locks.addListener(() => unawaited(planner.hideLocked()));
    // (before the mirror's first run, which is after the planner is loaded: the to-dos of study sessions are kept off its calendar)
    final mirror = TaskCalendarMirror(settings, tasks, caldav: caldav, device: device, keepOff: planner.ownsTask);
    final reminders = ReminderService(
      reminders: ReminderRepository(db),
      tasks: tasks,
      sink: LocalNotificationSink(),
      read: settings.get,
      write: settings.set,
      studyStart: planner.startOfTask, // (a session's to-do is announced at the session's start)
      eventAlarms: (from, to) async => [...await localEventAlarms(eventRepository, from, to), ...timetable.alarms(from, to)],
    );
    eventRepository.changes.listen((_) => unawaited(reminders.reconcile())); // (an event with alarms was made, moved or deleted)
    focus.announce = (end) => announceFocusPhase(end, reminders, navigation);
    timetable.addListener(() => unawaited(reminders.reconcile())); // (a course asked for reminders before its slots)
    planner.addListener(() => unawaited(reminders.reconcile())); // (the plans' sessions change after their to-dos are made)
    final masteryService = MasteryService(cards: cards, log: mastery);
    final studentContext = StudentContextSource(notes: repository, mastery: masteryService, cards: cards, planner: planner);
    final papers = PaperReader(db);
    final review = WeeklyReviewService(
      repository: repository,
      tasks: tasks,
      cards: cards,
      ai: ai,
      aiEnabled: () => aiSwitch.enabled,
      // the week ahead from every calendar there is; one that cannot be read is left out
      events: (from, to) async {
        final lists = await Future.wait([
          if (caldav.isConnected) caldav.events(from, to).catchError((Object _) => <DayEvent>[]),
          device.events(from, to).catchError((Object _) => <DayEvent>[]),
          ics.events(from, to).catchError((Object _) => <DayEvent>[]),
        ]);
        return [for (final l in lists) for (final e in l) ReviewEvent(e.title, e.start, allDay: e.allDay)]..sort((a, b) => a.start.compareTo(b.start));
      },
    );
    return StudyModule._(cards, mastery, courses, aiRoles, focus, timetable, planner, mirror, reminders, masteryService, studentContext, papers, review);
  }
}
