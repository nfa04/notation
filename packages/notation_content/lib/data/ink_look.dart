import 'dart:convert';
import 'package:notation_content/ui_types.dart';

import 'package:crypto/crypto.dart';

/// How a piece of handwriting is shown ("Show as text"): the ink is kept but not drawn, and what it says is typeset where it lies.
///
/// A look is named by the ids of the strokes it covers ([id]), which are the same on every device and in every run. It does not change the
/// strokes. Whether it may be shown is worked out from them each time (see `evaluateInkLooks` in the app): the text is shown only while
/// the strokes are the ones it was made of, so it can never stand for writing that has changed, and taking the change back brings it back.
///
/// Two devices that chose differently: the one whose choice was made later ([at]) wins. "Show ink" is such a choice too, so a look that was
/// switched off is kept, with [shown] false.
class InkLook {
  /// The ids of the strokes it covers, sorted.
  final List<String> ids;

  /// What those strokes were when the look was made or last confirmed: the key of their writing (`InkCluster.keyOf` in the app: stable
  /// from run to run, and the same wherever the writing lies). Another one now means the writing changed.
  final String print;

  /// The reading that is typeset; formulas are LaTeX between dollar signs.
  final String text;

  /// Whether it is shown as text (false: the person switched it back to ink).
  final bool shown;

  /// The person typed [text] themselves for a selection that is not a block of writing, so that the correction could not be kept with the
  /// block's reading: the search, the assistant and the text export take it from here.
  final bool edited;

  /// When the person chose this, in milliseconds since the epoch.
  final int at;

  /// The other strokes that lay close by when it was made (or was last moved): writing that was there already is not writing added to it.
  final Set<String> beside;

  /// The top left corner of the strokes when [beside] was taken: another one now means they were moved, and what is beside them is other.
  final double x, y;

  InkLook({required Iterable<String> ids, required this.print, required this.text, this.shown = true, this.edited = false, required this.at, Iterable<String> beside = const [], this.x = 0, this.y = 0})
      : ids = List.unmodifiable(ids.toList()..sort()),
        beside = Set.unmodifiable(beside.toSet());

  /// Names the look: made of the ids of its strokes, short enough to name an element of a live session.
  late final String id = idOf(ids);

  static String idOf(Iterable<String> ids) => sha1.convert(utf8.encode((ids.toList()..sort()).join(','))).toString().substring(0, 24);

  InkLook copyWith({String? print, String? text, bool? shown, bool? edited, int? at, Iterable<String>? beside, double? x, double? y}) => InkLook(
      ids: ids, print: print ?? this.print, text: text ?? this.text, shown: shown ?? this.shown, edited: edited ?? this.edited, at: at ?? this.at, beside: beside ?? this.beside, x: x ?? this.x, y: y ?? this.y);

  Map<String, Object?> toJson() => {
        'ids': ids,
        'print': print,
        'text': text,
        if (!shown) 'ink': true,
        if (edited) 'edited': true,
        'at': at,
        if (beside.isNotEmpty) 'beside': beside.toList()..sort(),
        'x': x,
        'y': y,
      };

  /// Null for what is not a look (it comes from a file or from another device).
  static InkLook? fromJson(Object? json) {
    if (json is! Map) return null;
    final ids = json['ids'], print = json['print'], text = json['text'], at = json['at'], beside = json['beside'], x = json['x'], y = json['y'];
    if (ids is! List || ids.isEmpty || ids.length > 20000 || !ids.every((v) => v is String && v.length <= 255)) return null;
    if (print is! String || text is! String || text.length > 200000 || at is! num) return null;
    return InkLook(
      ids: ids.cast<String>(),
      print: print,
      text: text,
      shown: json['ink'] != true,
      edited: json['edited'] == true,
      at: at.toInt(),
      beside: beside is List ? beside.whereType<String>().take(20000) : const [],
      x: x is num && x.isFinite ? x.toDouble() : 0,
      y: y is num && y.isFinite ? y.toDouble() : 0,
    );
  }

  /// Where the strokes lay when [beside] was taken.
  Offset get origin => Offset(x, y);
}

/// [looks] as the manifest of a note file has them: a list in the order of their ids.
List<Map<String, Object?>> inkLooksToJson(Map<String, InkLook> looks) => [for (final id in looks.keys.toList()..sort()) looks[id]!.toJson()];

/// The looks of [json] (a list, or its text) by their ids; what cannot be read is left out, and a text that is not JSON is no looks.
Map<String, InkLook> inkLooksFromJson(Object? json) {
  try {
    final raw = json is String ? (json.isEmpty ? null : jsonDecode(json)) : json;
    if (raw is! List) return {};
    final out = <String, InkLook>{};
    for (final j in raw.take(5000)) {
      final look = InkLook.fromJson(j);
      if (look != null) out[look.id] = look;
    }
    return out;
  } catch (_) {
    return {};
  }
}

/// [looks] as the JSON text a note keeps them in; null when there are none.
String? encodeInkLooks(Map<String, InkLook> looks) => looks.isEmpty ? null : jsonEncode(inkLooksToJson(looks));
