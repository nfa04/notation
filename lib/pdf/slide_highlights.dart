/// Moves the highlights of a slide to where the same words are on its new form: pure.
library;

import 'dart:ui' show Rect;

import '../models/pdf_models.dart';

final _noise = RegExp(r'[^\p{L}\p{N}]', unicode: true);

String _plain(String s) => s.toLowerCase().replaceAll(_noise, '');

/// The words of a page in reading order, each with its box in page units (the page [width] wide).
List<({String word, Rect box})> _words(PdfPageWords page, double width) {
  final k = page.pageWidth > 0 ? width / page.pageWidth : 1.0;
  return [
    for (final line in page.lines)
      for (final w in line.words) (word: _plain(w.text), box: Rect.fromLTRB(w.xMin * k, w.yMin * k, w.xMax * k, w.yMax * k)),
  ];
}

/// For each of [marks] (rectangles over words of [old]), where it goes on [now]: the box of the same word among the same neighbours, or
/// null when that word is not found (then the mark stays where it was). A mark over no words (a box drawn on a picture) stays, and counts
/// as found. [width] is how wide both pages are in the units of the marks.
List<Rect?> relocateMarks(List<Rect> marks, PdfPageWords old, PdfPageWords now, double width) {
  final a = _words(old, width), b = _words(now, width);
  final places = <String, List<int>>{};
  for (var j = 0; j < b.length; j++) {
    (places[b[j].word] ??= []).add(j);
  }

  /// How many of the words around word [i] of the old page are around word [j] of the new one.
  int context(int i, int j) {
    var n = 0;
    for (final d in const [-1, 1]) {
      for (var s = d; s.abs() <= 3; s += d) {
        if (i + s < 0 || i + s >= a.length || j + s < 0 || j + s >= b.length || a[i + s].word != b[j + s].word) break;
        n++;
      }
    }
    return n;
  }

  Rect? find(int i) {
    int? best;
    var score = -1;
    var far = double.infinity;
    for (final j in places[a[i].word] ?? const <int>[]) {
      final c = context(i, j);
      final d = (b[j].box.center - a[i].box.center).distance;
      if (c > score || c == score && d < far) {
        best = j;
        score = c;
        far = d;
      }
    }
    // (a word that stands there more than once, with nothing around it the same, is anyone's)
    if (best == null || score == 0 && (places[a[i].word]!.length > 1 || a.length > 1 && b.length > 1)) {
      return null;
    }
    return b[best].box;
  }

  return [
    for (final mark in marks)
      () {
        final under = [for (var i = 0; i < a.length; i++) if (a[i].word.isNotEmpty && mark.inflate(0.5).contains(a[i].box.center)) i];
        if (under.isEmpty) return mark;
        Rect? out;
        for (final i in under) {
          final r = find(i);
          if (r == null) return null;
          out = out == null ? r : out.expandToInclude(r);
        }
        // (words that are now lines apart are not one mark any more)
        return out!.height > mark.height * 2.5 ? null : out;
      }(),
  ];
}
