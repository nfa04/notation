import 'image_preset.dart';

// What a service may ask of an editor that has a note open. The editor implements these (the services do not depend on the screens).

/// The open note, as far as an automation can use it.
abstract class NoteEditorHandle {
  /// Completes once the note is loaded and shown.
  Future<void> get ready;

  /// Writes what is changed in the note to the database now.
  Future<void> saveNow();

  String get noteTitle;

  /// Writes the note as a PDF to [path]; null if it worked, else why not.
  Future<String?> exportPdfTo(String path);

  /// The lines of text of the imported PDF (empty for a note without one).
  Future<List<String>> pdfTextLines();
}

/// An editor that was kept out of sight and is shown again: it takes what came to the note meanwhile (from the cloud, from another
/// device) unless the person changed it here.
abstract class StoreRefreshable {
  Future<void> refreshFromStore();
}

/// An editor that may have something to offer when its note is left: cards for what was written in a lecture.
abstract class CardOfferOnLeave {
  /// The sentence to say once the note was left ("4 definitions look worth a card"), or null. It is null at once, with nothing read, for
  /// a note that could offer nothing; leaving the note never waits for it.
  Future<String?>? cardOfferOnLeave();
}

/// An editor that can be given a title from outside (the note it shows has no title yet). A note that is open must be named through its
/// editor, which writes its own title back when it saves.
abstract class TitleSetter {
  void setNoteTitle(String title);
}

/// An editor that can make pictures of its pages and save them where it is told.
abstract class ImageExporter {
  /// Saves a PNG of each page into [dir] in the size of [preset]; says what it did.
  Future<String> exportImagesInto(String dir, ImagePreset preset);
}

/// An editor that can write its PDF without being kept open for all of it.
abstract class PdfExportStarter {
  /// Starts writing the note as a PDF to [path]: what needs the open editor (laying out the pages) is done when this completes; the
  /// future it gives completes when the file is written (null if it worked, else why not). Reading the handwriting under the ink,
  /// which takes long, lies in between: the note can be left or closed meanwhile.
  Future<Future<String?>> startPdfExport(String path);
}

/// An editor that can read the writing on its pages ahead of time (see `InkPrefetcher`).
abstract class InkPreparer {
  /// Starts reading the strokes that lie close together as text ([text]) and as formulas ([math]) in the
  /// background while the note is worked on. Says what it will do, or why it cannot.
  Future<String> prepareInk({required bool text, required bool math});
}

/// An editor that can report all file paths currently referenced by its open state or undo/redo history,
/// so garbage collection never removes them while the note is open.
abstract class ActiveFileReporter {
  /// Returns file paths held by the editor's active note, PDF edit/page-shape undo stacks, and image undo history.
  Set<String> activeFilePaths();
}
