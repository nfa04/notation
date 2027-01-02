import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/review/card_worthy.dart';

ReviewCard _card(Flashcard c) => ReviewCard(id: c.identity, source: 'n', card: c, schedule: const CardSchedule());

CardCandidate _ink(String said, {Rect bounds = const Rect.fromLTWH(100, 100, 200, 40), int page = 0, List<String> ids = const ['a', 'b']}) =>
    CardCandidate(worthyText(said)!, page, bounds: bounds, strokeIds: ids, inkKey: 'k');

void main() {
  group('term: definition', () {
    test('is found, also in a list, in bold, in French spacing and over two lines', () {
      for (final (text, term) in const [
        ('Osmosis: water moves through a membrane', 'Osmosis'),
        ('- Osmosis: water moves through a membrane', 'Osmosis'),
        ('1. **Osmosis**: water moves through a membrane', 'Osmosis'),
        ('Osmose : passage de l’eau à travers une membrane', 'Osmose'),
        ("Newton's 2nd law: force equals mass times acceleration", "Newton's 2nd law"),
        ('Osmosis: water moves through\na thin membrane', 'Osmosis'),
      ]) {
        final w = worthyText(text);
        expect(w?.kind, WorthyKind.definition, reason: text);
        expect(w?.term, term, reason: text);
      }
      expect(worthyText('Osmosis: water moves through\na thin membrane')!.text, 'water moves through a thin membrane');
    });

    test('times, addresses, ratios, headings, labels and running text are not', () {
      for (final text in const [
        '14:30',
        'Meeting at 14:30: bring the printed notes',
        'Opening hours: 08:00 to 17:00 every week day',
        'Address: Station Road next to the old library',
        'Anna Muster: Bahnhofstrasse 12, 8001 Zurich near the lake',
        'Mixing ratio: 3:1',
        'The ratio is 3:1 for most of the mixtures used',
        'Ratio of A to B: 3 to 2',
        '# Cells: the units of every living thing',
        'Results:',
        'The three main points are:',
        'Chapter 3: the structure of the living cell',
        'Lecture 4: introduction to the cell cycle',
        'Note: do not forget the lab coat tomorrow',
        'Email: write to the professor about the exam',
        'Homework: read the second chapter again',
        'Website: see https://example.org for more about this',
        'Contact: anna.muster@example.org for the slides and notes',
        'Salle : au deuxième étage du bâtiment principal',
        'Just a sentence about osmosis without any colon at all',
        'First we met. Then he said: we will talk about cells',
        'Cells are small\nOsmosis: water moves through a membrane',
      ]) {
        expect(worthyText(text), isNull, reason: text);
      }
    });
  });

  group('display formulas', () {
    test('a block that is only a formula with something to remember', () {
      expect(worthyText(r'$E = mc^2$')?.kind, WorthyKind.formula);
      expect(worthyText(r'$E = mc^2$')?.term, 'E');
      expect(worthyText(r'$$a^2 + b^2 = c^2$$')?.kind, WorthyKind.formula);
      expect(worthyText(r'$\sum_{i=1}^{n} i = \frac{n(n+1)}{2}$')?.term, r'\sum_{i=1}^{n} i', reason: 'the "=" under the sum is not the statement');
    });

    test('answers, arithmetic, bare terms and formulas in a sentence are not', () {
      for (final text in const [r'$x = 3$', r'$2 + 3 = 5$', r'$\frac{1}{2}$', r'$a + b$', r'so we get $E = mc^2$ here', r'$= mc^2$']) {
        expect(worthyText(text), isNull, reason: text);
      }
    });

    test('typed text: each line on its own, and formulas set on lines of their own', () {
      final found = worthyTyped('Osmosis: water moves through a membrane\nsomething else\n\$\$\nE = mc^2\n\$\$');
      expect(found.map((w) => w.kind), [WorthyKind.formula, WorthyKind.definition]);
    });
  });

  group('what is offered', () {
    test('not what has a card: its term, its place, its strokes or its formula', () {
      final c = _ink('Osmosis: water moves through a membrane');
      expect(worthOffering([c], const []), [c]);
      expect(worthOffering([c], [_card(const Flashcard('osmosis', 'x'))]), isEmpty);
      expect(worthOffering([c], const [], anchored: {'a', 'b'}), isEmpty);
      expect(worthOffering([c], const [], anchored: {'a'}), [c]);
      ReviewCard region(Rect r, int page) => _card(RegionCard(picture: 'p', width: 10, height: 10, note: 'n', page: page, area: [r.left, r.top, r.width, r.height]).card(question: 'q'));
      expect(worthOffering([c], [region(const Rect.fromLTWH(90, 90, 230, 70), 0)]), isEmpty);
      expect(worthOffering([c], [region(const Rect.fromLTWH(90, 90, 230, 70), 1)]), [c], reason: 'another page');
      expect(worthOffering([c], [region(const Rect.fromLTWH(90, 90, 60, 20), 0)]), [c], reason: 'only a corner of it');
      final f = CardCandidate(worthyText(r'$E = mc^2$')!, 0);
      expect(worthOffering([f], [_card(f.textCard())]), isEmpty);
    });

    test('not what was put away, also when the writing of the definition changed', () {
      final c = _ink('Osmosis: water moves through a membrane');
      expect(worthOffering([c], const [], away: {c.key}), isEmpty);
      final changed = CardCandidate(worthyText('Osmosis: water goes through a thin membrane')!, 0, bounds: c.bounds, strokeIds: const ['a', 'c'], inkKey: 'other');
      expect(worthOffering([changed], const [], away: {c.key, c.termKey!}), isEmpty);
      // nothing of what it says is in the keys
      expect('${c.key} ${c.termKey}', isNot(contains('smosis')));
    });

    test('a picture card of handwriting asks for the term and answers with the ink', () {
      final card = _ink('Osmosis: water moves through a membrane').inkCard(picture: 'p', width: 400, height: 80, note: 'n', area: const Rect.fromLTWH(92, 92, 216, 56));
      expect(card.front, 'Osmosis');
      final r = RegionCard.of(card)!;
      expect((r.reverse, r.note, r.page), (true, 'n', 0));
      expect(r.area, [92.0, 92.0, 216.0, 56.0]);
    });

    test('the sentence counts both kinds', () {
      final d = _ink('Osmosis: water moves through a membrane'), f = CardCandidate(worthyText(r'$E = mc^2$')!, 0);
      expect(worthySentence([d, d, d, d, f, f]), '4 definitions and 2 formulas look worth a card');
      expect(worthySentence([d]), '1 definition looks worth a card');
      expect(worthySentence([f, f]), '2 formulas look worth a card');
    });
  });
}
