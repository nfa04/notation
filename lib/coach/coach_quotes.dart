/// Where on a page the words the coach quotes are. A quote that is not on the page is not found, so nothing made up lights up.
library;

import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../models/pdf_models.dart';

final _noise = RegExp(r'[^\p{L}\p{N}]', unicode: true);

String _plain(String s) => s.toLowerCase().replaceAll(_noise, '');

/// The words of [quote] with what is not a letter or a number taken out.
List<String> _words(String text) => [for (final w in text.split(RegExp(r'\s+'))) if (_plain(w).isNotEmpty) _plain(w)];

/// The first run of [units] that reads as [quote], starting and ending on a word: (first, last) indexes; null when there is none.
/// Spaces, punctuation and a word divided at the end of a line make no difference.
(int, int)? _find(List<String> units, String quote) {
  final wanted = _words(quote).join();
  if (wanted.length < 4) return null;
  final all = StringBuffer();
  final starts = <int, int>{}, ends = <int, int>{};
  var at = 0;
  for (final (i, u) in units.indexed) {
    if (u.isEmpty) continue;
    starts[at] = i;
    all.write(u);
    at += u.length;
    ends[at] = i;
  }
  final text = all.toString();
  for (var from = text.indexOf(wanted); from >= 0; from = text.indexOf(wanted, from + 1)) {
    final first = starts[from], last = ends[from + wanted.length];
    if (first != null && last != null) return (first, last);
  }
  return null;
}

/// Whether [quote] is in [pageText].
bool quoteInText(String pageText, String quote) => _find([for (final w in pageText.split(RegExp(r'[\s\-­]+'))) _plain(w)], quote) != null;

/// The rectangles (one for each line, in page units) of [quote] among the words of a PDF page; empty when it is not there.
List<Rect> quoteRects(PdfPageWords page, String quote) {
  final words = [for (final (l, line) in page.lines.indexed) for (final w in line.words) (l, w)];
  final found = _find([for (final (_, w) in words) _plain(w.text)], quote);
  if (found == null) return const [];
  final out = <int, Rect>{};
  for (var i = found.$1; i <= found.$2; i++) {
    final (line, w) = words[i];
    final rect = Rect.fromLTRB(w.xMin, w.yMin, w.xMax, w.yMax);
    final was = out[line];
    out[line] = was == null ? rect : Rect.fromLTRB(math.min(was.left, rect.left), math.min(was.top, rect.top), math.max(was.right, rect.right), math.max(was.bottom, rect.bottom));
  }
  return out.values.toList();
}
