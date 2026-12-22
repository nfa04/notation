import 'package:notation_content/ui_types.dart' show Color;

/// The formatting a piece of text can have. Those from [font] on carry a [TextSpanAttribute.value].
///
/// [origin] is no look: it says that the assistant made the text, and its value names the record of what it was made from. A version
/// of the app that does not know it leaves it out and keeps the text.
enum AttributeType { bold, italic, underline, font, size, color, highlight, superscript, subscript, origin }

/// The fonts text can be set in: the name that is shown and saved, and the family it is drawn with (bundled, so that it looks
/// the same everywhere).
const documentFonts = {'Sans': 'LiberationSans', 'Serif': 'LiberationSerif', 'Mono': 'LiberationMono', 'DejaVu Sans': 'DejaVuSans'};

/// The size the text of a document has when none is picked, in points.
const documentPointSize = 12.0;

/// Formatting of the characters from [start] to [end] (exclusive). [value] is what a font, size or colour is: the name of a
/// [documentFonts] font, a size in points (`14`), a colour as `#RRGGBB`.
class TextSpanAttribute {
  final int start;
  final int end;
  final AttributeType type;
  final String? value;

  TextSpanAttribute({required this.start, required this.end, required this.type, this.value});

  TextSpanAttribute moved(int start, int end) => TextSpanAttribute(start: start, end: end, type: type, value: value);

  TextSpanAttribute copy() => moved(start, end);

  /// The colour as ARGB, for a [AttributeType.color] or [AttributeType.highlight] (null: none, or the usual yellow).
  int? get colorValue {
    final v = value;
    if (v == null || !v.startsWith('#') || v.length != 7) return null;
    final rgb = int.tryParse(v.substring(1), radix: 16);
    return rgb == null ? null : 0xFF000000 | rgb;
  }

  /// The size as a factor of the usual one, for a [AttributeType.size].
  double? get sizeValue {
    final pt = double.tryParse(value ?? '');
    return pt == null || pt <= 0 ? null : (pt / documentPointSize).clamp(0.25, 8.0);
  }

  int get fingerprint => Object.hash(start, end, type, value);

  static String hexOf(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

/// What a text box's text and formatting are read from and written to once an editor has taken them over (see `TextBoxWidgetModel`):
/// the box keeps plain data until something that edits it is attached.
abstract interface class TextBoxTextBinding {
  String get text;
  set text(String value);

  /// The formatting of [text]; changed in place.
  List<TextSpanAttribute> get attributes;

  /// The selection as `[base, extent]` (offsets in [text]); empty when there is none.
  List<int> get selectionRange;
  set selectionRange(List<int> value);

  /// Sets [text] and the selection ([selection] is `[base, extent]`, clamped to the text; anything else: none) in one go, as an edit
  /// the editor sees (and moves the formatting along with, as [attributes] are then set by the caller).
  void putText(String text, List<int> selection);
}
