import 'dart:ui' show BoxHeightStyle;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../markdown/live_markdown.dart' show LivePieceKey;
import '../models/pdf_models.dart';

/// A line of the written document, as the text layer of a PDF page has its lines (so that selecting, copying and marking it work the
/// same way); [at] says which character of the document text each character of [text] is.
class DocumentTextLine extends PdfTextLine {
  final List<int> at;

  DocumentTextLine({required super.xMin, required super.yMin, required super.xMax, required super.yMax, required super.text, required super.words, required this.at});

  /// The stretch of the document text that characters [from] to [to] of [text] are: from the first to the end of the last.
  (int, int) documentRange(int from, int to) => (at[from], at[to - 1] + 1);
}

/// Reads the words of a written document that is laid out (see `LiveMarkdownView`) as the page of a PDF has them: a word is a box on
/// the page, a line is a row of them. What is not drawn (the marks of Markdown, the layout of a paragraph) is not in the text, and what
/// is a widget (a table, a formula) is not either. Each word knows its place in the document text, which is what a highlight is made of.
///
/// What a paragraph has was found is kept as long as it is the same text at the same width.
class DocumentWordReader {
  final Map<InlineSpan, List<_Line>> _known = Map.identity();
  double _width = -1;

  /// The last [read] stopped for want of time: asking again goes on.
  bool unfinished = false;

  /// The words of the document that [view] (built in [context]) shows, on the page, or null when [budget] was not enough to read all of
  /// it (asking again goes on where this stopped). [edges] are where the sheets end (the first is 0), down from the top of the text,
  /// [origin] is where the text begins on the page, [step] how far apart the sheets are.
  PdfPageWords? read({
    required RenderBox view,
    required BuildContext context,
    required List<double> edges,
    required Offset origin,
    required double step,
    required double pageWidth,
    required double pageHeight,
    required Duration budget,
  }) {
    unfinished = false;
    final texts = <int, RenderParagraph>{};
    void look(Element e) {
      if (e.widget.key case LivePieceKey(:final value) when e.renderObject is RenderParagraph) {
        texts[value] = e.renderObject as RenderParagraph;
        return;
      }
      e.visitChildren(look);
    }

    (context as Element).visitChildren(look);
    if (texts.isEmpty || texts.values.any((t) => !t.hasSize || t.debugNeedsLayout)) return null;
    if (view.size.width != _width) {
      _width = view.size.width;
      _known.clear();
    }
    final clock = Stopwatch()..start();
    final kept = Map<InlineSpan, List<_Line>>.identity();
    final order = texts.keys.toList()..sort();
    // (a piece ends where a paragraph does: the line break between two pieces is not in either)
    final lines = <DocumentTextLine>[];
    var from = 0;
    for (final i in order) {
      final paragraph = texts[i]!;
      final length = paragraph.text.toPlainText(includeSemanticsLabels: false).length;
      final drafts = kept[paragraph.text] = _known[paragraph.text] ?? _linesOf(paragraph);
      final top = paragraph.localToGlobal(Offset.zero, ancestor: view);
      for (final d in drafts) {
        var sheet = 0;
        final mid = top.dy + (d.yMin + d.yMax) / 2;
        while (sheet + 1 < edges.length && edges[sheet + 1] <= mid) {
          sheet++;
        }
        final dx = origin.dx + top.dx, dy = origin.dy + sheet * step - edges[sheet] + top.dy;
        lines.add(DocumentTextLine(
          xMin: d.xMin + dx,
          yMin: d.yMin + dy,
          xMax: d.xMax + dx,
          yMax: d.yMax + dy,
          text: d.text,
          words: [
            for (final w in d.words)
              PdfTextWord(xMin: w.xMin + dx, yMin: w.yMin + dy, xMax: w.xMax + dx, yMax: w.yMax + dy, text: w.text, startIndex: w.startIndex, endIndex: w.endIndex),
          ],
          at: [for (final a in d.at) from + a],
        ));
      }
      from += length + 1;
      if (clock.elapsed > budget && i != order.last) {
        // (kept for the next time: what was read is not read again)
        _known.addAll(kept);
        unfinished = true;
        return null;
      }
    }
    _known
      ..clear()
      ..addAll(kept);
    return PdfPageWords(pageWidth: pageWidth, pageHeight: pageHeight, lines: lines);
  }

  /// The visible lines of [p], in its own coordinates.
  static List<_Line> _linesOf(RenderParagraph p) {
    final shown = <String?>[];
    void walk(InlineSpan s) {
      if (s is TextSpan) {
        final t = s.text;
        if (t != null) {
          final hidden = s.style?.fontSize == 0;
          for (final u in t.codeUnits) {
            shown.add(hidden ? null : String.fromCharCode(u));
          }
        }
        for (final c in s.children ?? const <InlineSpan>[]) {
          walk(c);
        }
      } else if (s is WidgetSpan) {
        // (a raised or lowered letter is a widget with the letter in it: any other widget is not text)
        final w = s.child;
        shown.add(w is Text && w.data != null && w.data!.length == 1 ? w.data : null);
      } else {
        shown.add(null);
      }
    }

    walk(p.text);
    final n = p.text.toPlainText(includeSemanticsLabels: false).length;
    if (shown.length != n) return const [];
    // what is drawn, in the order it is (a line break is not a character of a line, it ends one)
    final seen = <int>[];
    for (var i = 0; i < n; i++) {
      if (shown[i] != null && shown[i] != '\n' && shown[i] != '\r') seen.add(i);
    }
    bool blank(int k) => shown[seen[k]]!.trim().isEmpty;
    // the words: a run of what is drawn without a space, with the box it takes; a line break between two of them ends the line
    final words = <({int from, int to, Rect box, bool newLine})>[];
    var k = 0;
    while (k < seen.length) {
      if (blank(k)) {
        k++;
        continue;
      }
      var j = k;
      while (j + 1 < seen.length && !blank(j + 1) && !_lineBreakBetween(shown, seen[j], seen[j + 1])) {
        j++;
      }
      Rect? r;
      for (final b in p.getBoxesForSelection(TextSelection(baseOffset: seen[k], extentOffset: seen[j] + 1), boxHeightStyle: BoxHeightStyle.max)) {
        final br = b.toRect();
        r = r?.expandToInclude(br) ?? br;
      }
      if (r != null) {
        var broke = words.isEmpty;
        if (words.isNotEmpty) {
          broke = _lineBreakBetween(shown, seen[words.last.to - 1], seen[k]);
        }
        words.add((from: k, to: j + 1, box: r, newLine: broke));
      }
      k = j + 1;
    }
    final out = <_Line>[];
    var i = 0;
    while (i < words.length) {
      var e = i + 1;
      var box = words[i].box;
      // (the next word is on this line while its middle is within the height of it)
      while (e < words.length && !words[e].newLine && words[e].box.center.dy <= box.bottom && words[e].box.center.dy >= box.top) {
        box = box.expandToInclude(words[e].box);
        e++;
      }
      final first = words[i].from, last = words[e - 1].to;
      final text = StringBuffer();
      for (var c = first; c < last; c++) {
        text.write(shown[seen[c]]);
      }
      out.add(_Line(
        box.left,
        box.top,
        box.right,
        box.bottom,
        text.toString(),
        [
          for (var w = i; w < e; w++)
            _Word(words[w].box.left, words[w].box.top, words[w].box.right, words[w].box.bottom, [for (var c = words[w].from; c < words[w].to; c++) shown[seen[c]]!].join(), words[w].from - first, words[w].to - first),
        ],
        [for (var c = first; c < last; c++) seen[c]],
      ));
      i = e;
    }
    return out;
  }

  /// Whether a line break lies between characters [a] and [b].
  static bool _lineBreakBetween(List<String?> shown, int a, int b) {
    for (var i = a + 1; i < b; i++) {
      if (shown[i] == '\n') return true;
    }
    return false;
  }
}

class _Word {
  final double xMin, yMin, xMax, yMax;
  final String text;
  final int startIndex, endIndex;
  const _Word(this.xMin, this.yMin, this.xMax, this.yMax, this.text, this.startIndex, this.endIndex);
}

class _Line {
  final double xMin, yMin, xMax, yMax;
  final String text;
  final List<_Word> words;

  /// Where each character of [text] is in its paragraph.
  final List<int> at;
  const _Line(this.xMin, this.yMin, this.xMax, this.yMax, this.text, this.words, this.at);
}
