import 'package:flutter_test/flutter_test.dart';
import 'package:notes/algebra/latex_parser.dart';
import 'package:notes/algebra/matrix.dart';

/// Reads [text] with its matrices masked out, as the checker does, and works it out.
Object value(String text, {Map<String, double> env = const {}, Map<String, MExpr>? names}) {
  final literals = <MatrixLiteral>[];
  final masked = maskMatrices(text, literals);
  return evalMatrix(parseMatrixExpr(masked, literals, names ?? {}), env);
}

MatrixProblem? problemOf(String text) {
  try {
    value(text);
  } on MatrixError catch (e) {
    return e.problem;
  }
  return null;
}

const a = r'\begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}';
const b = r'\begin{pmatrix} 0 & 1 \\ 1 & 0 \end{pmatrix}';
const wide = r'\begin{pmatrix} 1 & 2 & 3 \\ 4 & 5 & 6 \end{pmatrix}';

void main() {
  group('matrix literals in a line', () {
    test('every environment is taken out and marked', () {
      final into = <MatrixLiteral>[];
      final masked = maskMatrices('$a + \\begin{vmatrix} 1 & 2 \\\\ 3 & 4 \\end{vmatrix}', into);
      expect(into, hasLength(2));
      expect(into[0].determinant, isFalse);
      expect(into[1].determinant, isTrue);
      expect(masked, contains(matrixMark(0)));
      expect(masked, contains(matrixMark(1)));
      expect(masked, isNot(contains('begin')));
    });

    test('a line with no matrix is left as it is', () {
      final into = <MatrixLiteral>[];
      expect(maskMatrices('x + 1', into), 'x + 1');
      expect(into, isEmpty);
    });

    test('an environment that is never closed is not taken', () {
      final into = <MatrixLiteral>[];
      maskMatrices(r'\begin{pmatrix} 1 & 2', into);
      expect(into, isEmpty);
    });
  });

  group('working matrices out', () {
    test('sum, difference, product and scaling', () {
      expect(matrixEqual(value('$a + $b'), Matrix([[1, 3], [4, 4]])), isTrue);
      expect(matrixEqual(value('$a - $b'), Matrix([[1, 1], [2, 4]])), isTrue);
      expect(matrixEqual(value('$a $b'), Matrix([[2, 1], [4, 3]])), isTrue);
      expect(matrixEqual(value('2 $a'), Matrix([[2, 4], [6, 8]])), isTrue);
      expect(matrixEqual(value('-$a'), Matrix([[-1, -2], [-3, -4]])), isTrue);
    });

    test('transpose, power, inverse and determinant', () {
      expect(matrixEqual(value('$a^T'), Matrix([[1, 3], [2, 4]])), isTrue);
      expect(matrixEqual(value('$a^{2}'), Matrix([[7, 10], [15, 22]])), isTrue);
      expect(matrixEqual(value('$a^{0}'), Matrix.identity(2)), isTrue);
      expect(matrixEqual(value('$a^{-1}'), Matrix([[-2, 1], [1.5, -0.5]])), isTrue);
      expect(value('\\det $a'), closeTo(-2, 1e-9));
      expect(value(r'\begin{vmatrix} 1 & 2 \\ 3 & 4 \end{vmatrix}'), closeTo(-2, 1e-9));
    });

    test('the identity takes the size of what it meets', () {
      expect(matrixEqual(value('$a + I'), Matrix([[2, 2], [3, 5]])), isTrue);
      expect(matrixEqual(value('$a I'), Matrix([[1, 2], [3, 4]])), isTrue);
      expect(matrixEqual(value('2I'), const ScaledIdentity(2)), isTrue);
      expect(matrixEqual(value('2I'), Matrix.identity(3).map((x) => x * 2)), isTrue);
    });

    test('letters inside a matrix take the values given', () {
      final v = value(r'\begin{pmatrix} x & 0 \\ 0 & x \end{pmatrix}', env: {'x': 3});
      expect(matrixEqual(v, Matrix([[3, 0], [0, 3]])), isTrue);
    });

    test('a letter can stand for a matrix written before', () {
      final lit = [const MatrixLiteral(r'1 & 2 \\ 3 & 4')];
      final named = {'A': parseMatrixExpr(matrixMark(0), lit, {})};
      expect(matrixEqual(value('A^T', names: named), Matrix([[1, 3], [2, 4]])), isTrue);
    });

    test('powers up to 64 are worked out by squaring, anything larger or not whole is refused', () {
      expect(matrixEqual(value(r'\begin{pmatrix} 1 & 1 \\ 0 & 1 \end{pmatrix}^{64}'), Matrix([[1, 64], [0, 1]])), isTrue);
      expect(() => value(r'\begin{pmatrix} 1 & 1 \\ 0 & 1 \end{pmatrix}^{65}'), throwsA(isA<ParseException>()));
      expect(() => value(r'\begin{pmatrix} 1 & 1 \\ 0 & 1 \end{pmatrix}^{1.5}'), throwsA(isA<ParseException>()));
    });
  });

  group('what cannot be worked out', () {
    test('sizes that do not fit are a shape problem, with an example', () {
      expect(problemOf('$a + $wide'), MatrixProblem.shape);
      expect(problemOf('$wide $wide'), MatrixProblem.shape);
      expect(problemOf('\\det $wide'), MatrixProblem.shape);
      expect(problemOf('$a + 1'), MatrixProblem.shape);
      try {
        value('$a + $wide');
        fail('should not work');
      } on MatrixError catch (e) {
        expect(e.tex, contains(r'2 \times 3'));
      }
    });

    test('a matrix with no inverse is singular', () {
      expect(problemOf(r'\begin{pmatrix} 1 & 2 \\ 2 & 4 \end{pmatrix}^{-1}'), MatrixProblem.singular);
    });

    test('a division by zero inside a cell is undefined, not a number', () {
      expect(problemOf(r'\begin{pmatrix} \frac{1}{0} & 1 \\ 1 & 1 \end{pmatrix}'), MatrixProblem.undefined);
    });

    test('malformed matrices are refused when read', () {
      for (final bad in [
        r'\begin{pmatrix} 1 & 2 \\ 3 \end{pmatrix}', // rows of different length
        r'\begin{pmatrix} 5 \end{pmatrix}', // one number
        r'\begin{pmatrix} \end{pmatrix}', // empty
        r'\begin{pmatrix} 1 & 2 & 3 & 4 & 5 & 6 & 7 & 8 & 9 \end{pmatrix}', // too wide
        r'\begin{pmatrix} 1 \\ 2 \\ 3 \\ 4 \\ 5 \\ 6 \\ 7 \\ 8 \\ 9 \end{pmatrix}', // too tall
      ]) {
        expect(() => value(bad), throwsA(isA<ParseException>()), reason: bad);
      }
    });

    test('a stray bracket or an empty line is an error, not a crash', () {
      for (final bad in ['', '(', '$a +', '$a ^', '$a )']) {
        expect(() => value(bad), throwsA(anything), reason: bad);
      }
    });
  });

  group('comparing and writing', () {
    test('numbers within rounding are equal, different sizes never', () {
      expect(matrixEqual(1.0, 1.0 + 1e-10), isTrue);
      expect(matrixEqual(1.0, 1.001), isFalse);
      expect(matrixEqual(Matrix([[1, 2]]), Matrix([[1], [2]])), isFalse);
      expect(matrixEqual(1.0, Matrix([[1, 2]])), isFalse);
      expect(matrixEqual(Matrix([[1, 0], [0, 1]]), const ScaledIdentity(1)), isTrue);
      expect(matrixEqual(Matrix([[1, 0, 0], [0, 1, 0]]), const ScaledIdentity(1)), isFalse);
    });

    test('a value is written as LaTeX', () {
      expect(matrixTex(Matrix([[1, 2], [3, 4]])), r'\begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}');
      expect(matrixTex(const ScaledIdentity(1)), 'I');
      expect(matrixTex(const ScaledIdentity(2)), '2 I');
      expect(matrixTex(3.0), '3');
    });

    test('the letters of an expression are listed once', () {
      final lit = [const MatrixLiteral(r'x & 1 \\ y & x')];
      final e = parseMatrixExpr('${matrixMark(0)} + A', lit, {'A': parseMatrixExpr(matrixMark(0), lit, {})});
      expect(matrixVariables(e).toSet(), containsAll(['x', 'y']));
      expect(matrixVariables(e).where((v) => v == 'x'), hasLength(1));
    });

    test('a name is read from a letter or a bold letter, and from nothing else', () {
      expect(matrixName('A'), 'A');
      expect(matrixName(r' \mathbf{B} '), 'B');
      expect(matrixName(r'\boldsymbol{C}'), 'C');
      expect(matrixName('AB'), isNull);
      expect(matrixName('a'), isNull);
      expect(matrixName(''), isNull);
    });
  });
}
