import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/screens/review_view.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/l10n/text.dart' as app;
import 'package:notes/review/vocabulary.dart';
import 'package:notes/screens/study_card.dart';
import 'package:notes/templates/templates.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the vocabulary pack belongs to the languages use only', () {
    test('only the languages use switches it on', () {
      for (final area in UseArea.values) {
        expect(FeaturePresets.forAreas([area]).contains(Feature.vocabulary), area == UseArea.languages, reason: area.name);
      }
      expect(FeaturePresets.basics.contains(Feature.vocabulary), isFalse);
      expect(FeaturePresets.forAreas([UseArea.maths, UseArea.languages]).contains(Feature.vocabulary), isTrue);
    });

    test('a list saved before it existed does not get it unless the person chose the languages (or every tool)', () async {
      FeatureSettings saved(Set<UseArea> areas, Set<Feature> enabled, {bool known = true}) {
        final known0 = [for (final f in Feature.values) if (f != Feature.vocabulary && f != Feature.studyTape) f.name];
        final store = <String, String>{
          FeatureSettings.enabledKey: jsonEncode([for (final f in enabled) f.name]),
          FeatureSettings.areasKey: jsonEncode([for (final a in areas) a.name]),
          FeatureSettings.knownKey: jsonEncode(known0),
        };
        return FeatureSettings((k) async => store[k], (k, v) async => store[k] = v);
      }

      final maths = saved({UseArea.maths}, FeaturePresets.forAreas([UseArea.maths]));
      await maths.load();
      expect(maths.on(Feature.vocabulary), isFalse);
      expect(maths.on(Feature.studyTape), isTrue, reason: 'other new tools still come on');

      final languages = saved({UseArea.languages}, FeaturePresets.forAreas([UseArea.languages]));
      await languages.load();
      expect(languages.on(Feature.vocabulary), isTrue);

      final all = saved({}, {for (final f in Feature.values) if (f != Feature.vocabulary && f != Feature.studyTape) f});
      await all.load();
      expect(all.on(Feature.vocabulary), isTrue, reason: 'a person who has every tool has this one');
    });

    test('the page template is offered only where the tool is on', () async {
      final tool = FeatureSettings((k) async => null, (k, v) async {});
      await tool.apply(FeaturePresets.forAreas([UseArea.maths]), areas: {UseArea.maths});
      final all = builtInTemplates();
      expect(offeredTemplates(all, tool).any((t) => t.id == 'vocabulary'), isFalse);
      expect(all.any((t) => t.id == 'vocabulary'), isTrue, reason: 'it exists, it is only not offered');
      await tool.apply(FeaturePresets.forAreas([UseArea.languages]), areas: {UseArea.languages});
      expect(offeredTemplates(all, tool).any((t) => t.id == 'vocabulary'), isTrue);
      expect(offeredTemplates(all, null).any((t) => t.id == 'vocabulary'), isTrue, reason: 'no choice made: every tool is on');
    });
  });

  group('rows become two-way cards', () {
    test('the rows of a table with a word and a meaning, not its head or empty rows', () {
      const text = '''
# Vocabulary

Some words.

| Word | Meaning |
| --- | --- |
| la maison | the house |
| le chat | the cat |
|  |  |
| sans sens |  |

Other text

| a | b |
| --- | --- |
| x | y |
''';
      expect(vocabularyEntries(text), [
        const VocabularyEntry('la maison', 'the house'),
        const VocabularyEntry('le chat', 'the cat'),
        const VocabularyEntry('x', 'y'),
      ]);
    });

    test('every row is a card each way, with the mark that says how it asks', () {
      final cards = vocabularyCards(const [VocabularyEntry('la maison', 'the house'), VocabularyEntry('la maison', 'the house'), VocabularyEntry('le chat', 'the cat')]);
      expect(cards, hasLength(4), reason: 'a row that is there twice makes its cards once');
      expect([for (final c in cards) (c.front, c.back)], [('la maison', 'the house'), ('the house', 'la maison'), ('le chat', 'the cat'), ('the cat', 'le chat')]);
      expect(cards.every(isVocabularyCard), isTrue);
      expect(cards.map((c) => c.media![vocabularyMark]), ['f', 'r', 'f', 'r']);
      expect(cards.map((c) => c.identity).toSet(), hasLength(4));
      expect(isVocabularyCard(const Flashcard('q', 'a')), isFalse);
    });

    test('rows read from handwriting: a head is left out, a row that misses a side too', () {
      final entries = vocabularyFromRows([
        ['Word', 'Meaning'],
        ['der Hund', 'the dog'],
        ['die Katze', ''],
        ['', 'the bird'],
        ['  das Haus ', ' the house '],
      ]);
      expect(entries, [const VocabularyEntry('der Hund', 'the dog'), const VocabularyEntry('das Haus', 'the house')]);
    });

    test('the page template holds a table the rows can be read from', () {
      final t = builtInTemplates().firstWhere((t) => t.id == 'vocabulary');
      expect(t.feature, Feature.vocabulary);
      final note = NoteData(id: 'n');
      t.fill(note, DateTime(2026, 12, 12));
      expect(vocabularyEntries(note.documentText), isEmpty, reason: 'the rows are empty to begin with');
      final typed = note.documentText.replaceFirst('|  |  |', '| la maison | the house |');
      expect(vocabularyEntries(typed), [const VocabularyEntry('la maison', 'the house')]);
    });
  });

  group('the answer is compared the way the person asked for', () {
    test('case and spaces never matter', () {
      expect(answersMatch('  The   HOUSE ', 'the house'), isTrue);
      expect(answersMatch('the house', 'The House'), isTrue);
      expect(answersMatch('the  hous', 'the house'), isFalse);
      expect(answersMatch('', 'the house'), isFalse);
    });

    test('accents matter unless the setting says they do not', () {
      expect(answersMatch('cafe', 'café'), isFalse);
      expect(answersMatch('cafe', 'café', accents: false), isTrue);
      expect(answersMatch('Café', 'cafe', accents: false), isTrue);
      expect(answersMatch('uber', 'über', accents: false), isTrue);
      expect(answersMatch('strasse', 'Straße', accents: false), isTrue);
      expect(answersMatch('manana', 'mañana', accents: false), isTrue);
      expect(answersMatch('mañana', 'mañana'), isTrue);
    });

    test('an answer with several ways to say it is right with one of them, or all of them in any order', () {
      expect(answersMatch('home', 'house, home'), isTrue);
      expect(answersMatch('house', 'house / home'), isTrue);
      expect(answersMatch('home;house', 'house, home'), isTrue);
      expect(answersMatch('cottage', 'house, home'), isFalse);
      expect(answersMatch('house, cottage', 'house, home'), isFalse);
    });
  });

  testWidgets('a card answered by typing: the answer is checked and said, then the card is rated as usual', (tester) async {
    var flipped = false;
    late StateSetter set;
    var rated = -1;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            set = setState;
            return StudyCard(
              cardKey: 1,
              front: 'la maison',
              back: 'the house',
              flipped: flipped,
              onFlip: () => set(() => flipped = !flipped),
              ratings: const [StudyRating(key: ValueKey('r-again'), label: 'Again'), StudyRating(key: ValueKey('r-good'), label: 'Good', primary: true)],
              onRate: (i) => rated = i,
              progress: 0,
              header: const SizedBox.shrink(),
              typedCheck: (typed) => answersMatch(typed, 'the house', accents: false),
            );
          },
        ),
      ),
    ));
    expect(find.byKey(const ValueKey('typed-answer')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('typed-answer')), ' The HOUSE ');
    await tester.tap(find.byKey(const ValueKey('typed-check')));
    await tester.pumpAndSettle();
    expect(flipped, isTrue);
    expect(find.byKey(const ValueKey('typed-result')), findsOneWidget);
    expect((tester.widget(find.byKey(const ValueKey('typed-result'))) as app.Text).data, 'Right');
    await tester.tap(find.byKey(const ValueKey('r-good')));
    expect(rated, 1);
  });

  testWidgets('a wrong answer says what was typed', (tester) async {
    var flipped = false;
    late StateSetter set;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            set = setState;
            return StudyCard(
              cardKey: 1,
              front: 'le chat',
              back: 'the cat',
              flipped: flipped,
              onFlip: () => set(() => flipped = !flipped),
              ratings: const [StudyRating(key: ValueKey('r-again'), label: 'Again')],
              onRate: (_) {},
              progress: 0,
              header: const SizedBox.shrink(),
              typedCheck: (typed) => answersMatch(typed, 'the cat'),
            );
          },
        ),
      ),
    ));
    await tester.enterText(find.byKey(const ValueKey('typed-answer')), 'the dog');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(flipped, isTrue);
    expect((tester.widget(find.byKey(const ValueKey('typed-result'))) as app.Text).data, contains('the dog'));
  });

  testWidgets('kept cards keep their mark, and a review of them asks for a typed answer', (tester) async {
    late CardRepository cards;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['review_cards', 'review_log', 'card_meta', 'learning_items']) {
        await db.delete(t);
      }
      cards = CardRepository(db);
      await cards.addAll('note-1', vocabularyCards(const [VocabularyEntry('la maison', 'the house')]));
    });
    final kept = await tester.runAsync(() => cards.all(source: 'note-1')) ?? [];
    expect(kept, hasLength(2));
    expect(kept.every((c) => isVocabularyCard(c.card)), isTrue);

    await tester.pumpWidget(MaterialApp(home: ReviewScreen(cards: cards, source: 'note-1', clock: () => DateTime(2031, 1, 1))));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('typed-answer')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('typed-answer')), 'x');
    await tester.tap(find.byKey(const ValueKey('typed-check')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('typed-result')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
