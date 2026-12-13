import 'package:flutter_test/flutter_test.dart';
import 'package:notes/l10n/german.dart';

/// The wording rules of docs/glossary.md, checked on the English texts of the app (the keys of the translation tables).
void main() {
  /// Standard names that keep their spelling, and texts kept as they are for a reason (see the glossary).
  const allowed = {'Color dodge', 'Color burn', 'Stroke Size', 'Active Canvas', 'Untitled Note'};
  final texts = germanTexts.keys.where((k) => !allowed.contains(k)).toList();

  test('texts are in British spelling', () {
    final american = RegExp(r'(?<![{\w])[Cc]olors?\b|ummariz|ecogniz|ustomiz|rganiz|\b[Ff]avorite|\bbehavior|\b[Cc]enter\b|\bgray\b', caseSensitive: true);
    final bad = [for (final t in texts) if (american.hasMatch(t.replaceAll(RegExp(r'\{[a-z]+\}'), ''))) t];
    expect(bad, isEmpty, reason: 'use colour, summarise, recognise, organise, customise, favourite, behaviour, centre, grey');
  });

  test('a wait or a question for more is written with three dots, not the one character', () {
    expect([for (final t in texts) if (t.contains('…')) t], isEmpty);
  });

  test('texts are in sentence case, not Title Case', () {
    final title = RegExp(r'^([A-Z][a-z]+)( [A-Z][a-z]+)+(\.\.\.)?$');
    expect([for (final t in texts) if (title.hasMatch(t)) t], isEmpty);
  });
}
