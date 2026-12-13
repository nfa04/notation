import 'package:flutter_test/flutter_test.dart';
import 'package:notes/algebra/checker.dart';
import 'package:notes/algebra/chemistry.dart';
import 'package:notes/features/feature.dart';

String balanced(String line) {
  final e = parseChemEquation(line)!;
  final c = balancingCoefficients(e);
  expect(c, isNotNull, reason: line);
  return c!.join(',');
}

void main() {
  tearDown(() => chemistryChecking = false);

  group('the parser', () {
    test('groups, hydrates, charges and the arrows', () {
      final fe = parseChemSpecies(r'\mathrm{Fe_2(SO_4)_3}')!;
      expect(fe.atoms, {'Fe': 2, 'S': 3, 'O': 12});
      final cu = parseChemSpecies(r'CuSO_4 \cdot 5H_2O')!;
      expect(cu.atoms, {'Cu': 1, 'S': 1, 'O': 9, 'H': 10});
      expect(parseChemSpecies('CuSO4.5H2O')!.atoms, cu.atoms);
      final so4 = parseChemSpecies(r'SO_4^{2-}')!;
      expect(so4.charge, -2);
      expect(parseChemSpecies(r'Fe^{3+}')!.charge, 3);
      expect(parseChemSpecies('Na^+')!.charge, 1);
      expect(parseChemSpecies(r'[Fe(CN)_6]^{3-}')!.atoms, {'Fe': 1, 'C': 6, 'N': 6});
      expect(parseChemSpecies(r'3\mathrm{H_2O}')!.coefficient, Frac(3));
      expect(parseChemSpecies(r'\frac{1}{2}O_2')!.coefficient, Frac(1, 2));
      for (final arrow in [r'\rightarrow', r'\to', '→', '->', r'\rightleftharpoons', '⇌', '<=>', '=']) {
        final e = parseChemEquation('2H_2 + O_2 $arrow 2H_2O');
        expect(e, isNotNull, reason: arrow);
        expect(e!.left.length, 2);
        expect(e.right.single.coefficient, Frac(2));
      }
      expect(parseChemEquation(r'\ce{2H2 + O2 -> 2H2O}'), isNotNull);
      expect(parseChemEquation('2H₂ + O₂ → 2H₂O'), isNotNull);
      expect(parseChemEquation(r'\mathrm{NaCl_{(aq)}} + \mathrm{AgNO_3}_{(aq)} \rightarrow AgCl(s) + NaNO_3'), isNotNull);
    });

    test('what is not a chemical equation is null, and nothing throws', () {
      for (final t in ['', '+', 'x + 2 = 5', r'F = ma', r'\frac{1}{2} = 0.5', r'x \to 0', 'H = 2', 'Xx_2 -> Y', '2H_2 + -> H', '(H_2O', 'H_2O)', 'H_{', r'\rightarrow', '→ →', r'^{', 'Fe_0', 'C = O', '1/0 H', r'\ce{', 'e^2 + 1 = 3']) {
        expect(() => parseChemEquation(t), returnsNormally, reason: t);
        expect(parseChemEquation(t), isNull, reason: t);
        expect(() => parseChemSpecies(t), returnsNormally, reason: t);
      }
    });
  });

  group('the check', () {
    setUp(() => chemistryChecking = true);

    test('balanced equations are right', () {
      for (final l in [r'2H_2 + O_2 \rightarrow 2H_2O', r'\mathrm{CH_4} + 2O_2 \rightarrow CO_2 + 2H_2O', r'Fe^{3+} + 3e^- \rightarrow Fe', r'Cu^{2+} + 2Cl^- \rightleftharpoons CuCl_2', r'CuSO_4 \cdot 5H_2O \rightarrow CuSO_4 + 5H_2O']) {
        expect(checkLines([l]).single.verdict, Verdict.right, reason: l);
      }
    });

    test('an unbalanced equation says which atoms differ and offers the balanced one', () {
      final c = checkLines([r'H_2 + O_2 \rightarrow H_2O']).single;
      expect(c.verdict, Verdict.wrong);
      expect(c.reason, Reason.chemistry);
      expect(c.isProblem, isTrue);
      expect(c.note, contains('O: 2 left, 1 right'));
      expect(c.note, contains('Molar mass'));
      expect(c.expected, contains(r'2\mathrm{H_{2}} + \mathrm{O_{2}} \rightarrow 2\mathrm{H_{2}O}'));
    });

    test('a charge that does not balance', () {
      final c = checkLines([r'Fe^{3+} + e^- \rightarrow Fe']).single;
      expect(c.verdict, Verdict.wrong);
      expect(c.note, contains('Charge: +2 left, 0 right'));
      expect(checkLines([r'Zn + Cu^{2+} \rightarrow Zn^{2+} + Cu']).single.verdict, Verdict.right);
      expect(checkLines([r'Zn + Cu^{2+} \rightarrow Zn^{+} + Cu']).single.note, contains('Charge'));
    });

    test('molar mass of a lone formula', () {
      final c = checkLines([r'\mathrm{H_2SO_4}']).single;
      expect(c.answer, startsWith('98.07'));
      expect(checkLines(['x']).single.isNothing, isTrue);
    });

    test('molar masses', () {
      expect(parseChemSpecies('H_2O')!.molarMass, closeTo(18.015, 0.001));
      expect(parseChemSpecies('NaCl')!.molarMass, closeTo(58.44, 0.01));
      expect(parseChemSpecies('Ca(OH)_2')!.molarMass, closeTo(74.093, 0.01));
      expect(parseChemSpecies(r'CuSO_4 \cdot 5H_2O')!.molarMass, closeTo(249.68, 0.02));
      expect(parseChemSpecies('C_6H_12O_6')!.molarMass, closeTo(180.156, 0.01));
    });
  });

  group('balancing coefficients', () {
    test('classic equations', () {
      expect(balanced(r'H_2 + O_2 \rightarrow H_2O'), '2,1,2');
      expect(balanced(r'C_3H_8 + O_2 \rightarrow CO_2 + H_2O'), '1,5,3,4');
      expect(balanced(r'Fe + O_2 \rightarrow Fe_2O_3'), '4,3,2');
      expect(balanced(r'N_2 + H_2 \rightarrow NH_3'), '1,3,2');
      expect(balanced(r'KMnO_4 + HCl \rightarrow KCl + MnCl_2 + H_2O + Cl_2'), '2,16,2,2,8,5');
      expect(balanced(r'Al + HCl \rightarrow AlCl_3 + H_2'), '2,6,2,3');
      expect(balanced(r'C_6H_{12}O_6 + O_2 \rightarrow CO_2 + H_2O'), '1,6,6,6');
      expect(balanced(r'Fe^{3+} + Sn^{2+} \rightarrow Fe^{2+} + Sn^{4+}'), '2,1,2,1');
      expect(balanced(r'MnO_4^- + Fe^{2+} + H^+ \rightarrow Mn^{2+} + Fe^{3+} + H_2O'), '1,5,8,1,5,4');
      expect(balanced(r'Cr_2O_7^{2-} + Fe^{2+} + H^+ \rightarrow Cr^{3+} + Fe^{3+} + H_2O'), '1,6,14,2,6,7');
      expect(balanced(r'Al_2(SO_4)_3 + Ca(OH)_2 \rightarrow Al(OH)_3 + CaSO_4'), '1,3,2,3');
      expect(balanced(r'Cu + HNO_3 \rightarrow Cu(NO_3)_2 + NO + H_2O'), '3,8,3,2,4');
    });

    test('nothing for what has no or several solutions', () {
      expect(balancingCoefficients(parseChemEquation(r'H_2 \rightarrow O_2')!), isNull);
      expect(balancingCoefficients(parseChemEquation(r'Fe + O_2 \rightarrow Fe_2O_3 + FeO')!), isNull);
    });
  });

  group('the pack is only for the sciences', () {
    test('off: a chemical equation is left to the maths checker as before', () {
      chemistryChecking = false;
      final c = checkLines([r'H_2 + O_2 \rightarrow H_2O']).single;
      expect(c.reason, isNot(Reason.chemistry));
      expect(c.note, isNull);
      expect(checkLines([r'\mathrm{H_2SO_4}']).single.answer, isNull);
    });

    test('on for the sciences only', () async {
      final values = <String, String>{};
      final f = FeatureSettings((k) async => values[k], (k, v) async => values[k] = v);
      expect(f.chemistry, isFalse);
      await f.apply(FeaturePresets.forAreas({UseArea.maths}), areas: {UseArea.maths});
      expect(f.chemistry, isFalse);
      await f.apply(FeaturePresets.forAreas({UseArea.sciences}), areas: {UseArea.sciences});
      expect(f.chemistry, isTrue);
    });

    test('maths lines are the same with the pack on', () {
      final lines = ['2 + 3 = 5', r'x^2 - 4 = 0', r'(x+2)^2 = x^2 + 4x + 5', r'F = ma', r'x + 2 = 5', r'\frac{d}{dx} x^2 = 2x', r'C = 2 \pi r'];
      chemistryChecking = false;
      final off = checkLines(lines);
      chemistryChecking = true;
      final on = checkLines(lines);
      for (var i = 0; i < lines.length; i++) {
        expect(on[i].verdict, off[i].verdict, reason: lines[i]);
        expect(on[i].reason, off[i].reason, reason: lines[i]);
        expect(on[i].note, isNull, reason: lines[i]);
      }
    });
  });
}
