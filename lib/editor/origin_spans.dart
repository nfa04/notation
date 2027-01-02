import 'dart:math' as math;

import 'package:notation_content/collab/text_diff.dart';
import 'package:notation_content/models/rich_text.dart';

/// The text the assistant made keeps a span of its own ([AttributeType.origin], whose value names the record of what it was made from,
/// see `lib/ai/origin.dart`). Here is what is done with those spans in a text: finding them, telling what of a change is new, and
/// keeping them on text that is copied or moved.

/// One unbroken stretch of text the assistant made.
typedef OriginRun = ({String id, int start, int end});

/// The stretches of [text] the assistant made, in order. Pieces of one record that touch, or have only white space between them (a
/// block was split and joined, a part was copied next to itself), are one stretch.
List<OriginRun> originRuns(String text, Iterable<TextSpanAttribute> attributes) {
  final spans = [for (final a in attributes) if (a.type == AttributeType.origin && a.value != null && a.start >= 0 && a.start < text.length && a.end > a.start) a]..sort((a, b) => a.start.compareTo(b.start));
  final out = <OriginRun>[];
  for (final a in spans) {
    final end = math.min(a.end, text.length);
    final last = out.lastOrNull;
    if (last != null && last.id == a.value && (a.start <= last.end || text.substring(last.end, a.start).trim().isEmpty)) {
      out[out.length - 1] = (id: last.id, start: last.start, end: math.max(last.end, end));
    } else {
      out.add((id: a.value!, start: a.start, end: end));
    }
  }
  return out;
}

/// Whether any of [attributes] says that the assistant made something.
bool hasOrigin(Iterable<TextSpanAttribute> attributes) => attributes.any((a) => a.type == AttributeType.origin);

/// The stretches of [after] that were not in [before], as far as they are worth a mark: a small fix (a typo, a word) is not marked, a
/// sentence or more is. Text that is new as a whole is marked however short it is.
List<({int start, int end})> addedRanges(String before, String after) {
  if (before == after) return const [];
  if (before.trim().isEmpty) {
    final all = _trimmed(after, 0, after.length);
    return all == null ? const [] : [all];
  }
  final raw = <({int start, int end})>[];
  var shift = 0;
  for (final e in diffText(before, after)) {
    final at = e.start + shift;
    shift += e.inserted.length - e.removed;
    if (e.inserted.isEmpty) continue;
    final last = raw.lastOrNull;
    // (a rewrite keeps small words here and there: what lies between two new pieces and is short belongs to them)
    if (last != null && at - last.end <= 12) {
      raw[raw.length - 1] = (start: last.start, end: at + e.inserted.length);
    } else {
      raw.add((start: at, end: at + e.inserted.length));
    }
  }
  final words = RegExp(r'[\p{L}\p{N}]+', unicode: true);
  return [
    for (final r in raw)
      if (_trimmed(after, r.start, r.end) case final t? when words.allMatches(after.substring(t.start, t.end)).length >= 3 || t.end - t.start >= 24) t,
  ];
}

({int start, int end})? _trimmed(String text, int start, int end) {
  while (start < end && text[start].trim().isEmpty) {
    start++;
  }
  while (end > start && text[end - 1].trim().isEmpty) {
    end--;
  }
  return end > start ? (start: start, end: end) : null;
}

/// What lets the mark come along when text of a note is copied or moved: the clipboard only carries the characters. A text that comes
/// into a box or the document in one piece and is what the assistant made elsewhere in this note (or what was just cut out of it) is
/// marked again. It belongs to one open note, so nothing is carried into another.
class OriginMemory {
  /// Shorter pieces are not told apart from what a person types.
  static const shortest = 12;

  /// The texts of the note as they are now.
  final Iterable<({String text, List<TextSpanAttribute> attributes})> Function() live;

  final _cut = <({String text, String id})>[];

  OriginMemory(this.live);

  /// [piece], which the assistant made, is being taken out of a text.
  void remember(String piece, String id) {
    final text = piece.trim();
    if (text.length < shortest) return;
    _cut.removeWhere((c) => c.text == text && c.id == id);
    _cut.add((text: text, id: id));
    if (_cut.length > 40) _cut.removeAt(0);
  }

  /// What the assistant made that could come back in: what is in the note now and what was cut out of it.
  List<({String text, String id})> fragments() => [
        for (final t in live())
          for (final r in originRuns(t.text, t.attributes))
            if (t.text.substring(r.start, r.end).trim() case final piece when piece.length >= shortest) (text: piece, id: r.id),
        ..._cut,
      ];

  /// The marks for what came into [now] from [at] to [at] + [length], going by [fragments].
  static List<TextSpanAttribute> marksFor(String now, int at, int length, List<({String text, String id})> fragments) {
    if (length < shortest) return const [];
    final end = at + length;
    final out = <TextSpanAttribute>[];
    bool free(int a, int b) => !out.any((o) => o.start < b && o.end > a);
    for (final f in fragments) {
      // the whole of it came in (perhaps among other things); the change may be told a little off where the text repeats itself
      final from = math.max(0, at - f.text.length), to = math.min(now.length, end + f.text.length);
      final window = now.substring(from, to);
      for (var i = window.indexOf(f.text); i >= 0; i = window.indexOf(f.text, i + 1)) {
        final a = from + i, b = a + f.text.length;
        if (a < end && b > at && free(a, b)) out.add(TextSpanAttribute(start: a, end: b, type: AttributeType.origin, value: f.id));
      }
    }
    // a part of it came in
    final inserted = now.substring(at, end).trim();
    if (out.isEmpty && inserted.length >= shortest) {
      final f = fragments.where((f) => f.text.contains(inserted)).firstOrNull;
      if (f != null) out.add(TextSpanAttribute(start: at, end: end, type: AttributeType.origin, value: f.id));
    }
    return out;
  }
}
