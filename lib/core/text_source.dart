/// Where text that is not the person's own writing came from. Text with none of these was written here.
enum TextSource {
  /// A file that was brought in: a PDF, a note file, an import from another app, a transcript, something shared to this app.
  imported,

  /// Others can write in it, or did: a share, a live session, a calendar event.
  shared,

  /// Saved from a web page.
  web,

  /// Nothing says where it is from: an extension's answer, another program's writing, or it could not be looked up.
  unknown,
}
