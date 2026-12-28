// A highlight goes where the same words are on the corrected slide (invented text).
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notes/pdf/slide_highlights.dart';

/// Lines of text, a word every 100 units, a line every 40.
PdfPageWords _page(List<String> lines) => PdfPageWords(pageWidth: 1000, pageHeight: 750, lines: [
      for (final (y, line) in lines.indexed)
        PdfTextLine(xMin: 0, yMin: y * 40, xMax: line.split(' ').length * 100, yMax: y * 40 + 20, text: line, words: [
          for (final (x, w) in line.split(' ').indexed)
            PdfTextWord(xMin: x * 100, yMin: y * 40, xMax: x * 100 + 80, yMax: y * 40 + 20, text: w, startIndex: 0, endIndex: w.length),
        ]),
    ]);

Rect _box(int x, int y) => Rect.fromLTWH(x * 100, y * 40, 80, 20);

void main() {
  final old = _page(['the heap keeps order', 'the root is smallest']);

  test('a line put in above moves the mark down with its word', () {
    final now = _page(['a new first line', 'the heap keeps order', 'the root is smallest']);
    expect(relocateMarks([_box(1, 1)], old, now, 1000), [_box(1, 2)]);
  });

  test('a word that stands twice is found by what is around it', () {
    final now = _page(['the root is smallest', 'the heap keeps order']);
    expect(relocateMarks([_box(0, 0), _box(0, 1)], old, now, 1000), [_box(0, 1), _box(0, 0)]);
  });

  test('a word that is gone is not found, and a mark on no words stays', () {
    final now = _page(['the heap keeps order', 'its top is least']);
    expect(relocateMarks([_box(1, 1), _box(7, 7)], old, now, 1000), [null, _box(7, 7)]);
  });
}
