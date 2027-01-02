import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ink/question_mark.dart';
import 'package:notation_content/models/canvas_models.dart';

import 'support/question_shapes.dart';

DrawingStroke stroke(List<Offset> points) => DrawingStroke(color: const Color(0xFF000000), width: 2, points: points);

/// A "?" [size] high whose top left is at [at], with its dot unless [dot] is false.
List<DrawingStroke> question(Offset at, {double size = 40, bool dot = true}) => [
      stroke(place(curve(hooks['usual']!), at: at, size: size)),
      if (dot) stroke(place(dotPath, at: at, size: size)),
    ];

/// A word of [letters] small zigzags, each 20 wide and [size] high, its left at [at].
List<DrawingStroke> writtenWord(Offset at, {int letters = 4, double size = 30}) => [
      for (var i = 0; i < letters; i++) stroke([for (var k = 0; k <= 8; k++) at + Offset(i * 26.0 + k * 2.5, k.isEven ? 0 : size)]),
    ];

void main() {
  group('the hook of a question mark', () {
    for (final entry in hooks.entries) {
      test('${entry.key}: with its dot, in several sizes, slants and speeds', () {
        for (final size in [22.0, 40.0, 80.0]) {
          for (final (slant, turn) in const [(0.0, 0.0), (0.3, 0.0), (-0.15, 0.0), (0.0, 12.0), (0.0, -12.0)]) {
            for (final points in [2, 6, 20]) {
              final kind = questionHook(place(curve(entry.value, points), size: size, slant: slant, turn: turn));
              expect(kind, isNot(QuestionHook.none), reason: '$size high, slant $slant, turned $turn, $points points a stretch');
            }
          }
        }
      });

      test('${entry.key}: upright it is one without the dot too', () {
        for (final size in [22.0, 40.0, 80.0]) {
          expect(questionHook(place(curve(entry.value), size: size)), QuestionHook.alone, reason: '$size high');
        }
      });
    }

    for (final entry in lookAlikes.entries) {
      test('"${entry.key}" is none, in several sizes and slants, with a dot under it or not', () {
        for (final size in [20.0, 40.0, 80.0]) {
          for (final (slant, turn) in const [(0.0, 0.0), (0.3, 0.0), (-0.2, 0.0), (0.0, 12.0), (0.0, -12.0)]) {
            expect(questionHook(place(entry.value, size: size, slant: slant, turn: turn)), QuestionHook.none, reason: '$size high, slant $slant, turned $turn');
          }
        }
      });
    }

    test('a mark too small or too tall for a line of writing is none', () {
      expect(questionHook(place(curve(hooks['usual']!), size: 8)), QuestionHook.none);
      expect(questionHook(place(curve(hooks['usual']!), size: 300)), QuestionHook.none);
    });
  });

  group('the question marks of a page', () {
    test('a hook with its dot, and a hook alone, are found', () {
      for (final dot in [true, false]) {
        final marks = findQuestionMarks(question(const Offset(400, 100), dot: dot));
        expect(marks, hasLength(1), reason: 'dot: $dot');
        expect(marks.single.strokes, hasLength(dot ? 2 : 1));
      }
    });

    test('beside a block it is one; at the end of a word it is not, in several sizes', () {
      for (final size in [24.0, 40.0, 70.0]) {
        final words = writtenWord(const Offset(100, 100), size: size * 0.7);
        final end = 100 + 3 * 26 + 20.0;
        for (final gap in [4.0, size * 0.3, size * 0.8]) {
          expect(findQuestionMarks([...words, ...question(Offset(end + gap, 95), size: size)]), isEmpty, reason: '$size high, $gap behind the word');
        }
        expect(findQuestionMarks([...words, ...question(Offset(end + size * 2.5, 95), size: size)]), hasLength(1), reason: '$size high, well apart');
      }
    });

    test('one with writing on both sides, or just under it, is not one', () {
      final mark = question(const Offset(300, 100));
      expect(findQuestionMarks([...mark, ...writtenWord(const Offset(340, 100))]), isEmpty, reason: 'a word after it');
      expect(findQuestionMarks([...mark, ...writtenWord(const Offset(290, 146))]), isEmpty, reason: 'writing just under it');
    });

    test('a highlighter or a long line near it does not count as writing', () {
      final wash = DrawingStroke(color: const Color(0x66FFEB3B), width: 20, points: const [Offset(280, 110), Offset(360, 110)]);
      final rule = stroke(const [Offset(0, 120), Offset(600, 120)]);
      expect(findQuestionMarks([wash, rule, ...question(const Offset(300, 100))]), hasLength(1));
    });

    test('a page is looked through again only when its strokes changed', () {
      final strokes = question(const Offset(400, 100));
      final pages = PageQuestionMarks();
      final first = pages.of(0, strokes);
      expect(identical(pages.of(0, strokes), first), isTrue);
      strokes.first.points[0] = strokes.first.points[0] + const Offset(0.5, 0);
      expect(identical(pages.of(0, strokes), first), isFalse);
      strokes.removeAt(0);
      expect(pages.of(0, strokes), isEmpty, reason: 'erased: the dot alone is nothing');
    });
  });
}
