import 'package:notation_content/ui_types.dart' show Color, Rect;

import 'canvas_models.dart' show newElementId;

/// A word of a PDF page, with its rectangle in page units and where it is in the page text.
class PdfTextWord {
  final double xMin;
  final double yMin;
  final double xMax;
  final double yMax;
  final String text;
  final int startIndex;
  final int endIndex;

  PdfTextWord({
    required this.xMin,
    required this.yMin,
    required this.xMax,
    required this.yMax,
    required this.text,
    required this.startIndex,
    required this.endIndex,
  });
}

/// A line of text of a PDF page (made of words), used to select and highlight text.
class PdfTextLine {
  final double xMin;
  final double yMin;
  final double xMax;
  final double yMax;
  final String text;
  final List<PdfTextWord> words;

  PdfTextLine({
    required this.xMin,
    required this.yMin,
    required this.xMax,
    required this.yMax,
    required this.text,
    required this.words,
  });
}

/// The words of a PDF page, in lines, in PDF points from the top left. Read apart from the picture ([PdfPageData]): the picture shows
/// as soon as it is there, and the words, which only selecting, highlighting and finding need, follow.
class PdfPageWords {
  final double pageWidth;
  final double pageHeight;
  final List<PdfTextLine> lines;

  const PdfPageWords({required this.pageWidth, required this.pageHeight, required this.lines});
}

/// The colours text can be highlighted in, by name.
const highlightColors = <(String, Color)>[
  ('Yellow', Color(0x66FFFF00)),
  ('Green', Color(0x6669F0AE)),
  ('Pink', Color(0x66FF80AB)),
  ('Orange', Color(0x66FFAB40)),
  ('Blue', Color(0x6640C4FF)),
];

/// A marked piece of a PDF page (or of a written page).
class PdfHighlight {
  /// Names the mark across devices and saves.
  final String id;
  final Rect rect;
  final Color color;

  /// The id of the text box with the comment, when this marks the text a comment is about
  /// (it is exported as a comment of the PDF, with that text).
  final String? commentBox;

  /// Who made the mark; null if not known.
  final String? author;

  PdfHighlight({String? id, required this.rect, required this.color, this.commentBox, this.author}) : id = id ?? newElementId();
}
