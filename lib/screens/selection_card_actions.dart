import 'package:flutter/widgets.dart' show IconData;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/own_actions.dart';
import '../algebra/calculator.dart';
import '../algebra/checker.dart';
import '../algebra/math_hint.dart';
import '../ai/selection_reading.dart';
import '../l10n/language.dart';

/// What a selection is made of, as far as the helpers on it care: words, maths, or a figure (a drawing, a picture).
enum SelectionContent { text, maths, figure }

/// The helpers on a selection. [own] actions are the person's own (see [OwnAction]); [followUp] stands for a question typed with no action
/// chosen.
enum SelectionHelp {
  explain('Explain', Symbols.lightbulb),
  simplify('Simplify', Symbols.short_text),
  quiz('Quiz me', Symbols.quiz),
  example('Example', Symbols.emoji_objects),
  summarise('Summarise', Symbols.summarize),
  rewrite('Rewrite', Symbols.edit),
  translate('Translate', Symbols.translate),
  hint('Hint', Symbols.lightbulb),
  check('Check', Symbols.rule),
  nextStep('Next step', Symbols.arrow_forward),
  solve('Solve fully', Symbols.done_all),
  similar('Similar exercise', Symbols.restart_alt),
  describe('Describe', Symbols.visibility),
  makeCards('Make cards', Symbols.style),
  own('', Symbols.bolt),
  followUp('', Symbols.forum);

  final String label;
  final IconData icon;
  const SelectionHelp(this.label, this.icon);
}

/// One action of the card: a [help], or one of the person's [own].
class CardAction {
  final SelectionHelp help;
  final OwnAction? mine;
  const CardAction(this.help, [this.mine]);

  String get id => mine == null ? help.name : 'own-${mine!.id}';
  String get label => mine?.name ?? (help.label.isEmpty ? '' : tr(help.label));
  IconData get icon => help.icon;

  @override
  bool operator ==(Object other) => other is CardAction && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

/// The first three go on top (the pill, the card's tabs), the others under "More".
typedef CardActions = ({List<CardAction> primary, List<CardAction> more});

/// Which actions a selection of [content] gets. [ai] is whether a model can answer at all, [small] whether it is a small one on the device
/// (which only gets the simple actions); what the app does itself ([checkOn], [solveOn]) is offered without any model. [cards] is whether
/// cards can be kept.
CardActions cardActions({
  required SelectionContent content,
  required bool ai,
  bool small = false,
  bool checkOn = true,
  bool solveOn = true,
  bool cards = false,
  List<OwnAction> own = const [],
}) {
  final full = ai && !small;
  final primary = <SelectionHelp>[], more = <SelectionHelp>[];
  switch (content) {
    case SelectionContent.text:
      if (ai) {
        primary.addAll([SelectionHelp.explain, SelectionHelp.simplify, SelectionHelp.quiz]);
        more.addAll([if (full) SelectionHelp.example, SelectionHelp.summarise, if (full) SelectionHelp.rewrite, SelectionHelp.translate]);
      }
    case SelectionContent.maths:
      final all = [
        if (checkOn) ...[SelectionHelp.hint, SelectionHelp.check],
        if (full) SelectionHelp.nextStep,
        if (ai) SelectionHelp.explain,
        if (solveOn) SelectionHelp.solve,
        if (full) SelectionHelp.similar,
      ];
      primary.addAll(all.take(3));
      more.addAll(all.skip(3));
    case SelectionContent.figure:
      if (ai) {
        primary.addAll([SelectionHelp.explain, SelectionHelp.quiz]);
        more.addAll([if (full) SelectionHelp.describe, if (cards) SelectionHelp.makeCards]);
      }
  }
  return (
    primary: [for (final h in primary) CardAction(h)],
    more: [
      for (final h in more) CardAction(h),
      if (full && primary.isNotEmpty) for (final a in own) CardAction(SelectionHelp.own, a),
    ],
  );
}

final _mathsMark = RegExp(r'=|\^|[∫∑∏√≤≥≠≈±×÷]|\\[a-zA-Z]+|\d\s*[-+*/]\s*\d');
final _word = RegExp(r'(?<![\\A-Za-z])\p{L}{4,}', unicode: true);

/// Whether [text] reads as a formula or a calculation rather than as words.
bool looksLikeMaths(String text) {
  final t = text.trim();
  if (t.isEmpty || t.length > 400 || !_mathsMark.hasMatch(t)) return false;
  // (a sentence with a formula in it is text)
  return _word.allMatches(t.replaceAll(RegExp(r'\\(?:text|mathrm|operatorname)\{[^}]*\}'), '')).length < 3;
}

/// What [reading] is. [drawing]: the selection is shapes or pictures rather than writing.
SelectionContent contentOf(SelectionReading reading, {bool drawing = false}) {
  if ((reading.latex?.trim().isNotEmpty ?? false) || looksLikeMaths(reading.text)) return SelectionContent.maths;
  if (reading.text.trim().isEmpty && drawing) return SelectionContent.figure;
  return SelectionContent.text;
}

/// The lines of maths in [reading], each without the dollar signs around it.
List<String> mathLines(String reading) => [
      for (final line in reading.split(RegExp(r'\n|\\\\')))
        if (line.replaceAll(r'$', '').trim().isNotEmpty) line.replaceAll(r'$', '').trim(),
    ];

/// What the app itself can say about the maths of a selection (its checker, its hints and its calculator), before any model is asked.
/// Every answer is Markdown; null means the app cannot, and a model is the way on.
class AppMaths {
  final List<String?> lines;
  AppMaths(this.lines);

  late final List<LineCheck> checks = checkLines(lines);

  /// The first line that is wrong (from 0), or -1.
  int get wrong => checks.indexWhere((c) => c.isProblem);

  MathHelp? get _help {
    final i = wrong;
    final line = i < 0 ? null : lines[i];
    if (line == null || checks[i].verdict != Verdict.wrong) return null;
    return MathHelp(above: i > 0 ? lines[i - 1] : null, line: line, check: checks[i], number: i + 1);
  }

  static String _step(HintStep s) => [
        s.text,
        for (final f in s.formulas) ...[if (f.label.isNotEmpty) f.label, '\$\$${f.tex}\$\$'],
      ].join('\n\n');

  String? check() {
    final help = _help;
    if (help != null) return help.explanation().map(_step).join('\n\n');
    final i = wrong;
    if (i >= 0) {
      final c = checks[i];
      return [
        tr('Line {n} is wrong.', {'n': i + 1}),
        if (c.note != null) c.note!,
        if (c.counter != null) '\$\$${c.counter}\$\$',
      ].join('\n\n');
    }
    final answer = checks.where((c) => c.answer != null).lastOrNull?.answer;
    if (answer != null) return '\$\$$answer\$\$';
    if (checks.any((c) => c.verdict == Verdict.right || c.verdict == Verdict.rounded)) return tr('No mistake found in what could be checked.');
    return null;
  }

  /// The three hints for a line that is wrong, one step at a time; null when no line is (a model is asked then).
  List<String>? hints() {
    final help = _help;
    return help == null ? null : [for (var n = 1; n <= 3; n++) _step(help.hint(n))];
  }

  /// The number of the wrong line (from 0), for the hints.
  int get hintLine => wrong;

  /// What the next line would be, when that is certain: the result of a line that waits for it.
  String? nextStep() {
    if (wrong >= 0 || checks.isEmpty) return null;
    final answer = checks.last.answer;
    return answer == null ? null : '\$\$$answer\$\$';
  }

  /// The last line worked out: the value of a calculation, the solution of an equation, a derivative or an integral.
  String? solve() {
    if (lines.isEmpty) return null;
    final line = lines.last;
    if (line == null) return null;
    final plan = planCalculation(line);
    if (plan.kind == CalcKind.ask) return null;
    final answer = answerFor(line);
    return answer == null ? null : '\$\$$answer\$\$';
  }
}
