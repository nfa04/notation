import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;

import '../../data/event_repository.dart';
import '../../sync/caldav_service.dart';
import '../../sync/device_calendar_service.dart';
import '../../sync/ics_service.dart';
import '../../data/settings_repository.dart';
import '../../data/task_repository.dart';

/// The calendars the app reads and writes, and its own events.
class CalendarModule {
  final CalDavService caldav;
  final DeviceCalendarService device;
  final IcsCalendarService ics;
  final EventRepository eventRepository;

  CalendarModule._(this.caldav, this.device, this.ics, this.eventRepository);

  factory CalendarModule({required Database db, required SettingsRepository settings, required TaskRepository tasks}) {
    final caldav = CalDavService(settings, tasks);
    final device = DeviceCalendarService.forPlatform(settings);
    final ics = IcsCalendarService(db);
    final eventRepository = EventRepository(db);
    return CalendarModule._(caldav, device, ics, eventRepository);
  }
}
