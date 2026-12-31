import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;

import '../../automations/automation.dart' show AutomationEvent;
import '../../capture/capture_service.dart';
import '../../data/bookmark_repository.dart';
import '../../data/tag_repository.dart';
import '../../events/event_bus.dart';
import '../../events/event_sources.dart';
import '../../export/note_export_service.dart';
import '../../features/feature.dart';
import '../../ink/ink_recognizer.dart' show HandwritingStatus;
import '../../data/note_repository.dart';
import '../../data/note_file_service.dart';
import '../../citations/citation_service.dart';
import '../../style/stylus_settings.dart';
import '../../ink/handwriting_service.dart';
import '../../ai/ai_switch.dart';

/// What is done with the notes as a library: tags, bookmarks, capturing and exporting.
class LibraryModule {
  final TagRepository tags;
  final CaptureService capture;
  final NoteExportService exporter;
  final BookmarkRepository bookmarks;

  LibraryModule._(this.tags, this.capture, this.exporter, this.bookmarks);

  factory LibraryModule({required Database db, required NoteRepository repository, required NoteFileService noteFiles, required EventBus events, required CitationService citations, required StylusSettings stylus, required HandwritingService handwriting, required AiSwitch aiSwitch, required FeatureSettings features}) {
    final tags = TagRepository(db);
    final capture = CaptureService(
      repository: repository,
      supportDirectory: noteFiles.supportDirectory,
      onCaptured: (c) async {
        final info = await repository.noteInfo(c.noteId);
        await events.emit(AppEvent(AutomationEvent.captureReceived.name,
            noteId: c.noteId, title: c.title, folderId: info?.folderId, data: eventVars({'kind': c.kind, 'url': c.url, 'site': c.site})));
      },
    );
    // exports a note from what is stored (a closed note, a lot of notes, an automation, an agent); the shell gives it a place to draw on
    final exporter = NoteExportService(
      repository,
      citations: citations,
      stylus: stylus,
      readInk: (strokes) => aiSwitch.enabled ? handwriting.recognize(strokes) : throw StateError('The AI features are turned off.'),
      inkReady: () => aiSwitch.enabled && features.on(Feature.handwriting) && handwriting.status == HandwritingStatus.installed,
    );
    final bookmarks = BookmarkRepository(db);
    return LibraryModule._(tags, capture, exporter, bookmarks);
  }
}
