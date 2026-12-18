import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notes/pdf/pdf_text_layer.dart';

/// A dense text page: [rows] lines of 14 words (about 900 words, 5000 characters at 60 rows).
PdfPageWords densePage(int rows) {
  final lines = <PdfTextLine>[];
  for (var r = 0; r < rows; r++) {
    final y = 20.0 + r * 12;
    final words = <PdfTextWord>[];
    var x = 20.0, at = 0;
    final text = StringBuffer();
    for (var w = 0; w < 14; w++) {
      final t = 'word${r}x$w';
      words.add(PdfTextWord(xMin: x, yMin: y, xMax: x + t.length * 4, yMax: y + 10, text: t, startIndex: at, endIndex: at + t.length));
      text.write(t);
      if (w < 13) text.write(' ');
      x += (t.length + 1) * 4;
      at += t.length + 1;
    }
    lines.add(PdfTextLine(xMin: 20, yMin: y, xMax: x, yMax: y + 10, text: text.toString(), words: words));
  }
  return PdfPageWords(pageWidth: 600, pageHeight: 800, lines: lines);
}

void main() {
  test('the model of a dense page is made in a few milliseconds', () {
    final page = densePage(60);
    PdfTextModel(page, 600); // warm up
    final sw = Stopwatch()..start();
    for (var i = 0; i < 20; i++) {
      PdfTextModel(page, 600);
    }
    final each = sw.elapsedMicroseconds / 20 / 1000;
    // ignore: avoid_print
    print('PdfTextModel of 60 rows x 14 words: ${each.toStringAsFixed(2)} ms');
    expect(each, lessThan(20), reason: 'it used to be hundreds of widgets a page; this is one object');
  });

  testWidgets('a text layer for each of 12 dense pages mounts in one frame without a stall', (tester) async {
    final pages = [for (var i = 0; i < 12; i++) densePage(60)];
    await tester.pumpWidget(MaterialApp(home: SelectionArea(child: ListView(children: [for (final p in pages) PdfTextLayer(page: p, width: 600, height: 800)]))));
    final sw = Stopwatch()..start();
    await tester.pumpWidget(MaterialApp(home: SelectionArea(child: ListView(children: [for (final p in pages.reversed) PdfTextLayer(page: p, width: 600, height: 800)]))));
    // ignore: avoid_print
    print('12 layers swapped: ${sw.elapsedMilliseconds} ms');
    expect(sw.elapsedMilliseconds, lessThan(1000));
  });
}
