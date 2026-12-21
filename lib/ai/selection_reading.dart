import 'dart:ui' show Rect;

/// What a selection is, so that the same actions can be offered on all of them.
enum SelectionKind {
  /// Lassoed handwriting.
  ink,

  /// Text selected in the written document.
  documentText,

  /// Text in (or the whole of) a text box.
  textBox,

  /// Text selected in a PDF's text layer.
  pdfText,

  /// A line of a transcript (not there yet).
  transcriptLine,

  /// Words of an answer of the assistant.
  answer,
}

/// What a selection says, and where it is: the one thing the shared actions (Ask about this, Explain, Make cards, Link to, Copy) work
/// on, whatever was selected.
class SelectionReading {
  final SelectionKind kind;

  /// What the selection says, as text.
  final String text;

  /// The formula, when handwriting that is one was read as one.
  final String? latex;

  /// Where it is: the note, the page (from 0) and the area on the page; or the id of the block of the written document.
  final String? noteId;
  final int? page;
  final Rect? bounds;
  final String? blockId;

  /// The strokes, for ink.
  final List<String> strokeIds;

  const SelectionReading({
    required this.kind,
    required this.text,
    this.latex,
    this.noteId,
    this.page,
    this.bounds,
    this.blockId,
    this.strokeIds = const [],
  });

  /// What is passed on to a reader (a person, the AI): the text, or the formula when that is all there is.
  String get quote {
    final t = text.trim();
    if (t.isNotEmpty) return t;
    final l = latex?.trim() ?? '';
    return l;
  }

  bool get isEmpty => quote.isEmpty;

  /// What Copy puts on the clipboard: the formula for a formula, else the text.
  String get copyable => (latex?.trim().isNotEmpty ?? false) ? latex!.trim() : text.trim();

  /// Whether [copyable] is LaTeX.
  bool get copiesLatex => latex?.trim().isNotEmpty ?? false;

  /// How the AI is told about this selection when a question is asked about it.
  String get asContext {
    final q = quote;
    final where = page == null ? '' : ' (page ${page! + 1})';
    return 'The reader has selected this passage$where and asks about it:\n"""\n$q\n"""';
  }
}
