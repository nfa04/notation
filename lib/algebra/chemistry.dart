import '../l10n/language.dart';
import 'checker.dart' show LineCheck, Reason, Verdict;

/// Whether lines that are chemical equations are checked (atoms and charge on both sides). Switched on only while the person uses the app
/// for the sciences (see `UseArea.sciences`); off, [checkChemistry] is never asked and the maths checker reads every line as it always did.
bool chemistryChecking = false;

/// Standard atomic weights (g/mol, IUPAC abridged values; for elements without a stable isotope the mass number of the longest-lived one).
const Map<String, double> atomicWeights = {
  'H': 1.008, 'He': 4.0026, 'Li': 6.94, 'Be': 9.0122, 'B': 10.81, 'C': 12.011, 'N': 14.007, 'O': 15.999, 'F': 18.998, 'Ne': 20.180,
  'Na': 22.990, 'Mg': 24.305, 'Al': 26.982, 'Si': 28.085, 'P': 30.974, 'S': 32.06, 'Cl': 35.45, 'Ar': 39.95, 'K': 39.098, 'Ca': 40.078,
  'Sc': 44.956, 'Ti': 47.867, 'V': 50.942, 'Cr': 51.996, 'Mn': 54.938, 'Fe': 55.845, 'Co': 58.933, 'Ni': 58.693, 'Cu': 63.546, 'Zn': 65.38,
  'Ga': 69.723, 'Ge': 72.630, 'As': 74.922, 'Se': 78.971, 'Br': 79.904, 'Kr': 83.798, 'Rb': 85.468, 'Sr': 87.62, 'Y': 88.906, 'Zr': 91.224,
  'Nb': 92.906, 'Mo': 95.95, 'Tc': 98.0, 'Ru': 101.07, 'Rh': 102.91, 'Pd': 106.42, 'Ag': 107.87, 'Cd': 112.41, 'In': 114.82, 'Sn': 118.71,
  'Sb': 121.76, 'Te': 127.60, 'I': 126.90, 'Xe': 131.29, 'Cs': 132.91, 'Ba': 137.33, 'La': 138.91, 'Ce': 140.12, 'Pr': 140.91, 'Nd': 144.24,
  'Pm': 145.0, 'Sm': 150.36, 'Eu': 151.96, 'Gd': 157.25, 'Tb': 158.93, 'Dy': 162.50, 'Ho': 164.93, 'Er': 167.26, 'Tm': 168.93, 'Yb': 173.05,
  'Lu': 174.97, 'Hf': 178.49, 'Ta': 180.95, 'W': 183.84, 'Re': 186.21, 'Os': 190.23, 'Ir': 192.22, 'Pt': 195.08, 'Au': 196.97, 'Hg': 200.59,
  'Tl': 204.38, 'Pb': 207.2, 'Bi': 208.98, 'Po': 209.0, 'At': 210.0, 'Rn': 222.0, 'Fr': 223.0, 'Ra': 226.0, 'Ac': 227.0, 'Th': 232.04,
  'Pa': 231.04, 'U': 238.03, 'Np': 237.0, 'Pu': 244.0, 'Am': 243.0, 'Cm': 247.0, 'Bk': 247.0, 'Cf': 251.0, 'Es': 252.0, 'Fm': 257.0,
  'Md': 258.0, 'No': 259.0, 'Lr': 266.0, 'Rf': 267.0, 'Db': 268.0, 'Sg': 269.0, 'Bh': 270.0, 'Hs': 277.0, 'Mt': 278.0, 'Ds': 281.0,
  'Rg': 282.0, 'Cn': 285.0, 'Nh': 286.0, 'Fl': 289.0, 'Mc': 290.0, 'Lv': 293.0, 'Ts': 294.0, 'Og': 294.0,
};

int _gcd(int a, int b) {
  a = a.abs();
  b = b.abs();
  while (b != 0) {
    final t = a % b;
    a = b;
    b = t;
  }
  return a;
}

/// A fraction (a coefficient such as `1/2`, or an amount of atoms worked out from one).
class Frac {
  final int n, d;
  const Frac._(this.n, this.d);
  factory Frac(int n, [int d = 1]) {
    if (d < 0) {
      n = -n;
      d = -d;
    }
    final g = _gcd(n, d);
    return g <= 1 ? Frac._(n, d) : Frac._(n ~/ g, d ~/ g);
  }
  static const zero = Frac._(0, 1), one = Frac._(1, 1);
  Frac operator +(Frac o) => Frac(n * o.d + o.n * d, d * o.d);
  Frac operator -(Frac o) => Frac(n * o.d - o.n * d, d * o.d);
  Frac operator *(Frac o) => Frac(n * o.n, d * o.d);
  Frac operator /(Frac o) => Frac(n * o.d, d * o.n);
  bool get isZero => n == 0;
  @override
  bool operator ==(Object other) => other is Frac && other.n == n && other.d == d;
  @override
  int get hashCode => Object.hash(n, d);
  double get value => n / d;
  @override
  String toString() => d == 1 ? '$n' : '$n/$d';
}

/// One substance of an equation: how many (the coefficient written, 1 when none), its atoms and its charge.
class ChemSpecies {
  /// The formula as cleaned (`Fe2(SO4)3·5H2O`), without coefficient and charge.
  final String formula;
  final Frac coefficient;
  final Map<String, int> atoms;
  final int charge;
  final bool electron;
  const ChemSpecies(this.formula, this.coefficient, this.atoms, this.charge, {this.electron = false});

  /// The same substance with another coefficient.
  ChemSpecies withCoefficient(Frac c) => ChemSpecies(formula, c, atoms, charge, electron: electron);

  /// LaTeX (`2\mathrm{H_{2}O}`, `\mathrm{SO_{4}^{2-}}`).
  String get tex {
    final c = coefficient == Frac.one ? '' : (coefficient.d == 1 ? '${coefficient.n}' : '\\frac{${coefficient.n}}{${coefficient.d}}');
    if (electron) return '$c\\mathrm{e^{-}}';
    final f = formula.replaceAllMapped(RegExp(r'([A-Za-z\)\]])(\d+)'), (m) => '${m[1]}_{${m[2]}}').replaceAll('·', '\\cdot ');
    final ch = charge == 0 ? '' : '^{${_chargeText(charge)}}';
    return '$c\\mathrm{$f$ch}';
  }

  /// The mass of one mole, in g/mol (0 for an electron).
  double get molarMass => molarMassOf(atoms);
}

String _chargeText(int c) => c == 0 ? '' : (c.abs() == 1 ? (c > 0 ? '+' : '-') : '${c.abs()}${c > 0 ? '+' : '-'}');

/// The mass of one mole of a substance with these [atoms].
double molarMassOf(Map<String, int> atoms) {
  var m = 0.0;
  for (final e in atoms.entries) {
    m += (atomicWeights[e.key] ?? 0) * e.value;
  }
  return m;
}

/// A chemical equation: what goes in, what comes out.
class ChemEquation {
  final List<ChemSpecies> left, right;

  /// `→`, `⇌` or `=`.
  final String arrow;
  const ChemEquation(this.left, this.right, this.arrow);

  String get tex => '${left.map((s) => s.tex).join(' + ')} ${arrow == '⇌' ? '\\rightleftharpoons' : arrow == '=' ? '=' : '\\rightarrow'} ${right.map((s) => s.tex).join(' + ')}';
}

/// The substance written as [text] (a formula with optional charge, such as `\mathrm{Fe_2O_3}`, `SO_4^{2-}` or `CuSO_4 \cdot 5H_2O`, and
/// optional coefficient), null when it is not one.
ChemSpecies? parseChemSpecies(String text) {
  try {
    return _species(_normalise(text));
  } catch (_) {
    return null;
  }
}

/// The equation written as [text] (LaTeX, or plain text with `->`, `<=>`, `→`, `⇌` or `=`), null when it is not a chemical equation.
/// An `=` alone counts only when it is plainly about substances (more than one on a side, or a subscript), so that `x + 2 = 5` and
/// `F = ma` are not.
ChemEquation? parseChemEquation(String text) {
  try {
    var s = _normalise(text);
    s = s.replaceAll(RegExp(r'[.,;:]+$'), '').trim();
    String arrow;
    List<String> sides;
    final arrows = RegExp('[→⇌]').allMatches(s).toList();
    if (arrows.length > 1) return null;
    if (arrows.length == 1) {
      arrow = arrows.first[0]!;
      sides = s.split(arrow);
    } else {
      sides = s.split('=');
      arrow = '=';
    }
    if (sides.length != 2) return null;
    final l = _side(sides[0]), r = _side(sides[1]);
    if (l == null || r == null) return null;
    if (arrow == '=' && l.length < 2 && r.length < 2 && ![...l, ...r].any((x) => x.atoms.values.any((n) => n > 1) || x.charge != 0)) return null;
    return ChemEquation(l, r, arrow);
  } catch (_) {
    return null;
  }
}

List<ChemSpecies>? _side(String s) {
  final parts = <String>[];
  var depth = 0, from = 0;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == '(' || c == '[') depth++;
    if (c == ')' || c == ']') depth--;
    if (depth < 0) return null;
    if (c == '+' && depth == 0) {
      parts.add(s.substring(from, i));
      from = i + 1;
    }
  }
  if (depth != 0) return null;
  parts.add(s.substring(from));
  final out = <ChemSpecies>[];
  for (final p in parts) {
    final sp = _species(p);
    if (sp == null) return null;
    out.add(sp);
  }
  return out;
}

String _normalise(String raw) {
  var s = raw;
  const subs = {'₀': '0', '₁': '1', '₂': '2', '₃': '3', '₄': '4', '₅': '5', '₆': '6', '₇': '7', '₈': '8', '₉': '9'};
  subs.forEach((k, v) => s = s.replaceAll(k, v));
  const sups = {'⁰': '0', '¹': '1', '²': '2', '³': '3', '⁴': '4', '⁵': '5', '⁶': '6', '⁷': '7', '⁸': '8', '⁹': '9', '⁺': '+', '⁻': '-'};
  s = s.replaceAllMapped(RegExp('[⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻]+'), (m) => '^[${m[0]!.split('').map((c) => sups[c]).join()}]');
  s = s.replaceAll('−', '-').replaceAll('–', '-').replaceAll(r'$', '');
  s = s.replaceAll(RegExp(r'\\(?:(?:left|right|quad|qquad|displaystyle)(?![A-Za-z])|,|;|:|!)|\\ |~'), ' ');
  // arrows, with what is written over or under them dropped
  s = s.replaceAll(RegExp(r'\\x(?:long)?(?:right|rightleft)arrow(?:\[[^\]]*\])?\s*\{[^{}]*\}'), '→');
  s = s.replaceAllMapped(RegExp(r'\\(?:overset|stackrel|underset)\s*\{[^{}]*\}\s*\{(\\[A-Za-z]+)\}'), (m) => m[1]!);
  s = s.replaceAll(RegExp(r'\\(?:rightleftharpoons|leftrightharpoons|rightleftarrows|leftrightarrow|longleftrightarrow|Leftrightarrow)(?![A-Za-z])|<=>|<->|⇄|↔|⟷'), '⇌');
  s = s.replaceAll(RegExp(r'\\(?:long)?rightarrow(?![A-Za-z])|\\to(?![A-Za-z])|-->|->|⟶'), '→');
  s = s.replaceAll(RegExp(r'\\(?:uparrow|downarrow|Delta|triangle)(?![A-Za-z])|[↑↓]'), ' ');
  s = s.replaceAll(RegExp(r'\\(?:cdot|bullet|times)(?![A-Za-z])|[•∙⋅*]'), '·');
  s = s.replaceAllMapped(RegExp(r'\\frac\s*\{(\d+)\}\s*\{(\d+)\}'), (m) => '${m[1]}/${m[2]}');
  s = s.replaceAll(RegExp(r'\\(?:mathrm|text|textrm|mathit|mathbf|mathsf|rm|ce|operatorname)(?![A-Za-z])'), '');
  // sub- and superscripts in braces
  for (var i = 0; i < 4; i++) {
    s = s.replaceAllMapped(RegExp(r'_\s*\{([^{}]*)\}'), (m) => m[1]!);
    s = s.replaceAllMapped(RegExp(r'\^\s*\{([^{}]*)\}'), (m) => '^[${m[1]!.replaceAll(' ', '')}]');
  }
  s = s.replaceAll(RegExp(r'[{}]'), '');
  s = s.replaceAll('_', '');
  s = s.replaceAll(RegExp(r'\(\s*(?:s|l|g|aq|cr)\s*\)'), '');
  s = s.replaceAllMapped(RegExp(r'\^(\d*[+\-]+|[+\-]+\d*)'), (m) => '^[${m[1]}]');
  // a superscript of digits only is a mass number (`^{14}C`)
  s = s.replaceAll(RegExp(r'\^\[\d+\]'), '');
  return s.trim();
}

ChemSpecies? _species(String raw) {
  var s = raw.replaceAll(RegExp(r'\s+'), '');
  if (s.isEmpty) return null;
  var coefficient = Frac.one;
  final cm = RegExp(r'^(\d+/\d+|\d+\.\d+|\d+)').firstMatch(s);
  if (cm != null) {
    final c = cm[0]!;
    if (c.contains('/')) {
      final p = c.split('/');
      final d = int.parse(p[1]);
      if (d == 0) return null;
      coefficient = Frac(int.parse(p[0]), d);
    } else if (c.contains('.')) {
      final p = c.split('.');
      if (p[1].length > 3) return null;
      var den = 1;
      for (var i = 0; i < p[1].length; i++) {
        den *= 10;
      }
      coefficient = Frac(int.parse(p[0]) * den + int.parse(p[1]), den);
    } else {
      coefficient = Frac(int.parse(c));
    }
    if (coefficient.isZero) return null;
    s = s.substring(c.length);
  }
  var charge = 0;
  final ch = RegExp(r'\^\[([^\]]*)\]$').firstMatch(s);
  if (ch != null) {
    final c = _charge(ch[1]!);
    if (c == null) return null;
    charge = c;
    s = s.substring(0, ch.start);
  }
  if (s == 'e') return ChemSpecies('e', coefficient, const {}, charge == 0 ? -1 : charge, electron: true);
  // a hydrate (`CuSO4·5H2O`, or with a dot)
  final parts = s.replaceAllMapped(RegExp(r'(?<=[A-Za-z0-9\)\]])\.(?=\d*[A-Z(\[])'), (_) => '·').split('·');
  final atoms = <String, int>{};
  final shown = <String>[];
  for (final p in parts) {
    final m = RegExp(r'^(\d*)(.+)$').firstMatch(p);
    if (m == null) return null;
    final mult = m[1]!.isEmpty ? 1 : int.parse(m[1]!);
    if (mult == 0 || mult > 1000) return null;
    final a = _formula(m[2]!);
    if (a == null) return null;
    a.forEach((k, v) => atoms[k] = (atoms[k] ?? 0) + v * mult);
    shown.add('${m[1]}${m[2]}');
  }
  if (atoms.isEmpty) return null;
  return ChemSpecies(shown.join('·'), coefficient, atoms, charge);
}

int? _charge(String c) {
  var m = RegExp(r'^(\d*)([+\-])$').firstMatch(c);
  if (m != null) return (m[1]!.isEmpty ? 1 : int.parse(m[1]!)) * (m[2] == '+' ? 1 : -1);
  m = RegExp(r'^([+\-])(\d+)$').firstMatch(c);
  if (m != null) return int.parse(m[2]!) * (m[1] == '+' ? 1 : -1);
  if (RegExp(r'^\++$').hasMatch(c)) return c.length;
  if (RegExp(r'^-+$').hasMatch(c)) return -c.length;
  return null;
}

/// The atoms of a formula such as `Fe2(SO4)3` (null when it is not one).
Map<String, int>? _formula(String s) {
  var i = 0;
  Map<String, int>? group(String close) {
    final out = <String, int>{};
    while (i < s.length) {
      final c = s[i];
      if (c == close) return out;
      Map<String, int>? part;
      if (c == '(' || c == '[') {
        i++;
        part = group(c == '(' ? ')' : ']');
        if (part == null || i >= s.length) return null;
        i++; // the closing bracket
      } else if (RegExp('[A-Z]').hasMatch(c)) {
        var sym = c;
        i++;
        if (i < s.length && RegExp('[a-z]').hasMatch(s[i])) {
          sym += s[i];
          i++;
        }
        if (!atomicWeights.containsKey(sym)) return null;
        part = {sym: 1};
      } else {
        return null;
      }
      var n = 1;
      final m = RegExp(r'^\d+').firstMatch(s.substring(i));
      if (m != null) {
        n = int.parse(m[0]!);
        i += m[0]!.length;
        if (n == 0 || n > 1000) return null;
      }
      part.forEach((k, v) => out[k] = (out[k] ?? 0) + v * n);
    }
    return close == '' ? out : null;
  }

  final r = group('');
  return r == null || r.isEmpty ? null : r;
}

/// What differs between the two sides: `(what, amount left, amount right)`, the elements in the order they appear, then the charge as `''`.
List<(String, Frac, Frac)> imbalances(ChemEquation e) {
  final l = _totals(e.left), r = _totals(e.right);
  final order = <String>{
    for (final s in [...e.left, ...e.right]) ...s.atoms.keys,
  };
  final out = <(String, Frac, Frac)>[];
  for (final k in order) {
    final a = l[k] ?? Frac.zero, b = r[k] ?? Frac.zero;
    if (a != b) out.add((k, a, b));
  }
  final a = l[''] ?? Frac.zero, b = r[''] ?? Frac.zero;
  if (a != b) out.add(('', a, b));
  return out;
}

Map<String, Frac> _totals(List<ChemSpecies> side) {
  final t = <String, Frac>{};
  for (final s in side) {
    for (final a in s.atoms.entries) {
      t[a.key] = (t[a.key] ?? Frac.zero) + s.coefficient * Frac(a.value);
    }
    if (s.charge != 0) t[''] = (t[''] ?? Frac.zero) + s.coefficient * Frac(s.charge);
  }
  return t;
}

/// The smallest whole-number coefficients that balance [e] (atoms and charge), by the null space of the matrix of atoms (rows) and
/// substances (columns, the products negative); null when there are none, or several independent ways (the equation says too little).
List<int>? balancingCoefficients(ChemEquation e) {
  final species = [...e.left, ...e.right];
  final n = species.length;
  final rows = <String>{for (final s in species) ...s.atoms.keys, if (species.any((s) => s.charge != 0)) ''}.toList();
  final a = <List<Frac>>[
    for (final r in rows)
      [
        for (var j = 0; j < n; j++) Frac((r.isEmpty ? species[j].charge : (species[j].atoms[r] ?? 0)) * (j < e.left.length ? 1 : -1)),
      ],
  ];
  // reduced row echelon form
  final pivots = <int>[];
  var row = 0;
  for (var col = 0; col < n && row < a.length; col++) {
    var p = -1;
    for (var r = row; r < a.length; r++) {
      if (!a[r][col].isZero) {
        p = r;
        break;
      }
    }
    if (p < 0) continue;
    final t = a[p];
    a[p] = a[row];
    a[row] = t;
    final f = a[row][col];
    a[row] = [for (final x in a[row]) x / f];
    for (var r = 0; r < a.length; r++) {
      if (r != row && !a[r][col].isZero) {
        final m = a[r][col];
        a[r] = [for (var j = 0; j < n; j++) a[r][j] - m * a[row][j]];
      }
    }
    pivots.add(col);
    row++;
  }
  final free = [
    for (var j = 0; j < n; j++)
      if (!pivots.contains(j)) j,
  ];
  if (free.length != 1) return null;
  final f = free.first;
  final v = List<Frac>.filled(n, Frac.zero);
  v[f] = Frac.one;
  for (var k = 0; k < pivots.length; k++) {
    v[pivots[k]] = Frac.zero - a[k][f];
  }
  var lcm = 1;
  for (final x in v) {
    lcm = lcm ~/ _gcd(lcm, x.d) * x.d;
  }
  final ints = [for (final x in v) x.n * (lcm ~/ x.d)];
  var g = 0;
  for (final x in ints) {
    g = _gcd(g, x);
  }
  if (g == 0) return null;
  final out = [for (final x in ints) x ~/ g];
  if (out.every((x) => x < 0)) return [for (final x in out) -x];
  return out.every((x) => x > 0) ? out : null;
}

/// [e] with the coefficients [c] (as from [balancingCoefficients]).
ChemEquation withCoefficients(ChemEquation e, List<int> c) {
  final all = [...e.left, ...e.right];
  final done = [for (var i = 0; i < all.length; i++) all[i].withCoefficient(Frac(c[i]))];
  return ChemEquation(done.sublist(0, e.left.length), done.sublist(e.left.length), e.arrow);
}

String _amount(Frac f) => f.d == 1 ? '${f.n}' : '${f.n}/${f.d}';

String _signed(Frac f) => f.n > 0 ? '+${_amount(f)}' : _amount(f);

/// The words about an unbalanced equation: `O: 2 left, 1 right`, one for each element and for the charge, separated by `; `.
String imbalanceNote(List<(String, Frac, Frac)> diffs) => [
      for (final d in diffs.take(5))
        d.$1.isEmpty
            ? tr('Charge: {left} left, {right} right', {'left': _signed(d.$2), 'right': _signed(d.$3)})
            : tr('{element}: {left} left, {right} right', {'element': d.$1, 'left': _amount(d.$2), 'right': _amount(d.$3)}),
    ].join('; ');

/// The molar masses of the substances of [e], as a line of text (`H2 2.02, O2 32.00, H2O 18.02 g/mol`).
String molarMassNote(ChemEquation e) {
  final seen = <String>{};
  final parts = <String>[];
  for (final s in [...e.left, ...e.right]) {
    if (s.electron || !seen.add('${s.formula}${s.charge}')) continue;
    final c = _chargeText(s.charge);
    parts.add('${s.formula}${c.isEmpty ? '' : ' $c'} ${s.molarMass.toStringAsFixed(2)}');
  }
  return tr('Molar mass: {masses} g/mol', {'masses': parts.join(', ')});
}

/// Checks one line as a chemical equation, or null when the line is not one (then the maths checker has it, as ever). A balanced one is
/// [Verdict.right]; one that is not is [Verdict.wrong] with [Reason.chemistry], the difference in the note and, when it can be worked out,
/// the balanced equation as what it should be. A single formula on a line gets its molar mass as the result.
LineCheck? checkChemistry(String line) {
  final eq = parseChemEquation(line);
  if (eq != null) {
    final diffs = imbalances(eq);
    final masses = molarMassNote(eq);
    if (diffs.isEmpty) return LineCheck(verdict: Verdict.right, note: masses);
    final c = balancingCoefficients(eq);
    String? expected;
    if (c != null) {
      final t = withCoefficients(eq, c).tex;
      if (t != eq.tex) expected = t;
    }
    return LineCheck(verdict: Verdict.wrong, reason: Reason.chemistry, expected: expected, note: '${imbalanceNote(diffs)}\n$masses');
  }
  // a lone substance: its molar mass
  final sp = parseChemSpecies(line);
  if (sp == null || sp.electron) return null;
  final atomCount = sp.atoms.values.fold<int>(0, (a, b) => a + b);
  if (atomCount < 2 || sp.molarMass <= 0) return null;
  return LineCheck(answer: '${(sp.molarMass * sp.coefficient.value).toStringAsFixed(2)}\\,\\mathrm{g/mol}');
}
