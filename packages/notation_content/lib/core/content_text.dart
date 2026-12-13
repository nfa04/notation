/// The words the note content code (reading and writing note files, the session, the title a note shows) says to the person, such as
/// "Untitled" or "The strokes of the file are cut off".
///
/// That code does not know about languages: it asks [contentTr], which only fills in `{name}` places. The app puts its own translation
/// in here at start (`contentTranslator = tr`, see `AppLanguage`), so the words are translated as everywhere else. A program that has
/// no languages (a server) gets the English text. The German-coverage test looks at the literals given to [contentTr] like those given
/// to `tr`.
String Function(String text, [Map<String, Object?>? values]) contentTranslator = _plain;

/// [text] in the language the app was given (English without one). `{name}` places in the text are filled from [values].
String contentTr(String text, [Map<String, Object?>? values]) => contentTranslator(text, values);

String _plain(String text, [Map<String, Object?>? values]) {
  var out = text;
  if (values != null) {
    for (final e in values.entries) {
      out = out.replaceAll('{${e.key}}', '${e.value}');
    }
  }
  return out;
}

/// Where the session code writes what it would only log (a message that could not be handled, a link that was given up). The app puts
/// `debugPrint` in here at start, next to [contentTranslator]; a program without the app (a server) prints the lines.
void Function(String line) contentLog = _print;

// ignore: avoid_print
void _print(String line) => print(line);
