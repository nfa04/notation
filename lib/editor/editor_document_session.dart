import 'package:flutter/foundation.dart' show debugPrint, mapEquals;

import 'package:notation_content/collab/note_delta.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';

/// Outcome of persisting an editor snapshot with optimistic concurrency control.
enum EditorSaveStatus {
  /// The snapshot was written and [EditorDocumentSession.dbStamp] updated.
  committed,

  /// The note no longer exists in the repository (deleted externally).
  deleted,

  /// A concurrent write arrived while resolving a conflict; retry later.
  secondConflict,
}

/// Result returned by [EditorDocumentSession.saveWithConflictResolution].
class EditorSaveResult {
  final EditorSaveStatus status;

  /// True when the remote version differed from [note] and was saved as a conflict copy.
  final bool madeCopy;

  const EditorSaveResult(this.status, {this.madeCopy = false});
}

/// Tracks a note editor's last-seen database timestamp and handles TOCTOU-safe
/// saves with conflict-copy creation when another writer edits the note concurrently.
class EditorDocumentSession {
  final NoteRepository repository;
  final String noteId;

  /// When the database's copy was last edited, as far as this editor knows (loaded or written).
  DateTime? dbStamp;

  EditorDocumentSession({
    required this.repository,
    required this.noteId,
    this.dbStamp,
  });

  /// Whether [latestEdited] is strictly newer than the editor's [dbStamp].
  bool hasExternalUpdate(DateTime? latestEdited) =>
      latestEdited != null && dbStamp != null && latestEdited.isAfter(dbStamp!);

  /// Refreshes [dbStamp] from the database after an internal auxiliary write
  /// (theme image, kept AI output, handwriting correction, lock metadata).
  Future<void> refreshDbStamp({bool Function()? isAlive}) async {
    try {
      final t = await repository.noteTimes(noteId);
      if ((isAlive?.call() ?? true) && t != null) {
        dbStamp = t.edited;
      }
    } catch (e) {
      debugPrint('refreshing note timestamp failed: $e');
    }
  }

  /// Writes [note] using [dbStamp] as an optimistic concurrency guard.
  ///
  /// When a conflict occurs, reads `remoteTimes` *before* `loadNote` so any write
  /// between the two queries is caught by the retry's `expectedUpdatedAt` guard,
  /// preserves the remote copy when its content digests differ, and retries once.
  Future<EditorSaveResult> saveWithConflictResolution({
    required NoteData note,
    required String Function(String remoteTitle) conflictCopyTitle,
  }) async {
    var conflicted = false;
    final expected = dbStamp?.millisecondsSinceEpoch;
    final prevSavedMs = repository.lastSavedUpdatedAt(noteId);
    await repository.saveNote(
      note,
      expectedUpdatedAt: expected,
      onConflict: () => conflicted = true,
    );
    if (!conflicted) {
      final savedMs = repository.lastSavedUpdatedAt(noteId);
      if (savedMs != null && savedMs != prevSavedMs) {
        dbStamp = DateTime.fromMillisecondsSinceEpoch(savedMs);
        return const EditorSaveResult(EditorSaveStatus.committed);
      }
      // Either saved within the same millisecond, skipped because the note
      // row was deleted externally, or a test override omitted lastSavedUpdatedAt.
      try {
        final t = await repository.noteTimes(noteId);
        if (t == null) {
          return const EditorSaveResult(EditorSaveStatus.deleted);
        }
        dbStamp = t.edited;
      } catch (e) {
        debugPrint('reading note timestamp after save failed: $e');
      }
      return const EditorSaveResult(EditorSaveStatus.committed);
    }
    return _resolveConflict(note: note, conflictCopyTitle: conflictCopyTitle);
  }

  Future<EditorSaveResult> _resolveConflict({
    required NoteData note,
    required String Function(String remoteTitle) conflictCopyTitle,
  }) async {
    // Read remoteTimes before loadNote so any write occurring between the two
    // queries is caught by the retry's expectedUpdatedAt guard.
    final remoteTimes = await repository.noteTimes(noteId);
    final remote = await repository.loadNote(noteId);
    if (remote == null) {
      return const EditorSaveResult(EditorSaveStatus.deleted);
    }

    var madeCopy = false;
    try {
      final differs = !mapEquals(NoteDelta.digests(remote), NoteDelta.digests(note));
      if (differs) {
        final folderId = (await repository.noteInfo(noteId))?.folderId;
        final copyTitle = conflictCopyTitle(remote.title);
        final copyId = await repository.createNote(title: copyTitle, folderId: folderId);
        final copy = NoteData(
          id: copyId,
          title: copyTitle,
          background: remote.background,
          layers: remote.layers,
          pageFormat: remote.pageFormat,
          landscape: remote.landscape,
          themeImage: remote.themeImage,
          marginLeft: remote.marginLeft,
          marginRight: remote.marginRight,
          marginTop: remote.marginTop,
          marginBottom: remote.marginBottom,
          documentText: remote.documentText,
          documentSpans: remote.documentSpans,
          pdfName: remote.pdfName,
          pdfPath: remote.pdfPath,
          pdfSha256: remote.pdfSha256,
          pdfPageCount: remote.pdfPageCount,
          pdfs: remote.pdfs,
          nativePages: remote.nativePages,
          documentPage: remote.documentPage,
          formValues: remote.formValues,
          inkLooks: remote.inkLooks,
          strokes: remote.strokes,
          textBoxes: remote.textBoxes,
          highlights: remote.highlights,
          images: remote.images,
        );
        await repository.saveNote(copy);
        if (remote.themeImage != null) {
          await repository.setNoteThemeImage(copyId, remote.themeImage);
        }
        madeCopy = true;
      }
    } finally {
      for (final boxes in remote.textBoxes.values) {
        for (final b in boxes) {
          b.dispose();
        }
      }
    }

    var secondConflict = false;
    final prevSavedMs = repository.lastSavedUpdatedAt(noteId);
    await repository.saveNote(
      note,
      expectedUpdatedAt: remoteTimes?.edited.millisecondsSinceEpoch,
      onConflict: () => secondConflict = true,
    );
    if (secondConflict) {
      dbStamp = (await repository.noteTimes(noteId))?.edited;
      return const EditorSaveResult(EditorSaveStatus.secondConflict);
    }

    final savedMs = repository.lastSavedUpdatedAt(noteId);
    if (savedMs != null && savedMs != prevSavedMs) {
      dbStamp = DateTime.fromMillisecondsSinceEpoch(savedMs);
    } else {
      try {
        final t = await repository.noteTimes(noteId);
        if (t == null) {
          return const EditorSaveResult(EditorSaveStatus.deleted);
        }
        dbStamp = t.edited;
      } catch (e) {
        debugPrint('reading note timestamp after conflict save failed: $e');
      }
    }
    return EditorSaveResult(EditorSaveStatus.committed, madeCopy: madeCopy);
  }
}
