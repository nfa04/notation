import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/note_format.dart';
import 'package:notation_content/models/rich_text.dart';

const _note = '# Databases\n\n## Joins\nA join combines rows.\nA **left join** keeps every row.\n\n## Keys\nA key names each row. It is never empty.\n\n## Views\nA stored query.';

RichInlineTextController _text([String text = _note]) => RichInlineTextController()..text = text;

void main() {
  test('a line moves down and up, in one step and without leaving an empty line', () {
    final c = _text();
    expect(moveNoteText([c], 'A left join keeps every row.', after: 'A key names'), isTrue);
    expect(c.text, '# Databases\n\n## Joins\nA join combines rows.\n\n## Keys\nA key names each row. It is never empty.\nA **left join** keeps every row.\n\n## Views\nA stored query.');
    expect(moveNoteText([c], 'A **left join** keeps every row.', after: 'A join combines'), isTrue);
    expect(c.text, _note);
  });

  test('a heading takes its whole section along', () {
    final c = _text();
    moveNoteText([c], '## Views', before: 'Joins');
    expect(c.text, '# Databases\n\n## Views\nA stored query.\n\n## Joins\nA join combines rows.\nA **left join** keeps every row.\n\n## Keys\nA key names each row. It is never empty.');
    moveNoteText([c], 'Views', after: '## Keys');
    expect(c.text, _note);
    moveNoteText([c], 'Joins', atEnd: true);
    expect(c.text, '# Databases\n\n## Keys\nA key names each row. It is never empty.\n\n## Views\nA stored query.\n\n## Joins\nA join combines rows.\nA **left join** keeps every row.');
  });

  test('a sentence of a line moves alone, a few words stand for their line', () {
    final c = _text();
    moveNoteText([c], 'It is never empty.', after: 'A stored query');
    expect(c.text, endsWith('## Keys\nA key names each row.\n\n## Views\nA stored query.\nIt is never empty.'));
    final d = _text();
    moveNoteText([d], 'left join', before: 'A join combines');
    expect(d.text, contains('## Joins\nA **left join** keeps every row.\nA join combines rows.\n\n## Keys'));
  });

  test('a place that is not there, or is in the text itself, costs nothing', () {
    final c = _text();
    expect(() => moveNoteText([c], 'A stored query.', after: 'nowhere at all'), throwsA(isA<TextNotFound>()));
    expect(() => moveNoteText([c], 'Not in the note either', after: 'Keys'), throwsA(isA<TextNotFound>()));
    expect(() => moveNoteText([c], '## Joins', after: 'A join combines'), throwsA(isA<ExtensionError>().having((e) => e.message, 'message', contains('outside'))));
    expect(moveNoteText([c], 'A stored query.', after: '## Views'), isFalse, reason: 'it stands there already');
    expect(c.text, _note);
  });

  test('the text keeps its formatting and does not take that of its new neighbour', () {
    final c = _text('One\nTwo\nThree');
    c.attributes.addAll([TextSpanAttribute(start: 0, end: 3, type: AttributeType.underline), TextSpanAttribute(start: 8, end: 13, type: AttributeType.color, value: '#D32F2F')]);
    moveNoteText([c], 'One', after: 'Three');
    expect(c.text, 'Two\nThree\nOne');
    expect({for (final a in c.attributes) a.type: c.text.substring(a.start, a.end)}, {AttributeType.underline: 'One', AttributeType.color: 'Three'});
  });

  test('a new section has an empty line around it, as the others have', () {
    final c = _text();
    insertNoteText([c], '## Normal forms\nThree of them.', after: '## Keys');
    expect(c.text, contains('It is never empty.\n\n## Normal forms\nThree of them.\n\n## Views'));
    insertNoteText([c], '## Before', before: '## Joins');
    expect(c.text, contains('# Databases\n\n## Before\n\n## Joins'));
  });

  test('a paragraph between paragraphs has an empty line on both sides, a line of a list or a section has none', () {
    final c = _text('Schools start early.\n\nParents object.');
    insertNoteText([c], 'Many are tired.', after: 'Schools start early.');
    expect(c.text, 'Schools start early.\n\nMany are tired.\n\nParents object.');
    insertNoteText([c], 'It is late.', before: 'Schools start early.');
    expect(c.text, startsWith('It is late.\n\nSchools start early.\n\nMany'));
    insertNoteText([c], '- a point', after: 'Parents object.');
    expect(c.text, endsWith('Parents object.\n- a point'));
    final d = _text();
    insertNoteText([d], 'A right join keeps the others.', after: 'A left join');
    expect(d.text, contains('every row.\nA right join keeps the others.\n\n## Keys'));
  });

  test('of equal lines the place of each is known, and a day that is over is named', () {
    const note = '## For\n- quick\n- parents can call\n\n## Against\n- parents can call\n- cheating';
    expect(headingsOver(note, 'parents can call'), ['## For', '## Against']);
    expect(headingsOver(note, '- quick'), isEmpty);
    expect(headingsOver('## For\n- quick\n- quick', '- quick'), isEmpty);
    expect(lineUnder(note, 'parents can call', 'Against'), (find: '## Against\n- parents can call', keep: '## Against'));
    expect(lineUnder(note, 'parents can call', '## My part'), isNull);
    expect(dayDropped('Prüfung am 14. Januar, Raum HG 12', 'Prüfung wurde verschoben, Raum HG 12'), contains('14. Januar'));
    expect(dayDropped('Prüfung am 14. Januar', 'Prüfung am 21. Januar (verschoben)'), isEmpty);
    expect(oldDateStays('Prüfung am 14. Januar, Raum HG 12\nDie Prüfung wurde verschoben.', 'Die Prüfung wurde verschoben.'), contains('14. Januar'));
    expect(oldDateStays('Exam: 3 May\nBring a pen.', 'Bring a pen.'), isEmpty);
    expect(oldDateStays('Fast unbegrenzt.\nThe class was moved to Friday.', 'The class was moved to Friday.'), isEmpty);
    expect(isTotal('Total: 48 CHF'), isTrue);
    expect(isTotal('- total freedom'), isFalse);
  });

  test('what is still to be done after a change is seen in the note', () {
    const cake = 'Serves 8\n- 400 g flour\n- 2 eggs\n\n1. Bake for 40 minutes.';
    expect(amountsLeft('Make it for 8 people.', cake, ['Serves 8', '- 400 g flour']), allOf(contains('- 2 eggs'), isNot(contains('flour')), isNot(contains('Bake'))));
    expect(amountsLeft('Fix the typo.', cake, const []), isEmpty);
    const trip = '## Montag\n- 15 Uhr: Forum\n\n## Dienstag\n- 10 Uhr: Museen';
    expect(namedElsewhere('Das Forum machen wir erst am Dienstag, um 15 Uhr.', trip, '15 Uhr: Forum'), contains('"## Dienstag"'));
    expect(namedElsewhere('Das Forum am Montag ist um 15 Uhr.', trip, '15 Uhr: Forum'), isEmpty);
    expect(addsMoved([('note.moveText', {'text': '  - Method', 'after': 'Analysis'})], 'note.insertText', {'text': '- Method'}), isTrue);
    expect(addsMoved([('note.moveText', {'text': '- Method'}), ('note.undo', {})], 'note.insertText', {'text': '- Method'}), isFalse);
    expect(putBackByHand([('note.replaceText', {'find': '## A', 'replacement': '## B'})], [('note.replaceText', {'find': '## B', 'replacement': '## A'})]), isTrue);
    expect(putBackByHand([('note.replaceText', {'find': '## A', 'replacement': '## B'})], const []), isFalse);
    expect(wordsNotInTable('Schichtvulkane sind steil, ihre Lava ist zäh.', ['| Form | Lava |\n|---|---|\n| Schichtvulkane | zäh |']), ['steil']);
    expect(wordsNotInTable('Schichtvulkane sind steil.', const []), isEmpty);
    expect(sameAsHeading('Im Titel steht Quatsch.', '# Halt Fest\nx', 'Halt Fest'), contains('"# Halt Fest"'));
    expect(sameAsHeading('Im Titel steht Quatsch.', '# Haltestelle Sommerfest\nx', 'Sommerfest'), contains('still reads "# Haltestelle Sommerfest"'));
    expect(sameAsHeading('Give it a title.', '# Introduction\nx', 'Waves and light'), isEmpty);
    expect(sameAsHeading('Im Titel steht Quatsch.', 'Haltestelle Sommerfest\nx', 'Sommerfest'), isEmpty);
    expect(sameAsHeading('Tidy up this note.', '# Halt Fest\nx', 'Halt Fest'), isEmpty);
    expect(withoutDoubled('of Paris stormed the Bastile.', 'stormed', 'stormed the'), 'stormed');
    expect(withoutDoubled('of Paris stormed Bastile.', 'stormed', 'stormed the'), 'stormed the');
    expect(withoutDoubled('Leute die kamen', 'Leute', 'Leute, die'), 'Leute, die');
    expect(otherValue('5. Dracula\nfinished: 2', 'finished: 5', ['finished: 2']), 'finished: 2');
    expect(otherValue('5. Dracula\nfinished: 2', 'started: 5', ['finished: 2']), isNull);
    expect(peopleLeft('Make it for 8 people.', '# Cake\nServes 4\n- 400 g flour'), contains('"Serves 4"'));
    expect(peopleLeft('Make it for 8 people.', '# Cake\nServes 8\n- 400 g flour'), isEmpty);
    expect(headingLost('Move the numbers to the top.', '# Climate\n- 1960', [('note.deleteText', {'text': '## Numbers', 'section': true})]), contains('"## Numbers"'));
    expect(headingLost('Move the numbers to the top.', '# Climate\n## Numbers\n- 1960', [('note.deleteText', {'text': '## Numbers', 'section': true})]), isEmpty);
    expect(headingLost('Delete the numbers.', '# Climate', [('note.deleteText', {'text': '## Numbers', 'section': true})]), isEmpty);
    expect(aboveTitle('First, a definition.\n# Essay\nTrees'), contains('"# Essay"'));
    expect(aboveTitle('# Essay\nFirst, a definition.'), isEmpty);
    expect(otherCapitals('Kids', 'Pupils', 'Many pupils and the kids'), contains('"kids"'));
    expect(otherCapitals('trees', 'City trees', 'City trees and Trees'), isEmpty);
    expect(likeCase('kids', 'Kids', 'Pupils'), 'pupils');
    expect(likeCase('Kids', 'kids', 'pupils'), 'Pupils');
    expect(likeCase('kids', 'kids', 'Pupils'), 'Pupils');
    const seminar = 'questions\nis it the same in every culture?\nmy presentation: 21 Jan\nSecure attachment is common.';
    expect(answerApart('ok note that as an answer', ['is it the same in every culture?'], seminar, 'Secure attachment is common.'), contains('"is it the same in every culture?"'));
    expect(answerApart('ok note that as an answer', ['is it the same in every culture?'], 'is it the same in every culture?\nSecure attachment is common.\nmy presentation', 'Secure attachment is common.'), isEmpty);
    expect(answerApart('note that at the end', ['is it the same in every culture?'], seminar, 'Secure attachment is common.'), isEmpty);
    const latin = '# Latein\n## Vokabeln\n- agricola: Bauer\n- bellum: Krieg\n## Grammatik\n- Akkusativ\n## Test\nAm Dienstag\n- silva: Wald';
    expect(pointAtEnd('Neue Vokabel: silva, Wald', latin, '- silva: Wald'), allOf(contains('"- bellum: Krieg"'), isNot(contains('Akkusativ'))));
    expect(pointAtEnd('Merke: silva', latin, '- silva: Wald'), allOf(contains('"- bellum: Krieg"'), contains('"- Akkusativ"')));
    expect(pointAtEnd('Neue Vokabel', '# L\n- a: b\n- c: d\n- silva: Wald', '- silva: Wald'), isEmpty);
    const recipe = 'Pour 8 personnes\n- 250 g de farine\n- 4 œufs\n- 1/2 l de lait\n- sel\n1. Mélanger';
    expect(portionsChanged('Pour 4 personnes', 'Pour 8 personnes', recipe), allOf(contains('"- 250 g de farine"'), contains('"- 4 œufs"'), contains('"- 1/2 l de lait"'), isNot(contains('Mélanger'))));
    expect(portionsChanged('Pour 4 personnes\n- 250 g de farine', 'Pour 8 personnes\n- 500 g de farine', 'Pour 8 personnes\n- 500 g de farine\n- sel'), isEmpty);
    expect(portionsChanged('250 g', '500 g', recipe), isEmpty);
    expect(portionsChanged('12 people came', '14 people came', 'The party\n14 people came.'), isEmpty);
    const verbs = '| Yo | Tú |\n|---|---|\n| hablo | hablas |\n| como | comes |';
    expect(emptyColumn(verbs, '| Yo | Tú | Él |\n|---|---|---|\n| hablo | hablas | |\n| como | comes | |'), contains('"Él" is empty'));
    expect(emptyColumn(verbs, '| Yo | Tú | Él |\n|---|---|---|\n| hablo | hablas | habla |\n| como | comes | |'), isEmpty);
    expect(asPointBefore('Books\n1. Emma', 'Dracula', '1. Emma'), '1. Dracula');
    expect(asPointBefore('Books\n1. Emma', 'These I read:', '1. Emma'), 'These I read:');
    expect(asPointBefore('Books\nEmma', 'Dracula', 'Emma'), 'Dracula');
    expect(withLanguage('```python\nx = 1\n```', '```\nx = 1\n```', '```\nx = 2\n```'), '```python\nx = 2\n```');
    expect(withLanguage('```\nx = 1\n```', '```\nx = 1\n```', '```\nx = 2\n```'), '```\nx = 2\n```');
    expect(withinLine('- [ ] read chapter 3', 'chapter 3', '- [ ] read chapter 3 until Monday'), '- [ ] read chapter 3');
    expect(withinLine('- [ ] chapter 3', 'chapter 3', '- [x] chapter 3'), isNull);
    expect(withinLine('- [ ] read chapter 3', 'chapter 3', 'chapter 4'), isNull);
    const table = '| Day | Km |\n|---|---|\n| Mon | 5 |\n| Wed | 8 |';
    expect(headAlone(table, '| Day | Km |', '| Day |'), contains('1 columns'));
    expect(headAlone(table, '| Day | Km |', '| Day | Km | Miles |'), isNull);
    expect(headAlone(table, '| Day | Km |', '| Day | Miles |'), contains('Work out every one'));
    expect(headAlone(table, '| Day | Km |', '| Date | Km |'), isNull);
    expect(headAlone(table, '| Day | Km |', '| Day | Distance (km) |'), isNull);
    expect(headAlone(table, '| Mon | 5 |', '| Mon | 6 |'), isNull);
    const climate = '## Numbers\n- 2000: 370 ppm\n- 2020: 414 ppm\n\n## To ask\n- Is methane worse?';
    expect(listOfItsKind(climate, '- 2023: 421 ppm'), '- 2020: 414 ppm');
    const verbs2 = '# P\n## avoir\n- parler: j’ai parlé\n- finir: j’ai fini\n## être\n- aller: je suis allé(e)\n- venir: je suis venu(e)\n## Offen\nWann?';
    expect(listItIsLike(verbs2, '- voir: j’ai vu', '## Offen'), '- finir: j’ai fini');
    expect(listItIsLike(verbs2, '- voir: j’ai vu', '## avoir'), isNull);
    expect(listItIsLike(verbs2, '- partir: je suis parti(e)', '- venir: je suis venu(e)'), isNull);
    expect(listItIsLike(verbs2, 'Frage: warum ist das so', '## Offen'), isNull);
    expect(listOfItsKind(climate, '- What about ozone?'), isNull);
    expect(listOfItsKind('Books\n1. Emma\n2. 1984', 'Dracula', top: true), '1. Emma');
    expect(listOfItsKind('Books\n1. Emma\n2. 1984', '# My books', top: true), isNull);
    expect(betweenSteps('1. Fill\n2. Stir', 'Read the volume.', '1. Fill'), isTrue);
    expect(betweenSteps('1. Fill\n2. Stir', '2. Read the volume', '1. Fill'), isFalse);
    expect(betweenSteps('1. Fill\n2. Stir', 'Done after ten minutes.', '2. Stir'), isFalse);
    expect(betweenSteps('1. What are the odds?\n2. And then?', 'They are 1/4.', '1. What are the odds?'), isFalse);
    expect(dayOfTaskLost('Remind me to read chapter 3, as a checkbox.', 'Chapter 3 until Monday', ['- [ ] read chapter 3']), 'Monday');
    expect(dayOfTaskLost('Remind me to read chapter 3, as a checkbox.', 'Chapter 3 until Monday', ['- [ ] read chapter 3 until Monday']), isNull);
    expect(dayOfTaskLost('Take the day out.', 'Chapter 3 until Monday', ['- [ ] read chapter 3']), isNull);
    expect(dayOfTaskLost('Make it a task.', 'Chapter 3 until Monday', ['- [ ] buy milk']), isNull);
    expect(dayOfTaskLost('Shorter please.', 'Chapter 3 until Monday', ['Chapter 3']), isNull);
    const words = '- to thrive = gedeihen, blühen\n- scarce = knapp\n- to thrive = blühen';
    expect(leftTwice('One word is in there twice, put both meanings in one line.', words, '- to thrive = gedeihen, blühen'), contains('"- to thrive = blühen"'));
    expect(leftTwice('Merge the two.', '- to thrive = blühen, gedeihen\n- to thrive = blühen', '- to thrive = blühen, gedeihen'), isNotEmpty);
    expect(leftTwice('Add blühen to thrive.', words, '- to thrive = gedeihen, blühen'), isEmpty);
    expect(leftTwice('One word is in there twice.', words, '- scarce = selten'), isEmpty);
    expect(asNextStep('1. Bürette füllen\n2. Titrieren', '1.1 Volumen ablesen', '1. Bürette füllen'), '2. Volumen ablesen');
    expect(asNextStep('1. A\n1.1 B\n2. C', '1.2 D', '1.1 B'), '1.2 D');
    expect(asNextStep('Version', '1.1 D', 'Version'), '1.1 D');
    expect(stillToDo('Those two as well.', const [], 'note.replaceText', {'find': 'Reading log', 'replacement': '# Reading log'}), contains('the other one'));
    expect(stillToDo('Those two as well.', [('note.replaceText', {'find': 'Reading log', 'replacement': '# Reading log'})], 'note.replaceText', {'find': 'To look up', 'replacement': '# To look up'}), isEmpty);
  });

  test('a number that is replaced everywhere is not replaced inside of another one', () {
    final body = RichInlineTextController()..text = '| Mon | 5 |\n| Sat | 15 |\nabout 1.5 or 5.2\n5';
    expect(replaceNoteText([body], '5', '3.1', all: true), 2);
    expect(body.text, '| Mon | 3.1 |\n| Sat | 15 |\nabout 1.5 or 5.2\n3.1');
  });

  test('a line that is in the table above it too, and a column that is only a copy, are said', () {
    const table = '| Vulkan | Form | Lava |\n|---|---|---|\n| Schildvulkane | flach | dünnflüssig |\n| Schichtvulkane | steil | zäh |';
    expect(leftBesideTable('# Vulkane\n$table\nSchichtvulkane sind steil, ihre Lava ist zäh.\n\n## Beispiele', table), contains('"Schichtvulkane sind steil, ihre Lava ist zäh."'));
    expect(leftBesideTable('# Vulkane\n$table\nBeide sind Berge.', table), isEmpty);
    expect(leftBesideTable('# Vulkane\n$table\n\n## Beispiele', table), isEmpty);

    const km = '| Day | Km |\n|---|---|\n| Mon | 5 |\n| Wed | 8 |';
    expect(sameColumns(km, '| Day | Km | Miles |\n|---|---|---|\n| Mon | 5 | 5 |\n| Wed | 8 | 8 |'), contains('"Miles"'));
    expect(sameColumns(km, '| Day | Km | Miles |\n|---|---|---|\n| Mon | 5 | 3.1 |\n| Wed | 8 | 5 |'), isEmpty);
    expect(sameColumns(km, '| Day | Km | Note |\n|---|---|---|\n| Mon | 5 |  |\n| Wed | 8 |  |'), isEmpty);
  });

  test('a row written without the bars around it goes into the table all the same', () {
    final c = _text('| T | t |\n|---|---|\n| 50 | 7,2 |\n\nEnd.');
    insertNoteText([c], '60 | 4,8', after: '50 | 7,2');
    insertNoteText([c], '| 70 | 2,9 |', after: '60 | 4,8');
    expect(c.text, '| T | t |\n|---|---|\n| 50 | 7,2 |\n| 60 | 4,8 |\n| 70 | 2,9 |\n\nEnd.');
    insertNoteText([c], 'Measured twice.', after: '70 | 2,9');
    expect(c.text, contains('| 70 | 2,9 |\nMeasured twice.'));
  });

  test('a numbered list that gains, loses or swaps lines is numbered on', () {
    const books = 'Books\n1. Frankenstein\n2. 1984\n3. The Trial\n4. Emma\n\nfinished: 2';
    final swapped = _text(books);
    moveNoteText([swapped], '1984', after: 'The Trial');
    expect(swapped.text, 'Books\n1. Frankenstein\n2. The Trial\n3. 1984\n4. Emma\n\nfinished: 2');
    final longer = _text(books);
    insertNoteText([longer], '1. Dracula', after: 'Books');
    expect(longer.text, 'Books\n1. Dracula\n2. Frankenstein\n3. 1984\n4. The Trial\n5. Emma\n\nfinished: 2');
    final shorter = _text(books);
    replaceNoteText([shorter], '2. 1984', '', keepNumbers: true);
    expect(shorter.text, contains('1. Frankenstein\n2. The Trial\n3. Emma'));
    replaceNoteText([shorter], '1. Frankenstein', '', keepNumbers: true);
    expect(shorter.text, contains('1. The Trial\n2. Emma'));
    // (an extension that replaces text gets what it asked for)
    final asked = _text(books);
    replaceNoteText([asked], '2. 1984', '');
    expect(asked.text, contains('1. Frankenstein\n3. The Trial'));
    // (a number the person wants, a list whose numbers mean something else, a list that is parted, and code: left alone)
    final own = _text(books);
    replaceNoteText([own], '4. Emma', '7. Emma', keepNumbers: true);
    expect(own.text, contains('3. The Trial\n7. Emma'));
    final years = _text('1789. Revolution\n1804. Empire\n1815. Vienna');
    insertNoteText([years], '1792. Republic', after: 'Revolution');
    expect(years.text, '1789. Revolution\n1792. Republic\n1804. Empire\n1815. Vienna');
    final parted = _text('1. a\n2. b\n3. c\n4. d');
    insertNoteText([parted], 'Then:', after: '2. b');
    expect(parted.text, '1. a\n2. b\nThen:\n3. c\n4. d');
    final nested = _text('1. a\n   1. x\n2. b\n3. c');
    moveNoteText([nested], 'c', before: '1. a');
    expect(nested.text, '1. c\n2. a\n   1. x\n3. b');
  });

  test('code goes below the code that is there, not into it', () {
    const loops = '## Loops\nA for loop:\n```python\nfor x in y:\n    print(x)\n```\n\n## Next';
    const added = '```python\nwhile a:\n    b()\n```';
    for (final after in ['A for loop:', '```python', 'print(x)', '```']) {
      final c = _text(loops);
      insertNoteText([c], added, after: after);
      expect(c.text, '## Loops\nA for loop:\n```python\nfor x in y:\n    print(x)\n```\n$added\n\n## Next', reason: after);
    }
    expect(asOwnLines('Example: ```sql\nSELECT 1;\n```'), 'Example:\n```sql\nSELECT 1;\n```');
    expect(asOwnLines('```sql\nSELECT 1;```'), '```sql\nSELECT 1;\n```');
    expect(asOwnLines('Write `x` or\n```y``` here'), 'Write `x` or\n```y``` here');
    final closing = _text(loops);
    insertNoteText([closing], '\n```\nA while loop:\n$added', after: 'print(x)');
    expect(closing.text, '## Loops\nA for loop:\n```python\nfor x in y:\n    print(x)\n```\nA while loop:\n$added\n\n## Next');
    final about = _text(loops);
    insertNoteText([about], 'It prints each one.', after: 'print(x)');
    expect(about.text, contains('    print(x)\n```\nIt prints each one.'), reason: 'a sentence about it does not either');
    final remark = _text(loops);
    insertNoteText([remark], '# Prints each one.', after: 'for x in y:');
    expect(remark.text, contains('for x in y:\n# Prints each one.\n'));
    final line = _text(loops);
    insertNoteText([line], '    print(2)', after: 'print(x)');
    expect(line.text, contains('print(x)\n'), reason: 'a line of code goes into it');
    expect(line.text.indexOf('print(2)'), lessThan(line.text.lastIndexOf('```')));
  });

  test('a table in the place of running text stands on lines of its own, with the line under its head', () {
    final c = _text('Demand falls. At 2 francs 100, at 3 francs 80. Then more.');
    replaceNoteText([c], 'At 2 francs 100, at 3 francs 80.', '| Price | Sold |\n| 2 | 100 |\n| 3 | 80 |');
    expect(c.text.split('\n').map((l) => l.trim()).join('\n'), 'Demand falls.\n\n| Price | Sold |\n| --- | --- |\n| 2 | 100 |\n| 3 | 80 |\n\nThen more.');
    replaceNoteText([c], '| 3 | 80 |', '| 3 | 80 |\n| 4 | 50 |');
    expect('---'.allMatches(c.text), hasLength(2), reason: 'rows of a table that is there');
  });

  test('a row goes on with the table above it, and the words of a list line go with their mark', () {
    final c = _text('| T | t |\n|---|---|\n| 50 | 7 |\n\nSource: atlas');
    insertNoteText([c], '| 60 | 5 |', before: 'Source: atlas');
    expect(c.text, '| T | t |\n|---|---|\n| 50 | 7 |\n| 60 | 5 |\n\nSource: atlas');
    expect(gapAtEnd('| T | t |\n|---|---|\n| 50 | 7 |', '| 60 | 5 |'), '\n');
    final d = _text('- Auto: 20 m/s\n- Ball\n- Auto: 20 m/s');
    replaceNoteText([d], 'Auto: 20 m/s', '');
    expect(d.text, '- Ball\n- Auto: 20 m/s');
  });

  test('headings sent a level up keep theirs while the title above them stays', () {
    final c = _text('# Cell\n\n## ATP\nPower.\n\n## Nucleus\nDNA.');
    arrangeNoteText([c], '# Nucleus\nDNA.\n# New\n# ATP\nPower.');
    expect(c.text, '# Cell\n\n## Nucleus\nDNA.\n## New\n## ATP\nPower.');
    final d = _text('## A\none\n\n## B\ntwo');
    arrangeNoteText([d], '# B\ntwo\n## A\none');
    expect(d.text, '# B\ntwo\n## A\none', reason: 'asked for like that');
  });

  test('text moves from one text of the note to another', () {
    final a = _text('Alpha\nBeta'), b = _text('Gamma');
    moveNoteText([a, b], 'Beta', after: 'Gamma');
    expect([a.text, b.text], ['Alpha', 'Gamma\nBeta']);
  });

  test('a deleted line leaves no empty line, words in a line only themselves', () {
    final c = _text();
    replaceNoteText([c], 'A **left join** keeps every row.', '');
    expect(c.text, contains('A join combines rows.\n\n## Keys'));
    replaceNoteText([c], ' It is never empty.', '');
    expect(c.text, contains('A key names each row.\n\n## Views'));
  });

  test('where a text stands is told with its section and the lines around it', () {
    expect(placeOfNoteText([_text()], 'A **left join** keeps every row.'), '## Joins\n...\nA join combines rows.\nA **left join** keeps every row.\n(end)'.replaceFirst('(end)', '## Keys'));
    expect(placeOfNoteText([_text()], 'A stored query.'), '## Views\nA stored query.\n(end)');
    expect(placeOfNoteText([_text()], 'not there'), '');
  });

  group('lines in a new order', () {
    const note = 'Biologie 12.3.\n- Zelle\n- **Membran**: Lipide\nHausaufgabe: Seite 34\n- Ribosomen: Proteine\nHausaufgabe: Seite 41';

    test('the lines of the note stand in the new order under new headings, a title becomes the heading', () {
      final c = _text(note);
      final r = arrangeNoteText([c], '## Biologie 12.3.\n### Zellteile\n- Zelle\n- Membran: Lipide\n- Ribosomen: Proteine\n\n### Aufgaben\n- Hausaufgabe: Seite 34\n- Hausaufgabe: Seite 41');
      expect(r.changed, isTrue);
      expect(r.apart, isEmpty);
      expect(c.text, '## Biologie 12.3.\n### Zellteile\n- Zelle\n- **Membran**: Lipide\n- Ribosomen: Proteine\n\n### Aufgaben\n- Hausaufgabe: Seite 34\n- Hausaufgabe: Seite 41');
      expect(arrangeNoteText([c], c.text).changed, isFalse);
    });

    test('a line that is missing or made up: nothing changes, and it is said which', () {
      final c = _text(note);
      expect(
        () => arrangeNoteText([c], '## Aufgaben\nHausaufgabe: Seite 34\nHausaufgabe: Seite 41\n## Zelle\n- Zelle\n- Kern: DNA\nBiologie 12.3.'),
        throwsA(isA<ArrangeError>().having((e) => e.missing, 'missing', ['- **Membran**: Lipide', '- Ribosomen: Proteine']).having((e) => e.added, 'added', ['- Kern: DNA'])),
      );
      expect(() => arrangeNoteText([c], 'Something else'), throwsA(isA<ArrangeError>()));
      expect(c.text, note);
    });

    test('a part alone: what stands above and below stays, lines that are there twice stay twice', () {
      final c = _text('# Week\nIntro.\nb\na\na\n## End\nLast.');
      final r = arrangeNoteText([c], 'a\na\nb');
      expect(c.text, '# Week\nIntro.\na\na\nb\n## End\nLast.');
      expect(r.apart, ['# Week', 'Intro.', '## End', 'Last.']);
      expect(() => arrangeNoteText([c], 'b\na'), throwsA(isA<ArrangeError>().having((e) => e.missing, 'missing', ['a'])));
    });

    test('the look of the words goes with their line', () {
      final c = _text('one\ntwo red\nthree');
      c.attributes.add(TextSpanAttribute(start: 8, end: 11, type: AttributeType.color, value: '#D32F2F'));
      arrangeNoteText([c], '## Two\ntwo red\none\nthree');
      expect(c.text, '## Two\ntwo red\none\nthree');
      final a = c.attributes.single;
      expect(c.text.substring(a.start, a.end), 'red');
    });
  });
}
