import 'dart:async';

import 'package:notation_content/models/authorship.dart';
import '../../ai/text_provider.dart' show ProviderState;
import '../../automations/automation_service.dart';
import '../../automations/note_sorter.dart';
import '../../cloudsync/cloud_sync_service.dart';
import '../../data/card_repository.dart';
import '../../events/event_bus.dart';
import '../../events/event_sources.dart';
import '../../ink/ink_recognizer.dart' show HandwritingStatus;
import '../../reminders/reminder_service.dart';
import '../../sync/caldav_remote.dart' show DayEvent;
import '../../sync/caldav_service.dart';
import '../../templates/templates.dart';
import '../../export/note_export_service.dart';
import '../../data/note_repository.dart';
import '../../data/task_repository.dart';
import '../../data/settings_repository.dart';
import '../../data/note_file_service.dart';
import '../../llm/embedding_service.dart';
import '../../ai/ai_switch.dart';
import '../../llm/llm_service.dart';
import '../../ink/handwriting_service.dart';
import '../../extensions/extension_service.dart';
import '../../ai/ai_service.dart';
import '../../data/tag_repository.dart';
import '../../citations/citation_service.dart';
import '../../sync/device_calendar_service.dart';
import '../../sync/ics_service.dart';

/// The automations: the rules, and what their actions work with.
class AutomationModule {
  final AutomationService automations;

  AutomationModule._(this.automations);

  factory AutomationModule({required NoteExportService exporter, required NoteRepository repository, required TaskRepository tasks, required SettingsRepository settings, required NoteFileService noteFiles, required EmbeddingService embeddings, required AiSwitch aiSwitch, required LlmService llm, required HandwritingService handwriting, required ExtensionService extensions, required AiService ai, required CardRepository cards, required TagRepository tags, required CitationService citations, required ReminderService reminders, required Authorship authorship, required CalDavService caldav, required DeviceCalendarService device, required IcsCalendarService ics, required List<CloudProvider> Function() cloudAccounts, required EventBus events}) {
    final automations = AutomationService(
      exporter: exporter,
      repository,
      tasks,
      settings: settings,
      noteFiles: noteFiles,
      sorter: NoteSorter(repository, embeddings, ready: () => aiSwitch.enabled && embeddings.installed),
      smartTitle: (text) => aiSwitch.enabled ? llm.shortTitle(text) : Future.value(null),
      readInk: (strokes) => aiSwitch.enabled ? handwriting.recognize(strokes) : throw StateError('The AI features are turned off.'),
      inkReady: () => aiSwitch.enabled && handwriting.status == HandwritingStatus.installed,
      extensions: extensions,
      ai: ai,
      cards: cards,
      tags: tags,
      citations: citations,
      templates: TemplateService(repository, noteFiles),
      reminders: reminders,
      authorship: authorship,
      aiReady: () => aiSwitch.enabled && ai.provider?.state == ProviderState.ready,
      // (a calendar that cannot be read is left out)
      upcomingEvents: (from, to) async {
        final lists = await Future.wait([
          if (caldav.isConnected) caldav.events(from, to).catchError((Object _) => <DayEvent>[]),
          device.events(from, to).catchError((Object _) => <DayEvent>[]),
          ics.events(from, to).catchError((Object _) => <DayEvent>[]),
        ]);
        return [for (final l in lists) for (final e in l) UpcomingEvent(e.title, e.start, allDay: e.allDay, end: e.end, uid: e.uid.isEmpty ? null : e.uid)];
      },
      cloudAccounts: cloudAccounts,
      bus: events,
    );
    return AutomationModule._(automations);
  }
}
