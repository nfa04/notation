import '../../ai/ai_texts.dart';
import '../../data/app_secure_storage.dart';
import '../../data/bookmark_repository.dart';
import '../../data/card_repository.dart';
import '../../data/tag_repository.dart';
import '../../export/note_export_service.dart';
import '../../mcp/mcp_notes.dart';
import '../../mcp/mcp_service.dart';
import '../../mcp/mcp_support.dart';
import 'package:notation_content/models/authorship.dart';
import '../../reminders/reminder_service.dart';
import '../../sync/caldav_service.dart';
import '../../sync/calendar_access.dart';
import '../../sync/device_calendar_service.dart';
import '../../sync/ics_service.dart';
import '../../data/note_repository.dart';
import '../../data/task_repository.dart';
import '../../history/note_history.dart';
import '../../navigation/navigation_requests.dart';
import '../../data/settings_repository.dart';

/// The door for an AI agent beside the app (the MCP server), on a computer; on a phone and on the web there is none.
class AgentModule {
  final McpService? mcp;

  AgentModule._(this.mcp);

  factory AgentModule({required NoteRepository repository, required TaskRepository tasks, required TagRepository tags, required NoteHistory history, required NavigationRequests navigation, required NoteExportService exporter, required SettingsRepository settings, required CardRepository cards, required BookmarkRepository bookmarks, required CalDavService caldav, required DeviceCalendarService device, required IcsCalendarService ics, required ReminderService reminders, required Authorship authorship}) {
    // an AI agent beside the app can work with the notes, on a computer; the phones' builds leave all of it out
    final mcpNotes = !mcpSupported
        ? null
        : McpNotes(
            repository: repository,
            tasks: tasks,
            tags: tags,
            history: history,
            editorOf: navigation.editorOf, // (the window says which editor has a note open)
            exporter: exporter,
            exportFolder: () => settings.get(mcpExportFolderSetting),
            cards: cards,
            bookmarks: bookmarks,
            calendar: CalendarAccess.of(caldav: caldav, device: device, ics: ics),
            reminders: reminders,
            authorship: authorship,
          );
    if (mcpNotes != null) listMcpTools(mcpNotes.tools);
    final mcp = mcpNotes == null
        ? null
        : McpService(
            notes: mcpNotes,
            read: settings.get,
            write: settings.set,
            secret: const KeystoreSecretStore(appSecureStorage, 'mcp_token'),
          );
    return AgentModule._(mcp);
  }
}
