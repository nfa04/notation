import 'package:flutter_test/flutter_test.dart';
import 'package:notes/algebra/expr.dart' hide contains;
import 'package:notes/algebra/expr.dart' as e show contains;

const x = Sym('x');
const y = Sym('y');

void main() {
  group('smart constructors', () {
    test('numbers are folded and zeros and ones dropped', () {
      expect(add([const Num(1), const Num(2), x]), isA<Add>());
      expect(latexOf(add([const Num(1), const Num(2)])), '3');
      expect(add([x, const Num(0)]), isA<Sym>());
      expect(mul([x, const Num(1)]), isA<Sym>());
      expect(mul([x, const Num(0)]), isNum(0));
      expect(add(const []), isNum(0));
      expect(mul(const []), isNum(1));
    });

    test('like terms and like bases are collected', () {
      expect(latexOf(add([mul([const Num(2), x]), mul([const Num(3), x])])), '5x');
      expect(add([x, neg(x)]), isNum(0));
      expect(latexOf(mul([x, pow(x, const Num(2))])), 'x^{3}');
      expect(latexOf(div(x, x)), '1');
    });

    test('powers fold only what stays exact', () {
      expect(pow(const Num(4), const Num(0.5)), isNum(2));
      expect(pow(const Num(5), const Num(0.5)), isA<Pow>());
      expect(pow(x, const Num(0)), isNum(1));
      expect(pow(x, const Num(1)), x);
      expect(latexOf(pow(pow(x, const Num(2)), const Num(3))), 'x^{6}');
    });

    test('a function of a number is folded when the result is whole', () {
      expect(fn(r'\cos', const Num(0)), isNum(1));
      expect(fn(r'\ln', const Sym('e', constant: true)), isNum(1));
      expect(fn(r'\sin', const Num(1)), isA<Fn>());
      expect(fn(r'\abs', const Num(-3)), isA<Fn>(), reason: 'an absolute value is kept so that it can be written');
    });

    test('a very long sum or product does not take long', () {
      final sw = Stopwatch()..start();
      Expr sum = x;
      for (var i = 0; i < 300; i++) {
        sum = add([sum, mul([Num(i + 1.0), Sym('v$i')])]);
      }
      expect(freeVariables(sum), hasLength(301));
      expect(sw.elapsed, lessThan(const Duration(seconds: 10)));
    });
  });

  group('evaluating', () {
    test('a letter with no value is not a number, a constant is', () {
      expect(evaluate(x, {}).isNaN, isTrue);
      expect(evaluate(const Sym(r'\pi', constant: true), {}), closeTo(3.14159265, 1e-8));
      expect(evaluate(const Sym('e', constant: true), {}), closeTo(2.71828182, 1e-8));
    });

    test('the functions', () {
      expect(evaluate(Fn(r'\ln', const Num(1)), {}), 0);
      expect(evaluate(Fn(r'\log', const Num(1000)), {}), closeTo(3, 1e-12));
      expect(evaluate(Fn(r'\tanh', const Num(100)), {}), 1);
      expect(evaluate(Fn(r'\tanh', const Num(-100)), {}), -1);
      expect(evaluate(Fn(r'\abs', const Num(-2)), {}), 2);
      expect(evaluate(Fn(floorName, const Num(-1.5)), {}), -2);
      expect(evaluate(Fn(ceilName, const Num(-1.5)), {}), -1);
      expect(evaluate(const Fn('nonsense', Num(1)), {}).isNaN, isTrue);
      expect(evaluate(const Fn(r'\ln', Num(-1)), {}).isNaN, isTrue);
    });

    test('factorials: whole and not too large', () {
      expect(factorialOf(0), 1);
      expect(factorialOf(5), 120);
      expect(factorialOf(170).isFinite, isTrue);
      expect(factorialOf(171).isNaN, isTrue);
      expect(factorialOf(-1).isNaN, isTrue);
      expect(factorialOf(2.5).isNaN, isTrue);
      expect(factorialOf(double.infinity).isNaN, isTrue);
    });

    test('sums and products over whole limits', () {
      final sum = Series(true, 'k', const Num(1), const Num(10), const Sym('k'));
      expect(evaluate(sum, {}), 55);
      final prod = Series(false, 'k', const Num(1), const Num(5), const Sym('k'));
      expect(evaluate(prod, {}), 120);
      final n = Series(true, 'k', const Num(1), const Sym('n'), const Sym('k'));
      expect(evaluate(n, {'n': 4}), 10);
      expect(evaluate(Series(true, 'k', const Num(5), const Num(1), const Sym('k')), {}), 0, reason: 'an empty sum is 0');
      expect(evaluate(Series(false, 'k', const Num(5), const Num(1), const Sym('k')), {}), 1, reason: 'an empty product is 1');
    });

    test('a series with limits that are not whole, or too far apart, is not a number', () {
      expect(evaluate(Series(true, 'k', const Num(1), const Num(2.5), const Sym('k')), {}).isNaN, isTrue);
      expect(evaluate(Series(true, 'k', const Num(1), Num(largestSeries + 2.0), const Sym('k')), {}).isNaN, isTrue);
      expect(evaluate(Series(true, 'k', const Num(1), Num(largestSeries + 1.0), const Num(1)), {}), largestSeries + 1);
      expect(evaluate(Series(true, 'k', const Num(1), const Sym('n'), const Num(1)), {}).isNaN, isTrue);
    });

    test('indexed letters are the given value, or made-up data that is always the same', () {
      expect(evaluate(const Sym('x_{2}'), {'x_{2}': 7}), 7);
      final a = evaluate(const Sym('x_{3}'), {});
      expect(a.isFinite, isTrue);
      expect(evaluate(const Sym('x_{3}'), {}), a);
      expect(evaluate(const Sym('x_{4}'), {}), isNot(a));
      expect(evaluate(const Sym('x_{i}'), {'i': 3}), a);
      expect(evaluate(const Sym('x_{i+1}'), {'i': 2}), a);
      expect(evaluate(const Sym('x_{i}'), {'i': 1.5}).isNaN, isTrue);
      expect(evaluate(const Sym('x_{i}'), {}).isNaN, isTrue);
      expect(dataValue('x', 1), dataValue('x', 1));
    });

    test('mod, gcd, lcm, min, max', () {
      double call(String name, List<double> a) => evaluate(Call(name, [for (final v in a) Num(v)]), {});
      expect(call(callMod, [7, 3]), 1);
      expect(call(callMod, [-7, 3]), 2, reason: 'the result of a mod is never negative');
      expect(call(callMod, [7, 0]).isNaN, isTrue);
      expect(call(callMod, [7, -3]).isNaN, isTrue);
      expect(call(r'\gcd', [12, 18]), 6);
      expect(call(r'\gcd', [0, 5]), 5);
      expect(call(r'\gcd', [12, 18, 8]), 2);
      expect(call(r'\lcm', [4, 6]), 12);
      expect(call(r'\lcm', [0, 6]), 0);
      expect(call(r'\gcd', [1.5, 3]).isNaN, isTrue);
      expect(call(r'\min', [3, 1, 2]), 1);
      expect(call(r'\max', [3, 1, 2]), 3);
      expect(call(r'\max', [3, double.nan]).isNaN, isTrue);
      expect(call('\\cmp<', [1, 2]), 1);
      expect(call('\\cmp>=', [1, 2]), 0);
      expect(call('\\cmp=', [1, 1 + 1e-12]), 1);
      expect(call('\\cmp!=', [1, 2]), 1);
      expect(call(r'\nonsense', [1, 2]).isNaN, isTrue);
    });
  });

  group('inspecting', () {
    test('the letters, in order, without the bound one of a series', () {
      expect(freeVariables(add([x, y, x])), ['x', 'y']);
      expect(freeVariables(Series(true, 'k', const Num(1), const Sym('n'), mul([const Sym('k'), x]))), containsAll(['n', 'x']));
      expect(freeVariables(Series(true, 'k', const Num(1), const Sym('n'), const Sym('k'))), isNot(contains('k')));
      expect(freeVariables(const Sym('pi', constant: true)), isEmpty);
    });

    test('contains finds a letter anywhere', () {
      expect(e.contains(Fn(r'\sin', pow(x, const Num(2))), 'x'), isTrue);
      expect(e.contains(const Num(3), 'x'), isFalse);
      expect(e.contains(const Sym('x', constant: true), 'x'), isFalse);
    });

    test('letters that must be whole numbers', () {
      expect(wholeNumberLetters(Fn(factorialName, const Sym('n'))), {'n'});
      expect(wholeNumberLetters(Call(callMod, [const Sym('a'), const Sym('b')])), {'a', 'b'});
      expect(wholeNumberLetters(Series(true, 'k', const Num(1), const Sym('n'), const Sym('k'))), contains('n'));
      expect(wholeNumberLetters(Fn(floorName, const Sym('n'))), {'n'});
      expect(wholeNumberLetters(Fn(floorName, const Sym('a'))), isEmpty);
      expect(wholeNumberLetters(add([x, y])), isEmpty);
    });

    test('what is a claim about counts', () {
      expect(isDiscrete(Fn(factorialName, const Sym('n'))), isTrue);
      expect(isDiscrete(Series(true, 'k', const Num(1), const Num(3), const Num(1))), isTrue);
      expect(isDiscrete(add([x, y])), isFalse);
      expect(isDiscrete(Call(r'\min', [x, y])), isFalse);
      expect(isDiscrete(Call(callMod, [x, y])), isTrue);
    });

    test('indexed names', () {
      expect(isIndexedBy('x_{i}', 'i'), isTrue);
      expect(isIndexedBy('x_{i+1}', 'i'), isTrue);
      expect(isIndexedBy('x_{j}', 'i'), isFalse);
      expect(isIndexedBy('x_{3}', 'i'), isFalse);
      expect(isIndexedBy('x', 'i'), isFalse);
    });
  });

  group('polynomials', () {
    test('coefficients by power, other letters stay inside', () {
      final p = polynomial(add([pow(x, const Num(2)), mul([const Num(3), x, y]), const Num(5)]), 'x')!;
      expect(p, hasLength(3));
      expect(latexOf(p[0]), '5');
      expect(latexOf(p[1]), '3y');
      expect(latexOf(p[2]), '1');
    });

    test('what is not a polynomial is null', () {
      expect(polynomial(Fn(r'\sin', x), 'x'), isNull);
      expect(polynomial(pow(x, const Num(-1)), 'x'), isNull);
      expect(polynomial(pow(const Num(2), x), 'x'), isNull);
    });

    test('a letter that is not in it gives one coefficient; a huge power does not hang', () {
      expect(polynomial(const Num(4), 'x'), hasLength(1));
      final sw = Stopwatch()..start();
      polynomial(pow(add([x, const Num(1)]), const Num(30)), 'x');
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });

  group('writing LaTeX', () {
    test('numbers become fractions when they are ratios of small whole numbers', () {
      expect(numberTex(0.5), r'\frac{1}{2}');
      expect(numberTex(-0.75), r'-\frac{3}{4}');
      expect(numberTex(3), '3');
      expect(numberTex(1 / 3), r'\frac{1}{3}');
      expect(numberTex(3.14159265358979), '3.14159');
      expect(ratOf(double.nan), isNull);
      expect(ratOf(1e12), isNull);
      expect(ratOf(0.0), (0, 1));
    });

    test('sums and products read like handwriting', () {
      expect(latexOf(sub(x, y)).replaceAll(' ', ''), 'x-y');
      expect(latexOf(sub(x, const Num(3))).replaceAll(' ', ''), 'x-3');
      expect(latexOf(neg(x)), '-x');
      expect(latexOf(div(x, y)), contains(r'\frac'));
      expect(latexOf(Fn(r'\abs', x)), r'\left|x\right|');
      expect(latexOf(Fn(factorialName, x)), 'x!');
      expect(latexOf(Fn(factorialName, add([x, const Num(1)]))).replaceAll(' ', ''), r'\left(x+1\right)!');
      expect(latexOf(Call(callMod, [x, const Num(3)])), r'x \bmod 3');
      expect(latexOf(Call(r'\gcd', [x, y])), r'\gcd\left(x, y\right)');
    });
  });
}

Matcher isNum(double v) => isA<Num>().having((n) => n.v, 'value', closeTo(v, 1e-12));
