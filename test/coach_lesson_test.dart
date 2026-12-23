import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/coach/coach_lesson.dart';
import 'package:notes/coach/coach_quotes.dart';
import 'package:notes/models/pdf_models.dart';

const _reply = '''
EXPLAIN: This page is about cells.
It matters because everything is made of them.
REMEMBER: The cell is the unit of life.
QUOTE: "the basic unit of life"
QUOTE: membrane keeps the inside apart
QUESTION: What is the cell?
A: A tissue
B: The unit of life
C: An organ
ANSWER: B
WHY: Everything alive is made of cells.
''';

/// A page of lines, each word 10 wide and 10 high, the lines 20 apart.
PdfPageWords _page(List<String> lines) => PdfPageWords(pageWidth: 600, pageHeight: 800, lines: [
      for (final (l, line) in lines.indexed)
        PdfTextLine(xMin: 0, yMin: l * 20.0, xMax: 600, yMax: l * 20.0 + 10, text: line, words: [
          for (final (i, w) in line.split(' ').indexed)
            PdfTextWord(xMin: i * 10.0, yMin: l * 20.0, xMax: i * 10.0 + 9, yMax: l * 20.0 + 10, text: w, startIndex: 0, endIndex: w.length),
        ]),
    ]);

void main() {
  group('parseLesson', () {
    test('reads the labelled lines', () {
      final lesson = parseLesson(_reply)!;
      expect(lesson.explanation, 'This page is about cells. It matters because everything is made of them.');
      expect(lesson.remember, 'The cell is the unit of life.');
      expect(lesson.quotes, ['the basic unit of life', 'membrane keeps the inside apart']);
      expect(lesson.check!.options, ['A tissue', 'The unit of life', 'An organ']);
      expect(lesson.check!.answer, 1);
      expect(lesson.check!.why, 'Everything alive is made of cells.');
      expect(CoachLesson.fromJson(lesson.toJson())!.toJson(), lesson.toJson());
    });

    test('takes bold labels and thinking out', () {
      final lesson = parseLesson('<think>hm</think>**EXPLAIN:** Short.\n**QUOTE:** a few words here')!;
      expect(lesson.explanation, 'Short.');
      expect(lesson.quotes, ['a few words here']);
      expect(lesson.check, isNull);
    });

    test('leaves out a check that is not whole', () {
      expect(parseLesson('EXPLAIN: x\nQUESTION: y\nA: only one\nANSWER: A')!.check, isNull);
      expect(parseLesson('EXPLAIN: x\nQUESTION: y\nA: a\nB: b\nANSWER: D')!.check, isNull);
    });

    test('a reply without labels is the explanation; nothing is nothing', () {
      expect(parseLesson('Just some words.')!.explanation, 'Just some words.');
      expect(parseLesson(''), isNull);
      expect(parseLesson('QUESTION: without an explanation'), isNull);
    });
  });

  group('quoteRects', () {
    final page = _page(['The cell is the basic unit', 'of life. Infor-', 'mation is kept inside']);

    test('finds words across lines, one rectangle a line', () {
      expect(quoteRects(page, 'basic unit of life'), [const Rect.fromLTRB(40, 0, 59, 10), const Rect.fromLTRB(0, 20, 19, 30)]);
    });

    test('finds a word divided at the end of a line', () => expect(quoteRects(page, 'information is kept'), hasLength(2)));

    test('does not light what is not there', () {
      expect(quoteRects(page, 'the cell wall'), isEmpty);
      // (part of a word is not a word)
      expect(quoteRects(page, 'asic unit'), isEmpty);
      expect(quoteRects(page, ''), isEmpty);
    });

    test('a quote is looked for in text the same way', () {
      expect(quoteInText('Basic  unit\nof life', 'unit of life!'), isTrue);
      expect(quoteInText('Basic unit of life', 'unit of death'), isFalse);
    });
  });

  test('a title page is thin', () {
    expect(isThinPage('Chapter 2'), isTrue);
    expect(isThinPage('The cell is the basic unit of all living things'), isFalse);
  });
}
