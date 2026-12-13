import 'package:flutter_test/flutter_test.dart';
import 'package:notes/algebra/checker.dart';
import 'package:notes/algebra/expr.dart' hide contains;
import 'package:notes/algebra/latex_parser.dart';
import 'package:notes/algebra/math_hint.dart';

MathHelp help(String? above, String line) {
  final lines = [?above, line];
  final c = checkLines(lines).last;
  return MathHelp(above: above, line: line, check: c, number: lines.length);
}

String texts(List<HintStep> steps) => steps.map((s) => '${s.text} ${s.formulas.map((f) => f.tex).join(' ')}').join('\n');

void main() {
  Spot? diff(String a, String b) => smallestDifference(parseExpression(a), parseExpression(b));

  group('smallestDifference', () {
    test('same trees have none, whatever the order', () {
      expect(diff('x + 3', '3 + x'), isNull);
      expect(diff('2 x y', 'y x 2'), isNull);
    });
    test('a sign slip is found as the smallest part', () {
      final s = diff('x + 3', 'x - 3')!;
      expect(s.kind, SpotKind.sign);
      expect(latexOf(s.before), '3');
      expect(latexOf(s.after), '-3');
    });
    test('goes down into a power and a function', () {
      final s = diff(r'\sin(x^2 + 1)', r'\sin(x^3 + 1)')!;
      expect(s.kind, SpotKind.exponent);
      expect(latexOf(s.before), '2');
      expect(latexOf(s.after), '3');
    });
    test('a lost term and a dropped factor', () {
      expect(diff('x^2 + 2x + 1', 'x^2 + 2x')!.kind, SpotKind.termsLost);
      final f = diff('3 x y', 'x y')!;
      expect(f.kind, SpotKind.factorLost);
      expect(latexOf(f.extra!), '3');
    });
    test('a bracket not multiplied out for every term', () {
      expect(diff('2(x + 3)', '2x + 3')!.kind, SpotKind.distribute);
    });
  });

  group('explanation', () {
    test('a sign slip tells the step and a sample point', () {
      final h = help('x + 3 = 5', 'x = 5 + 3');
      final t = texts(h.explanation());
      expect(t, contains('line 1 to line 2'));
      expect(t, contains('x = '));
      expect(t, contains('solves the line above'));
    });
    test('a dropped factor', () {
      final h = help('2(x + 3)', '= 2x + 3');
      final t = texts(h.explanation());
      expect(t, contains('bracket'));
      expect(h.check.evidence, isNotNull);
      expect(t, contains('For x ='));
    });
    test('a wrong power', () {
      final h = help(null, '(x + 2)^2 = x^2 + 4x + 4 = x^2 + 4');
      final t = texts(h.explanation());
      expect(t, contains('Line 1 is wrong'));
      expect(t, contains('left side gives'));
    });
    test('plain arithmetic has the two numbers', () {
      final t = texts(help(null, '17 \\cdot 24 = 407').explanation());
      expect(t, contains('408'));
      expect(t, contains('407'));
    });
    test('an inequality that flipped', () {
      final h = help('-2x < 8', 'x < -4');
      expect(h.check.reason, Reason.setDiffers);
      expect(texts(h.explanation()), contains('turn'));
      expect(h.hint(2).text, contains('direction of the inequality'));
    });
    test('matrix shape', () {
      const c = r'\begin{pmatrix} 1 & 2 & 3 \\ 4 & 5 & 6 \end{pmatrix}';
      final h = help(null, '$c $c = $c');
      expect(h.check.reason, Reason.shape);
      final t = texts(h.explanation());
      expect(t, contains('sizes of the matrices'));
      expect(t, contains(r'2 \times 3'), reason: 'the sizes the checker found');
    });
  });

  group('hint ladder', () {
    test('moving a term without changing its sign', () {
      final h = help('2x + 3 = 7', '2x = 7 + 3');
      expect(h.hint(1).text, contains('Look at'));
      expect(h.hint(2).text, contains('sign'));
      final l3 = h.hint(3);
      expect(l3.corrected, isTrue);
      expect(checkLines(['2x + 3 = 7', l3.formulas.single.tex]).last.verdict, Verdict.right);
    });
    test('only one side divided', () {
      final h = help('2x = 8', 'x = 8');
      expect(h.hint(2).text, contains('other side'));
      expect(h.hint(3).corrected, isTrue);
    });
    test('level 3 falls back to the two lines side by side', () {
      final h = help('x^2 = 9', 'x = 4');
      final l3 = h.hint(3);
      expect(l3.formulas.length, greaterThanOrEqualTo(2));
    });
  });
}
