import '../ai/ai_prompt.dart' show AiPrompt, AiTask;
import 'checker.dart';
import 'expr.dart';
import 'latex_parser.dart';
import '../ink/math_marks.dart' show sameReading;
import '../l10n/language.dart';

/// What kind of change turned the line above into this line, at the smallest place where they differ.
enum SpotKind { sign, number, termsLost, termsAdded, factorLost, factorAdded, power, base, exponent, function, distribute, other }

/// The smallest part of two expressions that differs: [before] is the part in the earlier expression, [after] the part in the later one.
/// [extra] is what is missing or new when a term or factor was lost or added.
class Spot {
  final Expr before, after;
  final SpotKind kind;
  final Expr? extra;

  const Spot(this.before, this.after, this.kind, [this.extra]);
}

/// Whether two expressions are built the same way (sums and products in any order, numbers up to rounding).
bool sameTree(Expr a, Expr b) {
  switch ((a, b)) {
    case (Num x, Num y):
      return (x.v - y.v).abs() < 1e-9;
    case (Sym x, Sym y):
      return x.name == y.name;
    case (Add x, Add y):
      return _sameSet(x.terms, y.terms);
    case (Mul x, Mul y):
      return _sameSet(x.factors, y.factors);
    case (Pow x, Pow y):
      return sameTree(x.base, y.base) && sameTree(x.exp, y.exp);
    case (Fn x, Fn y):
      return x.name == y.name && sameTree(x.arg, y.arg);
    case (Call x, Call y):
      return x.name == y.name && x.args.length == y.args.length && [for (var i = 0; i < x.args.length; i++) sameTree(x.args[i], y.args[i])].every((e) => e);
    case (Series x, Series y):
      return x.sum == y.sum && x.variable == y.variable && sameTree(x.from, y.from) && sameTree(x.to, y.to) && sameTree(x.body, y.body);
    default:
      return false;
  }
}

bool _sameSet(List<Expr> a, List<Expr> b) => a.length == b.length && _leftover(a, b).$1.isEmpty;

/// What is left of [a] and of [b] when the parts that are in both are taken away.
(List<Expr>, List<Expr>) _leftover(List<Expr> a, List<Expr> b) {
  final rest = [...b];
  final onlyA = <Expr>[];
  for (final x in a) {
    final at = rest.indexWhere((y) => sameTree(x, y));
    if (at < 0) {
      onlyA.add(x);
    } else {
      rest.removeAt(at);
    }
  }
  return (onlyA, rest);
}

/// The smallest part where [a] and [b] differ, or null when they are built the same. The parts are nodes of [a] and [b] themselves.
Spot? smallestDifference(Expr a, Expr b) {
  if (sameTree(a, b)) return null;
  switch ((a, b)) {
    case (Add x, Add y):
      final (ra, rb) = _leftover(x.terms, y.terms);
      if (ra.length == 1 && rb.length == 1) return smallestDifference(ra.single, rb.single) ?? _classify(a, b);
      if (rb.isEmpty) return Spot(a, b, SpotKind.termsLost, add(ra));
      if (ra.isEmpty) return Spot(a, b, SpotKind.termsAdded, add(rb));
      return Spot(a, b, SpotKind.other);
    case (Mul x, Mul y):
      final (ra, rb) = _leftover(x.factors, y.factors);
      if (ra.length == 1 && rb.length == 1) return smallestDifference(ra.single, rb.single) ?? _classify(a, b);
      if (rb.isEmpty) return Spot(a, b, SpotKind.factorLost, mul(ra));
      if (ra.isEmpty) return Spot(a, b, SpotKind.factorAdded, mul(rb));
      return Spot(a, b, SpotKind.other);
    case (Pow x, Pow y):
      if (sameTree(x.base, y.base)) return Spot(x.exp, y.exp, SpotKind.exponent);
      if (sameTree(x.exp, y.exp)) return smallestDifference(x.base, y.base) ?? _classify(a, b);
      return Spot(a, b, SpotKind.power);
    case (Fn x, Fn y):
      if (x.name != y.name) return Spot(a, b, SpotKind.function);
      return smallestDifference(x.arg, y.arg) ?? _classify(a, b);
    default:
      return _classify(a, b);
  }
}

Spot _classify(Expr a, Expr b) {
  if (sameTree(neg(a), b)) return Spot(a, b, SpotKind.sign);
  if (a is Mul && b is Add && a.factors.any((f) => f is Add)) return Spot(a, b, SpotKind.distribute);
  if (a is Add && a.terms.any((t) => sameTree(t, b)) ) return Spot(a, b, SpotKind.termsLost, add([for (final t in a.terms) if (!sameTree(t, b)) t]));
  if (b is Add && b.terms.any((t) => sameTree(t, a))) return Spot(a, b, SpotKind.termsAdded, add([for (final t in b.terms) if (!sameTree(t, a)) t]));
  if (a is Mul && a.factors.any((t) => sameTree(t, b))) return Spot(a, b, SpotKind.factorLost, mul([for (final t in a.factors) if (!sameTree(t, b)) t]));
  if (b is Mul && b.factors.any((t) => sameTree(t, a))) return Spot(a, b, SpotKind.factorAdded, mul([for (final t in b.factors) if (!sameTree(t, a)) t]));
  if (a is Num && b is Num) return Spot(a, b, SpotKind.number);
  if (a is Pow && b is Pow) return Spot(a, b, SpotKind.power);
  if (a is Fn && b is Fn) return Spot(a, b, SpotKind.function);
  return Spot(a, b, SpotKind.other);
}

/// [root] with the node [target] (found by identity) put in place of by [with].
Expr replaceNode(Expr root, Expr target, Expr with_) {
  Expr go(Expr e) {
    if (identical(e, target)) return with_;
    return switch (e) {
      Add a => add([for (final t in a.terms) go(t)]),
      Mul m => mul([for (final t in m.factors) go(t)]),
      Pow p => pow(go(p.base), go(p.exp)),
      Fn f => Fn(f.name, go(f.arg)),
      _ => e,
    };
  }

  return go(root);
}

/// A number in plain words: a whole number, a small fraction (`3/4`) or a decimal rounded to four places.
String plainNumber(double v) {
  if (!v.isFinite) return '$v';
  final r = ratOf(v);
  if (r != null && r.$2 <= 100) return r.$2 == 1 ? '${r.$1}' : '${r.$1}/${r.$2}';
  return v.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');
}

String _where(Map<String, double> at) => at.entries.map((e) => '${e.key} = ${plainNumber(e.value)}').join(', ');

/// Which of the two expressions of a pair a spot was found in.
enum _Side { left, right, whole }

/// The two expressions that were compared, with the line pieces they came from.
class _Pair {
  final Expr before, after;
  final _Side side;
  final Spot spot;

  const _Pair(this.before, this.after, this.side, this.spot);
}

/// A formula to show with a text: [label] says what it is, [tex] is the LaTeX.
typedef HintFormula = ({String label, String tex});

/// One step of a hint or of an explanation.
class HintStep {
  final String text;
  final List<HintFormula> formulas;

  /// Whether it is the corrected line (the last level, when it could be worked out).
  final bool corrected;

  const HintStep(this.text, [this.formulas = const [], this.corrected = false]);
}

/// Words about where a mistake is, built from what the checker found (see [LineCheck.evidence]) and from the two lines: no model is
/// asked. [above] is the line above (null for the first line), [line] the line that was marked, [number] its place in the solution (1-based).
class MathHelp {
  final String? above;
  final String line;
  final LineCheck check;
  final int number;

  MathHelp({required this.above, required this.line, required this.check, this.number = 1}) {
    _pair = _findPair();
  }

  late final _Pair? _pair;

  /// The smallest part that differs, when the lines could be compared.
  Spot? get spot => _pair?.spot;

  bool get _fromStep => above != null && switch (check.reason) {
        Reason.step || Reason.notSolution || Reason.notImplied || Reason.lostSolution || Reason.extraSolution || Reason.setDiffers => true,
        _ => false,
      };

  List<Expr>? _parse(List<String> parts) {
    try {
      return [for (final p in parts) parseExpression(p)];
    } catch (_) {
      return null;
    }
  }

  _Pair? _findPair() {
    final now = sidesOf(line);
    if (now == null) return null;
    final nowE = _parse(now.parts);
    if (nowE == null) return null;
    final prev = above == null ? null : sidesOf(above!);
    final prevE = prev == null ? null : _parse(prev.parts);
    if (now.lead && prevE != null) {
      final s = smallestDifference(prevE.last, nowE.first);
      return s == null ? null : _Pair(prevE.last, nowE.first, _Side.whole, s);
    }
    if (_fromStep && prevE != null && prevE.length == 2 && nowE.length == 2) {
      final l = smallestDifference(prevE[0], nowE[0]), r = smallestDifference(prevE[1], nowE[1]);
      if (l != null && (r == null || _size(l.before) + _size(l.after) <= _size(r.before) + _size(r.after))) return _Pair(prevE[0], nowE[0], _Side.left, l);
      if (r != null) return _Pair(prevE[1], nowE[1], _Side.right, r);
      return null;
    }
    // a line against itself: the first pair of neighbours that is not the same where the checker tried them
    for (var k = 0; k + 1 < nowE.length; k++) {
      final at = check.evidence?.at;
      if (at != null && check.evidence != null) {
        try {
          final x = evaluate(nowE[k], at), y = evaluate(nowE[k + 1], at);
          if ((x - check.evidence!.left).abs() > 1e-6 * (1 + x.abs()) || (y - check.evidence!.right).abs() > 1e-6 * (1 + y.abs())) continue;
        } catch (_) {
          continue;
        }
      }
      final s = smallestDifference(nowE[k], nowE[k + 1]);
      if (s != null) return _Pair(nowE[k], nowE[k + 1], _Side.whole, s);
    }
    return null;
  }

  static int _size(Expr e) => switch (e) {
        Add a => 1 + a.terms.fold(0, (t, x) => t + _size(x)),
        Mul m => 1 + m.factors.fold(0, (t, x) => t + _size(x)),
        Pow p => 1 + _size(p.base) + _size(p.exp),
        Fn f => 1 + _size(f.arg),
        _ => 1,
      };

  String _tex(Expr e) {
    try {
      return latexOf(e);
    } catch (_) {
      return '?';
    }
  }

  // ---- why is it wrong ----

  /// The sentences that tell why the line is wrong: where, what kind of mistake, and an example with numbers.
  List<HintStep> explanation() {
    final out = <HintStep>[];
    final c = check;
    out.add(HintStep(_fromStep || (above != null && c.reason == Reason.step)
        ? tr('The step from line {a} to line {b} is wrong.', {'a': number - 1, 'b': number})
        : tr('Line {n} is wrong.', {'n': number})));
    out.add(HintStep(_reasonText(c.reason)));
    final s = spot;
    if (s != null) out.add(_spotText(s, short: false));
    final e = c.evidence;
    if (e != null && e.solves != 0) {
      final at = _where(e.at);
      out.add(HintStep(e.solves == 1
          ? tr('{at} solves the line above, but not this line: here this line gives {y} where the line above gives 0.', {'at': at, 'y': plainNumber(e.right)})
          : tr('{at} solves this line, but not the line above: there the line above gives {x} instead of 0.', {'at': at, 'x': plainNumber(e.left)})));
    } else if (e != null) {
      final own = !_fromStep && c.reason != Reason.step;
      final String text;
      if (e.at.isEmpty) {
        text = own
            ? tr('The left side works out to {x}, the right side to {y}.', {'x': plainNumber(e.left), 'y': plainNumber(e.right)})
            : tr('The line above gives {x}, this line gives {y}.', {'x': plainNumber(e.left), 'y': plainNumber(e.right)});
      } else {
        text = own
            ? tr('For {at} the left side gives {x}, the right side gives {y}.', {'at': _where(e.at), 'x': plainNumber(e.left), 'y': plainNumber(e.right)})
            : tr('For {at} the line above gives {x}, this line gives {y}.', {'at': _where(e.at), 'x': plainNumber(e.left), 'y': plainNumber(e.right)});
      }
      out.add(HintStep(text));
    } else if (c.counter != null) {
      out.add(HintStep(tr('For example:'), [(label: '', tex: c.counter!)]));
    }
    return out;
  }

  String _reasonText(Reason? r) => switch (r) {
        Reason.arithmetic => tr('The calculation does not work out: the two numbers are not equal.'),
        Reason.identity => tr('The two sides are not the same expression: put in numbers and they come apart.'),
        Reason.step => tr('This line is not the same as the line above: they give different values.'),
        Reason.derivative => tr('This is not the derivative of the expression.'),
        Reason.integral => tr('Differentiating this does not give back what was integrated.'),
        Reason.limit => tr('The value does not match the limit.'),
        Reason.notSolution => tr('This does not solve the line above.'),
        Reason.lostSolution => tr('A solution of the line above is lost in this step.'),
        Reason.extraSolution => tr('This step lets in a solution the line above did not have.'),
        Reason.notImplied => tr('This does not follow from the line above: it does not hold for every solution of it.'),
        Reason.order => tr('This inequality is not true for the numbers in it.'),
        Reason.setDiffers => tr('The two inequalities do not have the same solutions. Often a sign did not turn around when multiplying or dividing by a negative number.'),
        Reason.matrix => tr('The matrices are not equal.'),
        Reason.shape => tr('The sizes of the matrices do not fit: for a product, the first one needs as many columns as the second has rows; for a sum, both need the same size.'),
        Reason.singular => tr('This matrix has no inverse because its determinant is 0.'),
        Reason.congruence => tr('The two numbers do not leave the same remainder.'),
        Reason.notEquivalent => tr('The two formulas are not equivalent: in some row of the truth table they differ.'),
        Reason.units => tr('The units do not fit together.'),
        Reason.chemistry => tr('The equation is not balanced: the atoms or the charge differ between the two sides.'),
        null => tr('This line does not agree with the one before.'),
      };

  HintStep _spotText(Spot s, {required bool short}) {
    final b = _tex(s.before), a = _tex(s.after);
    final formulas = <HintFormula>[(label: tr('Before:'), tex: b), (label: tr('Now:'), tex: a)];
    final extra = s.extra == null ? '' : _tex(s.extra!);
    final text = switch (s.kind) {
      SpotKind.sign => tr('A sign looks wrong: the part below changed its sign.'),
      SpotKind.number => tr('A number changed where it should not have.'),
      SpotKind.termsLost => tr('A term seems to be missing: {t}.', {'t': extra}),
      SpotKind.termsAdded => tr('A term was added that was not there before: {t}.', {'t': extra}),
      SpotKind.factorLost => tr('A factor seems to have been dropped: {t}.', {'t': extra}),
      SpotKind.factorAdded => tr('A factor was added that was not there before: {t}.', {'t': extra}),
      SpotKind.power => tr('A power was changed.'),
      SpotKind.base => tr('The base of a power was changed.'),
      SpotKind.exponent => tr('The exponent of a power was changed.'),
      SpotKind.function => tr('A function was changed.'),
      SpotKind.distribute => tr('A bracket was multiplied out, but not every term got the factor.'),
      SpotKind.other => tr('This part changed.'),
    };
    return HintStep(text, formulas);
  }

  /// What the checker found, in words (the explanation without its formulas): all that is sent to the assistant besides the two lines.
  String finding() => explanation().map((s) => s.text).join(' ');

  /// The request to the assistant for a Socratic hint ([AiTask.mathHint]): the two lines (as LaTeX) and [finding] only, nothing else of the
  /// student's work.
  AiPrompt aiPrompt({String language = 'en'}) =>
      AiTask.mathHint.template.fill({'previous': above ?? '', 'line': line, 'finding': finding(), 'language': language}, exact: true);

  // ---- hints ----

  /// The hint of [level] (1 to 3): where to look, what kind of rule applies, and the corrected line (or the two lines side by side).
  HintStep hint(int level) => switch (level) {
        1 => _where1(),
        2 => _rule2(),
        _ => _answer3(),
      };

  HintStep _where1() {
    final p = _pair;
    if (p == null) {
      return HintStep(above == null ? tr('Look at the numbers and signs in line {n} again.', {'n': number}) : tr('Compare line {n} with the line above it, part by part.', {'n': number}));
    }
    final where = switch (p.side) {
      _Side.left => tr('Look at the left side of the equation.'),
      _Side.right => tr('Look at the right side of the equation.'),
      _Side.whole => _fromStep ? tr('Look at what changed from the line above.') : tr('Compare the two sides of the line.'),
    };
    return HintStep(where, [(label: tr('Before:'), tex: _tex(p.spot.before)), (label: tr('Now:'), tex: _tex(p.spot.after))]);
  }

  HintStep _rule2() {
    final move = _equationMove();
    if (move != null) return HintStep(move.$1);
    final p = _pair;
    final byReason = switch (check.reason) {
      Reason.setDiffers || Reason.order => tr('Check the direction of the inequality sign: it turns around when you multiply or divide by a negative number.'),
      Reason.shape => tr('Check the sizes (rows by columns) of the matrices before multiplying or adding them.'),
      Reason.singular => tr('Work out the determinant: an inverse exists only when it is not 0.'),
      Reason.derivative => tr('Check which differentiation rule applies: the power, product, quotient or chain rule.'),
      Reason.integral => tr('Differentiate your result: you should get back the expression you integrated.'),
      Reason.limit => tr('Check what happens to each part when the variable goes to the limit.'),
      Reason.lostSolution => tr('Dividing by something that can be 0 loses the solutions where it is 0.'),
      Reason.extraSolution => tr('Squaring both sides can let in solutions that the original does not have: check each one in it.'),
      Reason.congruence => tr('Check the remainder after dividing by the modulus.'),
      Reason.notEquivalent => tr('Check the laws of logic (De Morgan, distribution) one at a time on the part that changed.'),
      Reason.units => tr('Write the units out and check that both sides end up with the same ones.'),
      Reason.chemistry => tr('Count the atoms of each element on both sides, and the charge, and change the coefficients (not the formulas) until they match.'),
      Reason.arithmetic => tr('Do the calculation again step by step, in the order of operations.'),
      _ => null,
    };
    final s = p?.spot;
    if (s != null) {
      final bySpot = switch (s.kind) {
        SpotKind.sign => tr('Check the sign of this part: a minus in front of a bracket changes every sign inside it.'),
        SpotKind.number => tr('Check this number again: do the calculation once more.'),
        SpotKind.termsLost => tr('Check that no term got lost on the way: every term of the line above must be somewhere in this line.'),
        SpotKind.termsAdded => tr('Check where the new term comes from.'),
        SpotKind.factorLost => tr('A factor that multiplies a bracket must multiply every term in it: check that none was dropped.'),
        SpotKind.factorAdded => tr('Check where the new factor comes from.'),
        SpotKind.power || SpotKind.exponent => tr('Check the power rule: (a^m)^n = a^(m·n), a^m · a^n = a^(m+n), and (a + b)^2 is not a^2 + b^2.'),
        SpotKind.base => tr('Check the base of the power.'),
        SpotKind.function => tr('Check the rule for this function.'),
        SpotKind.distribute => tr('Distribute the factor to every term in the bracket.'),
        SpotKind.other => null,
      };
      if (bySpot != null) return HintStep(bySpot);
    }
    return HintStep(byReason ?? tr('Do this step again slowly and check each operation.'));
  }

  /// When two equation lines differ because the sides were not treated alike: what the mistake is (and a corrected right/left side), or null.
  (String, String?)? _equationMove() {
    final before = above == null ? null : sidesOf(above!), now = sidesOf(line);
    if (before == null || now == null || now.lead || before.lead || before.parts.length != 2 || now.parts.length != 2) return null;
    final b = _parse(before.parts), n = _parse(now.parts);
    if (b == null || n == null) return null;
    final vars = {...freeVariables(b[0]), ...freeVariables(b[1]), ...freeVariables(n[0]), ...freeVariables(n[1])}.toList();
    final points = [
      for (var i = 0; i < 5; i++) {for (var j = 0; j < vars.length; j++) vars[j]: 0.7 + 0.9 * i + 0.31 * j}
    ];
    List<double>? values(Expr e) {
      final out = <double>[];
      for (final p in points) {
        final v = evaluate(e, p);
        if (!v.isFinite) return null;
        out.add(v);
      }
      return out;
    }

    final l1 = values(b[0]), r1 = values(b[1]), l2 = values(n[0]), r2 = values(n[1]);
    if (l1 == null || r1 == null || l2 == null || r2 == null) return null;
    bool all(bool Function(int) f) => List.generate(points.length, f).every((x) => x);
    bool near(double x, double y) => (x - y).abs() <= 1e-7 * (1 + x.abs() + y.abs());
    final pl = [for (var i = 0; i < points.length; i++) l2[i] - l1[i]], pr = [for (var i = 0; i < points.length; i++) r2[i] - r1[i]];
    if (all((i) => !near(pl[i], 0) || !near(pr[i], 0))) {
      if (all((i) => near(pl[i], -pr[i])) && pl.any((x) => !near(x, 0))) return (tr('When a term moves to the other side of the equals sign, its sign changes. Check the sign of the term that moved.'), null);
      if (all((i) => near(pl[i], 0))) return (tr('Only the right side changed. What you do to one side of an equation you must do to the other side as well.'), null);
      if (all((i) => near(pr[i], 0))) return (tr('Only the left side changed. What you do to one side of an equation you must do to the other side as well.'), null);
    }
    // multiplied or divided by something
    final kl = [for (var i = 0; i < points.length; i++) l1[i].abs() > 1e-9 ? l2[i] / l1[i] : double.nan], kr = [for (var i = 0; i < points.length; i++) r1[i].abs() > 1e-9 ? r2[i] / r1[i] : double.nan];
    if (kl.every((x) => x.isFinite) && kr.every((x) => x.isFinite) && all((i) => near(kl[i], kl[0])) && all((i) => near(kr[i], kr[0])) && !near(kl[0], kr[0])) {
      if (near(kl[0], 1)) return (tr('Only the right side was multiplied or divided. Do the same to the left side as well.'), null);
      if (near(kr[0], 1)) return (tr('Only the left side was multiplied or divided. Do the same to the right side as well.'), null);
      if (near(kl[0] * kr[0], 1)) return (tr('One side was multiplied and the other divided. Do the same, by the same number, to both sides.'), null);
      return (tr('The two sides were not multiplied or divided by the same number.'), null);
    }
    return null;
  }

  HintStep _answer3() {
    final fixed = correctedLine();
    if (fixed != null) return HintStep(tr('A line that follows from the one above:'), [(label: '', tex: fixed)], true);
    final p = _pair;
    final formulas = <HintFormula>[
      if (above != null) (label: tr('The line above:'), tex: above!),
      (label: tr('This line:'), tex: line),
      if (p != null) (label: tr('The part that differs, before:'), tex: _tex(p.spot.before)),
      if (p != null) (label: tr('and now:'), tex: _tex(p.spot.after)),
    ];
    return HintStep(tr('I cannot work out the right line for certain. Here are the two lines side by side:'), formulas);
  }

  bool _works(List<String?> lines) {
    final v = checkLines(lines).last.verdict;
    return v == Verdict.right || v == Verdict.rounded;
  }

  /// A corrected version of the line that the checker agrees with, when one can be worked out for certain; else null.
  String? correctedLine() {
    final candidates = <String>[];
    final now = sidesOf(line);
    final prev = above == null ? null : sidesOf(above!);
    final nowE = now == null ? null : _parse(now.parts);
    final prevE = prev == null ? null : _parse(prev.parts);
    if (nowE != null) {
      if (_fromStep && prevE != null && !now!.lead && prevE.length == 2 && nowE.length == 2 && !prev!.lead) {
        // do to the other side what the first side shows was done
        Expr? constantChange(Expr from, Expr to, {bool times = false}) {
          final vars = {...freeVariables(from), ...freeVariables(to)}.toList();
          double? first;
          for (var i = 0; i < 4; i++) {
            final p = {for (var j = 0; j < vars.length; j++) vars[j]: 0.7 + 0.9 * i + 0.31 * j};
            final x = evaluate(from, p), y = evaluate(to, p);
            if (!x.isFinite || !y.isFinite) return null;
            if (times && x.abs() < 1e-9) return null;
            final d = times ? y / x : y - x;
            first ??= d;
            if ((d - first).abs() > 1e-7 * (1 + d.abs())) return null;
          }
          return first == null ? null : Num(first);
        }

        final dl = constantChange(prevE[0], nowE[0]), dr = constantChange(prevE[1], nowE[1]);
        final kl = constantChange(prevE[0], nowE[0], times: true), kr = constantChange(prevE[1], nowE[1], times: true);
        if (dl != null && dr != null) candidates.add('${_tex(nowE[0])} = ${_tex(add([prevE[1], dl]))}');
        if (dl != null && dr != null) candidates.add('${_tex(add([prevE[0], dr]))} = ${_tex(nowE[1])}');
        if (kl != null && kr != null) candidates.add('${_tex(nowE[0])} = ${_tex(mul([kl, prevE[1]]))}');
        if (kl != null && kr != null) candidates.add('${_tex(mul([kr, prevE[0]]))} = ${_tex(nowE[1])}');
      }
      final p = _pair;
      if (p != null && (_fromStep || now!.lead)) {
        final lead = now!.lead;
        String join(List<Expr> parts) => lead ? '= ${_tex(parts.single)}' : parts.map(_tex).join(' = ');
        // flip the sign of the part that differs
        if (p.spot.kind == SpotKind.sign) {
          final f = neg(p.spot.after);
          final replaced = p.side == _Side.right ? [nowE[0], replaceNode(nowE[1], p.spot.after, f)] : [replaceNode(nowE[0], p.spot.after, f), ...nowE.skip(1)];
          if (lead || nowE.length == 2) candidates.add(join(lead ? [replaced.first] : replaced));
        }
      }
      // a line against itself: the right side as the checker works it out
      if (!_fromStep && check.expected != null && nowE.length >= 2 && !now!.lead && now.parts.length == 2 && check.reason == Reason.identity) {
        candidates.add('${now.parts[0]} = ${check.expected}');
      }
    }
    for (final cand in candidates) {
      if (sameReading(cand, line) || above != null && sameReading(cand, above!)) continue;
      try {
        if (_works([if (above != null) above, cand])) return cand;
      } catch (_) {}
    }
    return null;
  }
}
