import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/request_language.dart';

void main() {
  test('short requests show their language', () {
    const said = {
      'Correct my handwritten remark about locks: it should say deadlock.': 'English',
      'Add the formula for the average speed as number 4 of the list.': 'English',
      'Put the line about ribosomes with the other bullet points, so that all four are together.': 'English',
      'Undo that.': 'English',
      'I practise 20 minutes now.': 'English',
      'homework is due tuesday not monday': 'English',
      'On sera 8 finalement.': 'French',
      'Il manque le tableau de Renoir.': 'French',
      'In einem Satz.': 'German',
      'voir fehlt noch': 'German',
      'Falta la columna de él.': 'Spanish',
      'Manca la data di Raffaello.': 'Italian',
      'Why?': 'English',
      'Put the two sections in the opposite order.': 'English',
      'Fill in the missing translations.': 'English',
      'I need help with joins.': 'English',
      'Give me a summary.': 'English',
      'Beantworte die offene Frage direkt in der Notiz.': 'German',
      'Dame un ejemplo.': 'Spanish',
      'Dammi un esempio.': 'Italian',
      'pls add smth short about foriegn keys under keys': 'English',
      'Die Hausaufgaben sind erledigt, nimm sie raus.': 'German',
      'Erzähl mir mehr darüber.': 'German',
      'Kürzer bitte': 'German',
      'Wann ist die Prüfung?': 'German',
      'Ergänze bei den Mitochondrien, dass sie eine Doppelmembran haben.': 'German',
      'Ajoute une phrase sur les clés étrangères.': 'French',
      'Explique-moi la photosynthèse, plus court.': 'French',
      'Añade una frase sobre las claves.': 'Spanish',
      'Aggiungi una frase sulle chiavi alla fine della nota.': 'Italian',
    };
    for (final e in said.entries) {
      expect(requestLanguage([e.key]), e.value, reason: e.key);
    }
  });

  test('a note shows its language too, also one of short lines', () {
    expect(
        requestLanguage(['Biologie 12.3.\n- Zelle = kleinste Einheit des Lebens\n- Mitochondrien: ATP, Kraftwerk\nHausaufgabe: Seite 34\ntodo: Skizze fertig machen\nPrüfung am 17. April']), 'German');
    expect(requestLanguage(['# Kinematics\nA car brakes from 20 m/s with a = -4 m/s^2.\nStopping time: t = 5 s\n- [ ] repeat free fall']), isNot(anyOf('German', 'French', 'Spanish', 'Italian')));
  });

  test('formulas, code and single letters are no language, and a doubtful one is not named', () {
    expect(noteLanguage('# Mechanik\n\n## Kraft\n\$F = m \\cdot a\$\n\n## Energie\n\$E_{kin} = m v^2\$\n- Ball: 0.5 kg'), isNull);
    expect(noteLanguage('# Mechanik\n\$E_{kin} = m v^2\$\nEinheit: Joule\n\n## Beispiele\n- Auto: 1000 kg'), 'German');
    expect(noteLanguage('```python\nfor x in the_list:\n    if x is not y: do()\n```\nZeta'), isNull);
    expect(noteLanguage('Il Rinascimento nasce a Firenze nel Quattrocento, e non è solo una questione di arte.'), 'Italian');
  });

  test('words quoted from the note do not count, and a message without a language takes that of the one before', () {
    expect(requestLanguage(['Delete "Die Prüfung ist im April und nicht im Mai".']), 'English');
    expect(requestLanguage(['Übersetze „the cat is on the mat“']), 'German');
    expect(requestLanguage(['OK', 'Wann ist die Prüfung?']), 'German');
    expect(requestLanguage(['Mitochondrien?']), isNull);
    expect(requestLanguage(const []), isNull);
  });

  test('a name that is a word of another language does not make a note one in that language', () {
    const plan = '# WG Putzplan\n\n| Woche | Küche | Bad |\n|---|---|---|\n| 1 | Mia | Jonas |\n| 2 | Jonas | Mia |\n\n## Regeln\nMüll am Donnerstag raus.\nMusik bis 22 Uhr.\n\nVermieter kommt am 8. Januar um 10 Uhr';
    expect(noteLanguage(plan), 'German');
    expect(noteLanguage('| 1 | Mia | Jonas |\n| 2 | Jonas | Mia |\n| 3 | Mia | Jonas |'), isNull);
    expect(noteLanguage('Il Rinascimento nasce a Firenze. La famiglia Medici è una delle più potenti.'), 'Italian');
  });
}
