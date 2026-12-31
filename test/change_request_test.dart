import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/change_request.dart';
import 'package:notes/l10n/french.dart';
import 'package:notes/l10n/german.dart';
import 'package:notes/l10n/italian.dart';
import 'package:notes/l10n/spanish.dart';

/// Only a message that asks for a change lets the assistant change the open note without asking, so what counts as one is held to
/// these examples. When in doubt the answer is no.
void main() {
  const asks = [
    // English
    'Fix the spelling', 'fix the typos on page 2', 'Tidy up this page', 'Add a summary', 'add a summary at the end', 'Can you fix this?', 'Could you please rewrite the introduction',
    'Please make this a table', 'Turn this into a list', 'Delete the last page', 'Number the headings', 'Bold the key terms', 'Highlight the definitions',
    'Summarise this and add it to the note', 'Read page 3, then correct the mistakes', 'I want you to reorganise the sections', 'Change the title to Cells', 'Yes, fix it',
    'Do this: add a table of contents', 'Remind me to hand in the sheet on Friday', 'Star this note', 'Draw a triangle', 'Write a conclusion', 'Now shorten it',
    'Below the line about primary keys, add a sentence on foreign keys.', 'At the end, write a short conclusion', 'In the section Keys, please replace the first sentence.', 'Call this note "Relational databases".',
    'Translate the section about keys into German, right there in the note.', 'Can you translate this page in place?', 'Undo that.', 'Oh no, please put it back.', 'Swap the two sections', 'Mach das rückgängig', 'Annule ça', 'Deshazlo', 'Annulla', 'After the second heading, insert another example',
    // German
    'Unter der Zeile über Schlüssel, füge einen Satz hinzu', 'Nenne diese Notiz "Datenbanken"', 'Übersetze den Abschnitt direkt in der Notiz', 'Mach eine Tabelle daraus', 'Füge eine Zusammenfassung hinzu', 'Korrigiere die Rechtschreibung', 'Kannst du die Fehler korrigieren?', 'Bitte die Überschriften fett machen',
    'Die Überschriften fett machen', 'Schreib eine Einleitung', 'Lösche die letzte Seite', 'Ändere den Titel', 'Könntest du das bitte umformulieren und kürzen?', 'Lege eine Notiz an',
    // French
    'Ajoute un résumé', 'Corrige les fautes', 'Peux-tu corriger les fautes ?', 'Ajoute-le à la note', 'Mets les titres en gras', 'Fais un tableau', "Pouvez-vous reformuler l'introduction ?",
    // Spanish
    'Añade un resumen', 'Corrige las faltas', '¿Puedes corregir las faltas?', 'Añádelo a la nota', 'Haz una tabla', 'Cambia el título',
    // Italian
    'Aggiungi un riassunto', 'Correggi gli errori', 'Puoi correggere gli errori?', 'Aggiungilo alla nota', 'Fai una tabella', 'Cambia il titolo',
  ];

  const doesNotAsk = [
    // English
    'What does this change?', 'Summarise this', 'summarise the note for me', 'How do I fix this error?', 'Explain the table', 'Explain this', 'What are the key points?',
    'Can you explain how to delete a page?', 'Did you change anything?', 'Should I change the title?', 'Why would anyone remove it?', 'Explain how compilers parse and sort tokens',
    'Change of basis: what is it?', 'Set theory in two sentences', 'Note that I disagree. Why is that?', 'Correct me if I am wrong: this is a ring', 'Make sense of this for me',
    'Put simply, what is entropy?', 'Translate this page', 'What does “delete the note” mean here?', 'Is "add a heading" written anywhere?', 'Remind me what an eigenvalue is',
    'Name the three joins in the note', 'In SQL, delete is dangerous', 'In the lecture, what does the professor change?', 'Translate this section', 'Explain the table in the note', 'Summarise what is in the note',
    'In SQL, insert what exactly?', 'Call me when you are done', 'What do you call this note type?', 'At the start, sort order did not matter', 'What stands right there in the note?',
    'Nenne die drei Joins', 'Übersetze diesen Abschnitt',
    'yes', 'ok', 'go on', 'Go on with the rest', 'do it', 'mach das', 'mach weiter', '',
    // German
    'Was ändert das?', 'Fasse das zusammen', 'Wie korrigiere ich diesen Fehler?', 'Erkläre die Tabelle', 'Kannst du mir erklären, wie man eine Datei löscht?', 'Was muss ich ändern?',
    'Kurze Frage: was ist ein Vektor?', 'Andere Frage: warum?',
    // French
    'Résume ceci', 'Comment corriger cette erreur ?', 'Explique le tableau', "Qu'est-ce que ça change ?",
    // Spanish
    'Resume esto', '¿Cómo corrijo este error?', 'Explica la tabla', '¿Qué cambia esto?',
    // Italian
    'Riassumi questo', 'Come posso correggere questo errore?', 'Spiega la tabella', 'Sistema operativo: che cos’è?',
  ];

  test('a message that asks to change or make something', () {
    expect([for (final m in asks) if (!asksForChange(m)) m], isEmpty);
  });

  test('a question, a wish to know, a quoted word or a bare "yes" does not', () {
    expect([for (final m in doesNotAsk) if (asksForChange(m)) m], isEmpty);
  });

  test('what a request needs a word about: order, something else that was meant, handwriting', () {
    for (final m in ['Bring some order into this note with headings', 'Put the to-dos in the order of their due dates', 'Sort this by date please.', 'No, newest first.', 'Ordne meine Notizen nach Themen.', 'Mets ça dans le bon ordre', 'Räum die Notiz auf']) {
      expect(asksForOrder(m), isTrue, reason: m);
    }
    for (final m in ['Add a heading above the first line', 'In order to pass, what should I learn?', 'Delete the section about joins', 'Fix the spelling']) {
      expect(asksForOrder(m), isFalse, reason: m);
    }
    for (final m in ['I meant the third paragraph, not the second one.', 'Nein, ich meinte die Zeile mit 40 °C', 'Wrong section!', 'Non, pas le premier']) {
      expect(meansOther(m), isTrue, reason: m);
    }
    for (final m in ['Shorter please', 'And the same for joins', 'What does that say about keys']) {
      expect(meansOther(m), isFalse, reason: m);
    }
    for (final m in ['No, leave the note alone. I only wanted to know it.', 'I did not want that in my note.', 'Lass die Notiz in Ruhe', 'Ich wollte es nur wissen', 'Laisse ma note, je voulais juste savoir']) {
      expect(rejectsChange(m) && correctsChange(m), isTrue, reason: m);
    }
    for (final m in ['Leave the first line and shorten the rest', 'Shorter please', 'I want to know more about Calvin', 'Add it without changing the title']) {
      expect(rejectsChange(m), isFalse, reason: m);
    }
    expect(correctsChange('Sorry, I meant the title of the second section, not the first.'), isTrue);
    expect(correctsChange('Sorry, shorter please'), isTrue);
    for (final m in ['And now in the note, please.', 'Und jetzt in die Notiz, bitte', 'Et maintenant dans la note', 'The next meeting is one day later, same time.', 'Das Treffen ist um eine Stunde verschoben']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    for (final m in ['Is it in the note?', 'What is in the note', 'The exam is in one week', 'The second train is faster than the first']) {
      expect(asksForChange(m), isFalse, reason: m);
    }
    expect(asksForChange('Ein Beispiel steht doppelt da, nimm eines weg.'), isTrue);
    expect(asksForChange('One example is there twice, take one away.'), isTrue);
    expect(asksForChange('One of them is faster, which one?'), isFalse);
    expect(namesBetween('Füge einen Abschnitt über den Impuls zwischen Kraft und Energie ein.'), isTrue);
    expect(namesBetween('Add a section about keys'), isFalse);
    expect(asksToCalculate('Rechne die kinetische Energie des Balls aus.'), isTrue);
    expect(asksToCalculate('Add the solution'), isFalse);
    expect(saysItChanged('Ich werde das doppelt aufgeführte Beispiel entfernen.'), isTrue);
    for (final m in ['Those two as well.', 'And that one too', 'Die beiden auch bitte', 'Ces deux aussi', 'Esos dos también', 'Anche quelle due']) {
      expect(correctsChange(m), isTrue, reason: m);
    }
    expect(saysItChanged('I turned “Reading log” and “To look up” into headings.'), isTrue);
    expect(saysItChanged('I turned to the sources first.'), isFalse);
    for (final m in ['Beantworte die Frage im Fall 1 in zwei Sätzen, direkt darunter.', 'Responde en la nota a la pregunta.', 'Answer the question right below.', 'Réponds à la question juste en dessous.', 'Rispondi nella nota alla domanda.']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    expect(saysItChanged('Ich habe den Zeitplan angepasst – das Forum Romanum steht jetzt am Dienstag um 15 Uhr.'), isTrue);
    expect(saysItChanged('Ich habe keine Angabe dazu gefunden.'), isFalse);
    expect(asksForChange('Smallest interval first, please.') && asksForOrder('Smallest interval first, please.'), isTrue);
    expect(asksForChange('Die neuesten zuerst bitte'), isTrue);
    expect(asksForChange('I would like the note to have a one-sentence summary at the very top.'), isTrue);
    expect(saysItChanged('Understood. Initiating edit.'), isTrue);
    expect(asksForChange('Which interval comes first?'), isFalse);
    expect(asksToCheck('Is my example right? Fix what is wrong.') && asksToCheck('Check my numbers') && asksToCheck('Stimmt das?'), isTrue);
    expect(asksToCheck('Add a line about checkpoints'), isFalse);
    expect(saysMixedUp('Something in the pH section is the wrong way round.') && saysMixedUp('Die beiden sind vertauscht'), isTrue);
    expect(namesException('Make every line a bullet point except the first one.') && namesException('Alle fett ausser der letzten'), isTrue);
    expect(namesException('Add an exception to the list'), isFalse);
    for (final m in ['Method belongs to the main part, at the end.', 'The definition of force should go under the second heading.', 'Methode gehört in den Hauptteil.', 'La méthode va dans la partie principale.', 'El método va en la parte principal.', 'Il metodo va nella parte principale.']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    for (final m in ['Steps 2 and 3 are in the wrong order.', 'Jo und Alex tauschen ihre Aufgaben.', 'The exam info should be at the very top.', 'Die Prüfungsinfos sollten ganz nach oben.', 'Die Schritte sind in der falschen Reihenfolge.', 'Les étapes sont dans le mauvais ordre.', 'Los pasos están en el orden equivocado.', 'I passi sono nel posto sbagliato.', 'Échange lundi et mardi.', 'Alphabetical sources, please.', 'The example is missing the push at the end.']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    for (final m in ['Which steps are in the wrong order?', 'Are the steps in the wrong order?', 'What should be at the top?', 'Why do Jo and Alex swap their tasks?', 'Welche Schritte sind in der falschen Reihenfolge?']) {
      expect(asksForChange(m), isFalse, reason: m);
    }
    for (final m in ['Add an example with a while loop to the right section.', 'Schreib das dorthin, wo es hingehört.', 'Ajoute un exemple dans la bonne section.', 'Añade un ejemplo en la sección correcta.', 'Aggiungi un esempio nella sezione giusta.']) {
      expect(leavesSection(m), isTrue, reason: m);
    }
    expect(leavesSection('Is the right side of the equation correct?'), isFalse);
    for (final m in ['Make it for 8 people.', 'Double the recipe.', 'Rechne das auf für 6 Personen um.', 'Mets la recette pour 8 personnes.', 'Raddoppia le dosi.']) {
      expect(rescales(m), isTrue, reason: m);
    }
    expect(rescales('Add a note for people who are late.'), isFalse);
    const jobs = '## Aufgaben\n- [ ] Jo: Glühbirnen kaufen\n- [ ] Kim: Vermieter anrufen\n- [x] Alex: Putzplan drucken';
    expect(taskReported('Kim hat den Vermieter angerufen.', jobs), '- [ ] Kim: Vermieter anrufen');
    for (final m in ['Rends le dernier argument plus convaincant.', 'Mach den Schluss überzeugender.', 'Haz el final más corto.', 'Beantworte die offene Frage kurz, direkt darunter in der Notiz.', 'Answer the open question right below it in my note.']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    expect(openResult('Work out n for the lab.', 'Measured: v = 2\nn = '), 'n =');
    expect(openResult('Work out n for the lab.', 'n = 1.5'), isNull);
    expect(openResult('Why is n so large?', 'n = '), isNull);
    for (final m in ['Non, celles de lundi et de jeudi.', 'Nein, die vom Montag.', 'No, the ones on Friday.', 'No, los de la segunda lista.']) {
      expect(meansOther(m), isTrue, reason: m);
    }
    expect(meansOther('No, thanks.'), isFalse);
    for (final m in ['No, keep the kilometres, just add the miles beside them.', 'Nein, behalte die Kilometer.', 'Non, garde les kilomètres.', 'No, deja los kilómetros.', 'No, tieni i chilometri.']) {
      expect(keepsOld(m), isTrue, reason: m);
    }
    for (final m in ['Keep it like that.', 'No, keep the new title.', 'No, leave it.', 'Keep the list short.', 'No, thanks.']) {
      expect(keepsOld(m), isFalse, reason: m);
    }
    for (final m in ['Mach aus den ersten beiden Sätzen eine Tabelle mit Form und Lava.', 'Turn this paragraph into a list.', 'Make a table out of these lines.', 'Mets ces phrases en tableau.', 'Convierte las frases en una tabla.', 'Trasforma le frasi in una tabella.']) {
      expect(turnsInto(m), isTrue, reason: m);
    }
    for (final m in ['Add a table of the planets.', 'Make a list of the kings.', 'Put milk on the list.', 'Schreib eine Liste.']) {
      expect(turnsInto(m), isFalse, reason: m);
    }
    const sheet = '- [ ] exercise 12\n- [ ] exercise 13\n- [x] exercise 11';
    expect(taskReported('Done with 12.', sheet), '- [ ] exercise 12');
    expect(taskReported('It is 12 now.', '- [ ] exercise 12\n- [ ] page 12'), isNull);
    for (final m in ['Dana joined the club.', 'Chidi is the captain from now on.', 'Mir fehlt bei den Ursachen noch die Aufklärung.', 'Falta la columna de él.', 'Round 3: we lost 1 to 3.']) {
      expect(tellsFact(m), isTrue, reason: m);
    }
    for (final m in ['Thank you, that helped.', 'That is a great answer.', 'Erklär mir den zweiten Punkt.', 'Ich verstehe den Satz nicht.', 'Quiz me on the second part.', 'Dis moi ce que c’est.', 'Shorter, and without the room.', 'how many are there in total', 'I am not sure about this one.']) {
      expect(tellsFact(m), isFalse, reason: m);
    }
    for (final m in ['I also spent 45 on books.', 'Rent went up to 780.', 'Mercredi je fais de la physique.', 'Ich habe am Freitag noch Sport.', 'I will run 10 instead of 5 on Mondays.', 'Da ist ein Beispiel falsch zugeordnet.', 'There is a mistake in the second line.']) {
      expect(tellsFact(m), isTrue, reason: m);
    }
    for (final m in ['I do not understand the second part.', 'What did I spend?', 'I think that is right.', 'Thank you so much for that', 'Explain my second point again.', 'Add my name at the top.', 'No, I meant the first line.']) {
      expect(tellsFact(m), isFalse, reason: m);
    }
    expect(saysItChanged('Got it \u2013 I\u2019ll add a Books line for 45 CHF to the budget.'), isTrue);
    expect(asksForOtherForm('A bit friendlier, and mention the maps.'), isTrue);
    expect(mayReportTask('go on then'), isFalse);
    expect(taskReported('Kim muss den Vermieter noch anrufen.', jobs), isNull);
    expect(taskReported('Ich habe die Glühbirnen gekauft.', '- [ ] Glühbirnen kaufen'), '- [ ] Glühbirnen kaufen');
    for (final m in ['Sorry, B21.', 'B21, not B22.', 'Oops, 3 March.']) {
      expect(correctsChange(m), isTrue, reason: m);
    }
    for (final m in ['Oh, great.', 'I do not know.', 'Thanks!', 'Sorry, what does that mean?']) {
      expect(correctsChange(m), isFalse, reason: m);
    }
    expect(saysItChanged('Room updated to B21.'), isTrue);
    expect(saysItChanged('The capital was changed to Bonn in 1949, when the west of the country became a state of its own.'), isFalse);
    expect(taskReported('Hat Kim den Vermieter angerufen?', jobs), isNull);
    expect(taskReported('Alex hat den Putzplan gedruckt.', jobs), isNull);
    expect(taskReported('Erzähl mir etwas über Kim.', jobs), isNull);
    for (final m in ['The room changed to B22.', 'The exam has been moved to Friday.', 'Die Prüfung wurde auf den 3. Mai verschoben.', 'Der Termin ist jetzt am Freitag.']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    for (final m in ['Has the room changed to B22?', 'When was the exam moved to Friday?', 'The empire moved.']) {
      expect(asksForChange(m), isFalse, reason: m);
    }
    const words = '[Document]\nVocabulaire\nla maison = house';
    expect(exceptedLine('Make every line a bullet point except the first one.', words), 'Vocabulaire');
    expect(exceptedLine('Make every section shorter except the first.', words), isNull);
    expect(exceptedLine('Make every line bold', words), isNull);
    for (final m in ['Check my numbers and correct the note if one is wrong.', 'Prüf die Daten und korrigiere falsche.', 'Vérifie les dates et corrige la note.', 'I want the section Spread before the example.']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    expect(saysItChanged('I will edit the note to place the "Spread" section before the "Example" section.'), isTrue);
    for (final m in ['I want the definition of a join.', 'Explain how to find and fix a bug.', 'Check my answer and correct me']) {
      expect(asksForChange(m), isFalse, reason: m);
    }
    for (final m in ['Das Forum Romanum machen wir doch erst am Dienstag, um 15 Uhr.', 'We are doing the museum on Tuesday instead.']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    for (final m in ['Was machen wir am Montag um neun?', 'Machen wir das doch erst am Dienstag?', 'Ich habe am Dienstag eine Prüfung.', 'We are learning about Rome in class.', 'Does Method belong to the main part?', 'Which line belongs to the introduction?', 'The whale belongs to the mammals.', 'I think it belongs to physics.', 'Der Wal gehört zu den Säugetieren.']) {
      expect(asksForChange(m), isFalse, reason: m);
    }
    for (final m in ['Beantworte die Frage in der Notiz', 'Explain the line below', 'Erkläre den Satz darunter', 'Answer the question']) {
      expect(asksForChange(m), isFalse, reason: m);
    }
    for (final m in ["Non, remets l'ancien titre.", 'Put the old title back', 'Stell das bitte wieder her', 'Undo that', 'Oh no, please put it back.']) {
      expect(wantsBack(m), isTrue, reason: m);
    }
    for (final m in ['Put it under Keys', 'Shorter please', 'And the same for joins']) {
      expect(wantsBack(m), isFalse, reason: m);
    }
    expect(asksForOtherForm('Shorter please, one sentence is enough.'), isTrue);
    expect(asksForOtherForm('Under keys please'), isFalse);
    for (final m in ['Another one please, with a word.', 'And another example?', 'Noch eins, bitte.', 'Encore un exemple', 'Otro ejemplo, por favor']) {
      expect(wantsAnother(m), isTrue, reason: m);
      expect(tellsFact(m), isFalse, reason: m);
    }
    for (final m in ['Another row for iron', 'One more section about joins', 'Noch eine Zeile für Eisen', 'I have another exam in May']) {
      expect(wantsAnother(m), isFalse, reason: m);
    }
    expect(asksForChange('I have read up to page 27, update the homework.'), isTrue);
    expect(asksForChange('I have an exam tomorrow, explain the joins.'), isFalse);
    expect(saysItChanged('Homework updated.'), isTrue);
    expect(saysItChanged('The plan was last updated in May, says the note.'), isFalse);
    expect(wantsSameFor('And the same for joins.'), isTrue);
    expect(wantsSameFor('Und dasselbe für 70 °C, das waren 2,9 s.'), isTrue);
    expect(wantsSameFor('Are these the same?'), isFalse);
    expect(restOfRange('I have read up to page 27, update the homework.', '- [ ] read pages 20 to 34', '- [ ] read pages 20 to 27'), contains('28 to 34'));
    expect(restOfRange('Ich habe bis Seite 27 gelesen.', 'Seiten 20-34 lesen', 'Seiten 20-27 lesen'), contains('28 to 34'));
    expect(restOfRange('We only have to read up to page 27.', 'pages 20 to 34', 'pages 28 to 34'), isEmpty);
    for (final m in ['whats teh diffrence betwen climat and wether', 'waht does it mean', 'wat is a join', 'explane the last part to me', 'wich one is bigger here']) {
      expect(tellsFact(m), isFalse, reason: m);
    }
    for (final m in ['Wheat is missing in the table', 'Chen plays Claudius.', 'Whales are mammals too']) {
      expect(tellsFact(m), isTrue, reason: m);
    }
    expect(asksForChange('Una de las fórmulas está mal, corrígela.'), isTrue);
    for (final a in ['La fórmula del círculo se ha corregido a r^2.', 'He añadido la línea.', 'Botticelli è stato aggiunto alla lista degli artisti.', 'Berthe Morisot a été ajoutée à la liste.']) {
      expect(saysItChanged(a), isTrue, reason: a);
    }
    for (final a in ['He is the author.', 'La guerra empieza en 1936.', 'La note ne mentionne pas son œuvre.']) {
      expect(saysItChanged(a), isFalse, reason: a);
    }
    for (final m in ['Answer the question at the end and move the numbers to the top.', 'Explain the first line and delete the second.', 'Erkläre den Satz und lösche die Überschrift.']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    for (final m in ['How do I select a row and delete the others', 'Explain how to add and remove a row', 'What does it mean to add a row and delete the old one?']) {
      expect(asksForChange(m), isFalse, reason: m);
    }
    expect(saysItChanged('Methane is stronger. The list of CO2 concentrations has been moved to the top of the note.'), isTrue);
    expect(saysItChanged('El valor es 9.\n\nHe actualizado la línea del ejercicio.'), isTrue);
    const plants = '# Photosynthese\n## Lichtreaktion\n- macht ATP\n\n## Calvin-Zyklus\n- macht Zucker';
    expect(onlyInAnswer('# Photosynthese\n## Lichtreaktion\n- macht ATP\n## Calvin-Zyklus\n- macht Zucker\n- Ort: Stroma', plants), ['- Ort: Stroma']);
    expect(onlyInAnswer(plants, plants), isEmpty);
    expect(onlyInAnswer('## Lichtreaktion\nSie braucht Licht.', plants), isEmpty);
    for (final m in ['Those two as well.', 'Die beiden auch.', 'Both, please.', 'Ces deux aussi']) {
      expect(wantsBoth(m), isTrue, reason: m);
    }
    for (final m in ['Which of the two is right?', 'Two minutes are enough', 'Add two examples']) {
      expect(wantsBoth(m), isFalse, reason: m);
    }
    expect(copiesContext('The note is called "Notes".\nToday is Wednesday, 2026-12-30.'), isTrue);
    expect(copiesContext('Today is a good day.'), isFalse);
    const quiz = 'Which office was in charge of the money?';
    for (final m in ['The praetor.', 'The consul?', 'Der Konsul?', 'quaestor']) {
      expect(answersIt(m, quiz), isTrue, reason: m);
    }
    for (final m in ['What is a consul?', 'Why?', 'And the consul?', 'waht is that?', 'Delete the first line.']) {
      expect(answersIt(m, quiz), isFalse, reason: m);
    }
    expect(answersIt('The consul?', 'Do you want to know more?'), isFalse);
    expect(asksForChange('Mach aus dem, was noch beiliegen muss, Aufgaben.'), isTrue);
    expect(wantsBack('Nein, die Liste war besser.'), isTrue);
    expect(wantsBack('The old list was better?'), isFalse);
    expect(wantsBack('My exam was better than I thought'), isFalse);
    expect(saysItChanged('**Note wurde aktualisiert.**'), isTrue);
    expect(wrongShift('The paper is due a week later.', 'Due: 14 February', 'Due: 6 January 2027')?.now, '21.2.');
    expect(wrongShift('The paper is due a week later.', 'Due: 14 February', 'Due: 21 February'), isNull);
    expect(wrongShift('Die Prüfung wurde um zwei Wochen verschoben.', 'Prüfung am 14. Januar', 'Prüfung am 21. Januar')?.now, '28.1.');
    expect(wrongShift('L’examen est une semaine plus tôt.', 'Jeudi 8 janvier', 'Jeudi 1 janvier'), isNull);
    expect(wrongShift('The paper is due on 6 January.', 'Due: 14 February', 'Due: 6 January'), isNull);
    const offer = 'Shall I add that to your note?';
    for (final m in ['yes please', 'Sure!', 'ja gerne', 'ok, do it']) {
      expect(acceptsChange(m, offer), isTrue, reason: m);
    }
    for (final m in ['no thanks', 'yes, but later', 'The consul', 'yes?']) {
      expect(acceptsChange(m, offer), isFalse, reason: m);
    }
    expect(acceptsChange('Ja bitte', 'Soll ich das in deine Notiz schreiben?'), isTrue);
    expect(acceptsChange('yes', 'Do you want to know more?'), isFalse);
    expect(acceptsChange('yes', 'Does the left ventricle add pressure?'), isFalse);
    for (final m in ['Next one.', 'Nächste Frage bitte', 'Weiter', 'next question please', 'Suivante']) {
      expect(wantsNext(m), isTrue, reason: m);
    }
    for (final m in ['Next week is the exam', 'The next line is wrong', 'Another example']) {
      expect(wantsNext(m), isFalse, reason: m);
    }
    expect(wantsHint('Can I have a hint?'), isTrue);
    expect(wantsHint('Add a hint to the note.'), isFalse);
    expect(saysItChanged('Added to the note:\n\n# Deflation'), isTrue);
    expect(saysItChanged('Ich füge die fehlende Zeile hinzu: voir'), isTrue);
    expect(turnsInto('Mach aus dem, was noch beiliegen muss, Aufgaben.'), isTrue);
    expect(turnsInto('Make three tasks for the exam.'), isFalse);
    const plan = '1. Les causes\n2. Les grandes dates\n3. Bonaparte';
    for (final m in ['Le deuxième point est trop long.', 'Make the answer shorter.', 'Shorten the second point.', 'Der zweite Punkt ist zu lang.']) {
      expect(aboutLastAnswer(m, plan), isTrue, reason: m);
    }
    for (final m in ['The second paragraph is too long.', 'Make the note shorter.', 'Delete the second point.', 'Shorten the fourth point.', 'My essay is too long']) {
      expect(aboutLastAnswer(m, plan), isFalse, reason: m);
    }
    expect(aboutLastAnswer('Shorten the second point.', 'It has two causes.'), isFalse);
    expect(plainMarks('About 7 items\u3010[Document]\u3011. More <source: [Page 2]>'), 'About 7 items[Document]. More [Page 2]');
    expect(asksIfStillTrue('Is the 7 still what people believe today?'), isTrue);
    expect(asksIfStillTrue('What is still to do today?'), isFalse);
    expect(letsGo('Nach dem Füllen muss man noch das Volumen ablesen.'), isFalse);
    expect(letsGo('I do not need the part about joins.'), isTrue);
    for (final m in ['Put the first one in the critique, but in your own words shorter.', 'Bitte ergänze einen Punkt bei den Terminen.', 'Ajoute un exemple au conditionnel.']) {
      expect(onlyPutsIn(m), isTrue, reason: m);
    }
    for (final m in ['Put a better word in place of this one.', 'Add the sums and delete the old ones.', 'Schreib den Satz um.', 'Tidy up the list.', 'Put only the first one there.']) {
      expect(onlyPutsIn(m), isFalse, reason: m);
    }
    expect(resemblesOne('- too strict (the murderer at the door)', ['- ignores outcomes, even horrible.']), isFalse);
    expect(resemblesOne('2. Dracula (Stoker)', ['1. Dracula']), isTrue);
    for (final m in ['voir fehlt noch', 'recessive is missing in the terms', 'J’ai oublié le beurre dans la liste.', 'Falta la columna de él.']) {
      expect(saysMissing(m), isTrue, reason: m);
    }
    expect(saysMissing('A line is missing, remove the old one instead.'), isFalse);
    expect(saysMissing('What is missing?'), isFalse);
    const periods = '| cm | s |\n|---|---|\n| 25 | 1.0 |\n| 50 | 1.4 |\n| 100 | 2.0 |';
    expect(rowBefore(periods, '| 75 | 1.7 |', '| 100 | 2.0 |'), '| 50 | 1.4 |');
    expect(rowBefore(periods, '| 75 | 1.7 |', '| 50 | 1.4 |'), isNull);
    expect(rowBefore(periods, '| 125 | 2.2 |', '| 100 | 2.0 |'), isNull);
    for (final m in ['No, directly below the line about ribosomes.', 'Nein, unter die Überschrift Keys.', 'Rather under causes.', 'no, at the top', 'Non, après la première ligne']) {
      expect(namesOtherPlace(m), isTrue, reason: m);
    }
    for (final m in ['No, I meant the second title', 'Under causes there is a typo', 'No, keep the kilometres', 'No, after all it was right?']) {
      expect(namesOtherPlace(m), isFalse, reason: m);
    }
    for (final m in ['One argument is on both sides. Leave it only where it speaks for phones.', 'Ein Beispiel steht doppelt da, nimm eines weg.', 'Remove the duplicate']) {
      expect(speaksOfDouble(m), isTrue, reason: m);
    }
    for (final m in ['It is there twice, delete both of them.', 'Delete the first line.']) {
      expect(speaksOfDouble(m), isFalse, reason: m);
    }
    expect(saysItChanged('Added the idea to the note.'), isTrue);
    expect(saysItChanged('I have added the July entry to the Calendar.'), isTrue);
    for (final m in ['When is the final exam?', 'Wann ist die Prüfung?', 'Quand est-ce que je dois rendre le travail ?', 'What room is the seminar in?']) {
      expect(asksOwnDate(m), isTrue, reason: m);
    }
    for (final m in ['When did the revolution begin?', 'Wo liegt Rom?', 'What is on the exam?']) {
      expect(asksOwnDate(m), isFalse, reason: m);
    }
    expect(asksWhy('Pourquoi la faim ?'), isTrue);
    expect(asksWhy('Tell me why.'), isFalse);
    for (final m in ['too complicated', 'Das ist mir zu lang', 'Mit Uhrzeit bitte.', "That's still too long"]) {
      expect(aboutLastAnswer(m, 'We invite you to the party.'), m != 'Das ist mir zu lang', reason: m);
    }
    for (final m in ['as a table please', 'Als Tabelle bitte', 'In einem Satz.', 'en una tabla, por favor']) {
      expect(aboutLastAnswer(m, 'G major: G A B C D E F#'), isTrue, reason: m);
    }
    expect(aboutLastAnswer('The vocabulary as a table please', 'G major: G A B C D E F#'), isFalse);
    expect(aboutLastAnswer('Too much sugar in the cake', 'It is a cake.'), isFalse);
    for (final m in ['I do not agree.', "I don't think so", 'Das sehe ich anders.', 'Je ne suis pas d’accord']) {
      expect(disagrees(m), isTrue, reason: m);
      expect(tellsFact(m), isFalse, reason: m);
    }
    expect(disagrees('I do not agree with the second line, delete it and write that lying can be right.'), isFalse);
    for (final m in ['Noch ein Fehler: der Faden dehnt sich.', 'One more reason: it is cheaper.', 'Encore une date : 1804, Napoléon empereur']) {
      expect(asksForChange(m), isTrue, reason: m);
    }
    for (final m in ['Noch eine Frage: warum ist das so', 'One more thing: thank you', 'Another example', 'Noch ein Fehler: ist das wahr?']) {
      expect(asksForChange(m), isFalse, reason: m);
    }
    for (final m in ['dont get it', 'I still don’t understand that', 'Das verstehe ich nicht.', 'Je ne comprends pas', 'No lo entiendo', 'Non ho capito']) {
      expect(notUnderstood(m), isTrue, reason: m);
    }
    for (final m in ['I do not understand the second line, write it simpler', 'Mark what I did not understand']) {
      expect(notUnderstood(m), isFalse, reason: m);
    }
    for (final m in ['Eso ya lo hice el año pasado.', 'I already know that one', 'Das kenne ich schon', 'Je l’ai déjà vu']) {
      expect(hadThat(m), isTrue, reason: m);
    }
    for (final m in ['I already did the chapter on joins', 'Ya tengo el cargador.', 'Did I already do that?']) {
      expect(hadThat(m), isFalse, reason: m);
    }
    expect(tellsFact('After greeting the patient you also have to explain what you do.'), isTrue);
    expect(tellsFact('You have to explain that to me.'), isFalse);
    expect(tellsFact('What do you have to do after greeting?'), isFalse);
    expect(addedOnceMore(['- blood pressure: 120/80'], 'Pulse 112, breathing 24', 'Pulse 112, breathing 24, blood pressure 140/90'), 'blood pressure');
    expect(addedOnceMore(['- blood pressure'], '- blood pressure', '- blood pressure: 120/80'), isNull);
    expect(addedOnceMore(['- voir: j’ai vu'], '', '- partir: je suis parti'), isNull);
    for (final m in ['Write an invitation to our next meeting for new members. Just here, not in the note.', 'Fais-moi un plan pour cet exposé, ici dans le chat.', 'Schreib mir eine kurze Einladung, nur hier.', 'Write a poem about it, not in the note']) {
      expect(onlyHere(m), isTrue, reason: m);
      expect(asksForChange(m), isFalse, reason: m);
    }
    for (final m in ['Not in the note under causes, but under effects.', 'Put that in the note.', 'Delete only here the last word']) {
      expect(onlyHere(m), isFalse, reason: m);
    }
    expect(asksWeb('Add more info about Greek history. Look it up on the web.'), isTrue);
    expect(asksWeb('Suche das im Internet'), isTrue);
    expect(asksWeb('Add a line about the spider web'), isFalse);
    expect(deniedIn('Je le fais avec Hugo, pas avec Léa.', '10 minutes, avec Léa', '10 minutes, avec Hugo, pas avec Léa'), 'pas avec Léa');
    expect(deniedIn('Je le fais avec Hugo, pas avec Léa.', '10 minutes, avec Léa', '10 minutes, avec Hugo'), isNull);
    const due = 'Put the to-dos in the order of their due dates, leave everything else.';
    expect(daysOutOfOrder(due, '## To do\n- [ ] lab (Tuesday)\n- [ ] maths (Friday)\n- [x] read (Wednesday)'), contains('"- [x] read (Wednesday)" comes before "- [ ] maths (Friday)"'));
    expect(daysOutOfOrder(due, '- [ ] lab (Tuesday)\n- [x] read (Wednesday)\n- [ ] maths (Friday)'), isEmpty);
    expect(daysOutOfOrder('Sort the list by name.', '- b (Friday)\n- a (Monday)'), isEmpty);
    expect(rowBefore('| a | b |\n|---|---|\n| 25 | 1.0 |\n| 50 | 1.4 |\n| 100 | 2.0 |', '75 | 1.7', '100'), '| 50 | 1.4 |');
    const lengths = '| a | b |\n|---|---|\n| 25 | 1.0 |\n| 50 | 1.4 |\n| 100 | 2.0 |';
    expect(rowBefore(lengths, '75 | 1.7 |', '100 | 2.0 |'), '| 50 | 1.4 |');
    expect(asRow(lengths, '75 | 1.7 |'), '| 75 | 1.7 |');
    expect(asRow(lengths, '| 75 | 1.7'), '| 75 | 1.7 |');
    expect(asRow(lengths, 'a | b | c'), 'a | b | c');
    expect(asRow('no table', '75 | 1.7'), '75 | 1.7');
    const rules = '## Regeln\n- Musik bis 22 Uhr\nz. B. leise.\n\nVermieter kommt am 8. Januar um 10 Uhr';
    expect(withoutAddedStop(rules, 'Vermieter kommt am 8. Januar um 10 Uhr.'), 'Vermieter kommt am 8. Januar um 10 Uhr');
    expect(withoutAddedStop(rules, 'Musik bis 22 Uhr.'), 'Musik bis 22 Uhr');
    expect(withoutAddedStop(rules, 'z. B. leise.'), 'z. B. leise.');
    expect(withoutAddedStop(rules, 'Vermieter kommt.'), 'Vermieter kommt.', reason: 'only a part of the line');
    expect(isTheQuestion('what is a kernel, one line under the dim line', 'what is a kernel'), isTrue);
    expect(isTheQuestion('what is a kernel, one line under the dim line', 'kernel: all that is sent to 0'), isFalse);
    expect(isTheQuestion('Add "what is a kernel" to the questions', 'what is a kernel'), isFalse);
    expect(newNotIn('sheet 5 done, sheet 6 is new', '- [x] sheet 5'), contains('"sheet 6"'));
    expect(newNotIn('sheet 5 done, sheet 6 is new', '- [x] sheet 5\n- [ ] Sheet 6'), '');
    expect(newNotIn('Blatt 5 fertig und Blatt 6 ist neu', '- [x] Blatt 5\n- [ ] Blatt 60'), contains('"Blatt 6"'));
    expect(newNotIn('Is chapter 6 new?', ''), '');
    expect(saysItChanged('Die Zeile „Vermieter kommt um 10 Uhr“ wurde durch\n„Vermieter kommt später“ ersetzt.'), isTrue);
    expect(saysItChanged('Die Regel steht im Abschnitt Regeln.'), isFalse);
    const poem = '- métaphore : « l’océan des âges »\n« Ô temps, suspends ton vol ! »';
    expect(misquoted(poem, '- personnification : « Le temps qui s’enfuit, suspend son vol »'), contains('Ô temps, suspends ton vol !'));
    expect(misquoted(poem, '- personnification : « Ô temps, suspends ton vol ! »'), '');
    expect(misquoted(poem, '« Ô temps, suspends ton vol »'), '');
    expect(misquoted(poem, '« Un seul être vous manque, et tout est dépeuplé »'), '');
    expect(swallowsStep('Il faut graisser la poêle avant de cuire.', '4. Cuire', '4. Graisser la poêle avant de cuire'), isTrue);
    expect(swallowsStep('You have to grease the pan before frying.', '- Frying', '- Grease the pan before frying'), isTrue);
    expect(swallowsStep('Il faut graisser la poêle avant de cuire.', '4. Cuire', '4. Cuire 2 minutes'), isFalse);
    expect(swallowsStep('Write step 4 out.', '4. Cuire', '4. Graisser la poêle avant de cuire'), isFalse);
    const weekend = 'Ja, aber nur am Wochenende bis 23 Uhr.';
    expect(losesRule(weekend, 'Musik bis 22 Uhr.', 'Musik bis 23 Uhr, nur am Wochenende.'), isTrue);
    expect(losesRule(weekend, 'Musik bis 22 Uhr.', 'Musik bis 22 Uhr, am Wochenende bis 23 Uhr.'), isFalse);
    expect(losesRule('Ja, aber bis 23 Uhr.', 'Musik bis 22 Uhr.', 'Musik bis 23 Uhr.'), isFalse);
    const cell = 'Mitochondrien: ATP, Kraftwerk';
    expect(saidAlready(['Mitochondrien haben eine Doppelmembran.'], cell, '$cell, Doppelmembran'), isNotNull);
    expect(saidAlready(['Mitochondrien haben eine Doppelmembran.'], cell, '$cell, eigene DNA'), isNull);
    expect(saidAlready(['Ribosomen: Doppelmembran'], cell, '$cell, Doppelmembran'), isNull);
    const figures = '- métaphore : « l’océan des âges »\n- personnification :\n- « Ô temps »\n\n## Citation';
    expect(stillEmpty('Complète la personnification avec un exemple.', figures, '- « Ô temps »'), contains('"- personnification :"'));
    expect(stillEmpty('Ajoute un exemple.', figures, '- « Ô temps »'), '');
    expect(stillEmpty('Complète la personnification.', figures.replaceFirst(':\n- « Ô', ': « Ô'), '« Ô temps »'), '');
    const shopping = '- mascarpone\n- uova\n- caffè', posters = '1. Our Town: a play about all of us\n2. Come and see Our Town';
    expect(aboutLastAnswer('Senza il caffè, ce l’ho già.', shopping), isTrue);
    expect(aboutLastAnswer('Senza il cacao, non mi piace per niente.', shopping), isFalse);
    expect(aboutLastAnswer('Senza il caffè nella ricetta, per favore.', shopping), isFalse);
    expect(aboutLastAnswer('The second one, but with the date.', posters), isTrue);
    expect(aboutLastAnswer('The second one, but with the date.', 'It is on Monday.'), isFalse);
    expect(aboutLastAnswer('Take the second and add it to the examples.', posters), isFalse);
    for (final r in ['Siamo in 8.', 'We are eight people now.', 'Wir sind jetzt zu 6.', 'On est 10.']) {
      expect(rescales(r), isTrue, reason: r);
    }
    for (final r in ['We are 8 minutes late.', 'We are in room 8.', 'Siamo in ritardo.']) {
      expect(rescales(r), isFalse, reason: r);
    }
    const steps = '3. Reposer\n4. Il faut graisser avant de cuire.\n5. Cuire';
    expect(withItsNumber(steps, '4. Cuire'), '5. Cuire');
    expect(withItsNumber(steps, '5. Cuire'), '5. Cuire');
    expect(withItsNumber(steps, '4. Servir'), '4. Servir');
    expect(withoutYes('Ja: die Zusammenarbeit zu fördern.', '- Ja: die Zusammenarbeit zu fördern.'), '- die Zusammenarbeit zu fördern.');
    expect(withoutYes('Ja: die Zusammenarbeit.', '- die Zusammenarbeit'), isNull);
    expect(withoutYes('Die Zusammenarbeit.', '- Ja: 5 Stimmen'), isNull);
    expect(namesOtherPlace('That belongs at the very top.'), isTrue);
    expect(namesOtherPlace('That goes well with the text.'), isFalse);
    expect(saysItChanged('Yes, a line under Causes is right. I will add “- wages rise” under Causes.'), isTrue);
    expect(acceptsChange('yes but shorter', 'It means this. Should I add that to your note?'), isTrue);
    expect(acceptsChange('Ja, aber nur am Wochenende bis 23 Uhr.', 'Soll ich die Regel für euch anpassen?'), isTrue);
    expect(acceptsChange('Ja, aber später', 'Soll ich die Regel für euch anpassen?'), isFalse);
    expect(acceptsChange('Yes, but why?', 'Should I add that to your note?'), isFalse);
    expect(asksForChange('what is a kernel, one line under the dim line'), isTrue);
    expect(asksForChange('What is a kernel, in one line?'), isFalse);
    expect(aboutLastAnswer('Trop long pour un oral de 5 minutes.', '1. Lamartine\n2. Le temps'), isTrue);
    expect(goesFurther('Und im Plural?'), isTrue);
    expect(goesFurther('Is it the same in the plural?'), isFalse);
    expect(asksForChange('Answer what is unclear to me, in the note.'), isTrue);
    expect(asksForChange('Beantworte die offene Frage, direkt in der Notiz.'), isTrue);
    expect(asksForChange('Answer the question in the note'), isFalse);
    for (final a in ['Note updated.', 'I’ve added the line `total = sum(xs)` to the note.', 'Ich habe die Zeile in der Notiz ergänzt.']) {
      expect(saysItChanged(a), isTrue, reason: a);
    }
    for (final a in ['The note says that joins are fast.', 'I would add it to the note under Keys.', 'Note that a join is fast.']) {
      expect(saysItChanged(a), isFalse, reason: a);
    }
    expect(asksToAdd('Write an opening for my part and put it there.'), isTrue);
    expect(asksToAdd('Rewrite the opening of my part.'), isFalse);
    expect(asksToAdd('Schreib den Satz um.'), isFalse);
    expect(wipesLine('I open the debate. Two minutes.', 'Good morning, everyone. Phones belong in schools.'), isTrue);
    expect(wipesLine('I open the debate. Two minutes.', 'I open the debate. Two minutes.\nGood morning.'), isFalse);
    expect(wipesLine('I open the debate. Two minutes.', 'Good morning, I would like to open the debate on phones.'), isTrue);
    expect(wipesLine('- 1789: storming of the Bastille', '- 1789: storming of the Bastille on 14 July'), isFalse);
    expect(wipesLine('My opening goes here:', 'Good morning, everyone.'), isFalse);
    expect(asksForChange('Group the plants by how often they need water.'), isTrue);
    expect(asksForChange('Group theory in one sentence'), isFalse);
    expect(asksForSpelling('Fix the spelling mistakes in my note'), isTrue);
    expect(asksForSpelling('Korrigiere die Rechtschreibung'), isTrue);
    expect(asksForSpelling('What is a spell checker made of a trie?'), isFalse);
    expect(asksForSpelling('Add who Calvin was'), isFalse);
    expect(namesHandwriting('Correct my handwritten remark about locks'), isTrue);
    expect(namesHandwriting('Korrigiere meine Handschrift'), isTrue);
    expect(namesHandwriting('Write that down by the way'), isFalse);
  });

  test('a short correction right after a change', () {
    for (final m in ['I did not want that in my note.', 'Das wollte ich nicht.', 'Shorter please, one sentence is enough.', 'No, I meant in the section about keys.', 'And the same for joins.', 'Under Transactions instead', 'Bitte etwas kürzer', 'Nein, unter Schlüssel', 'Plus court', 'Más corto', 'Più corto']) {
      expect(correctsChange(m), isTrue, reason: m);
    }
    for (final m in ['I did not understand that.', 'No thanks', 'And why is that?', 'And what is a join', 'Thanks', 'Tell me more about joins', 'Nice', 'In the lecture, what was said', '']) {
      expect(correctsChange(m), isFalse, reason: m);
    }
  });

  test('what only says to go on', () {
    for (final m in ['yes', 'Yes, please', 'go on', 'Go on with the rest', 'do it', 'ja bitte', 'mach weiter', 'oui', 'sí', 'vai avanti', 'continue']) {
      expect(goesOn(m), isTrue, reason: m);
    }
    for (final m in ['no', 'what?', 'yes but delete the last page', 'the second one', '']) {
      expect(goesOn(m), isFalse, reason: m);
    }
  });

  test('many ways to say it: requests in other words than add, change and delete, and questions that sound like them', () {
    const requests = [
    'Bring some order into this note with headings, but keep everything I wrote.', 'Structure this note.', 'Give this note a structure.', 'Give this section a better title.', //
    'Get rid of the last paragraph.', 'Take out the line about locks.', 'Take the second sentence out.', 'Drop the last bullet point.', 'Cut this down to three sentences.', //
    'Cut the last paragraph.', 'Include an example under Joins.', 'Start a new section about indexes.', 'Break this up into bullet points.', 'Break the long paragraph into two.', //
    'Combine the two lists.', 'Join the two paragraphs.', 'Copy the first line to the end.', 'Fill in the missing definitions.', 'Fill the table with the values from above.', //
    'Cross out the third task.', 'Check off the first to-do.', 'Check the box for sheet 3.', 'Untick free fall.', 'Leave out the example.', 'Spell out the abbreviations.', //
    'Use headings in this note.', 'Group the bullet points by topic.', 'Separate the two topics with a heading.', 'Switch the first two lines.', 'Exchange the two sections.', //
    'Flip the order of the list.', 'Alphabetise the list.', 'Note down that the exam is on Friday.', 'Jot down that the exam is on Friday.', 'Prepend a summary.', 'Polish this paragraph.', //
    'Can the second paragraph be shorter?', 'Could you maybe shorten this?', "I'd like a heading above the list.", 'I want the list sorted.', 'I need a table of the three joins under Joins.', //
    'There should be a heading above the list.', 'The title should be Databases II.', 'This paragraph needs to be shorter.', 'My note needs headings.', 'Bring Ordnung in die Notiz.', //
    'Bring die Liste in die richtige Reihenfolge.', 'Strukturiere die Notiz.', 'Teile den Absatz in zwei.', 'Fasse die beiden Listen zusammen und schreib sie unter Joins.', //
    'Streich den letzten Satz.', 'Streiche die Zeile über Locks.', 'Nimm sie raus.', 'Die Hausaufgaben sind erledigt, nimm sie raus.', 'Hak die erste Aufgabe ab.', 'Pack die Definition unter Keys.', //
    'Notiere, dass die Prüfung am Freitag ist.', 'Gib der Notiz einen besseren Titel.', 'Ich möchte eine Überschrift über der Liste.', 'Der Titel soll Datenbanken heissen.', //
    'Mach daraus eine Liste.', "Mets de l'ordre dans cette note.", 'Structure cette note.', 'Enlève la dernière phrase.', 'Barre la dernière tâche.', 'Coche la première tâche.', //
    'Donne un meilleur titre à cette note.', 'Regroupe les points par thème.', 'Pon orden en esta nota.', 'Estructura esta nota.', 'Marca la primera tarea.', 'Tacha la última línea.', //
    'Junta las dos listas.', 'Dale un título mejor.', 'Metti ordine in questa nota.', 'Struttura questa nota.', 'Unisci le due liste.', 'Dividi il paragrafo in due.', 'Spunta il primo compito.', //
    'Dai un titolo migliore a questa nota.', 'Get rid of the empty lines.', 'Take the example out of the first section.', 'Cut the introduction a bit.', 'Drop the second heading.', //
    'Merge both lists into one.', 'Give each section a short title.', 'Put this in order please.', 'Could you perhaps move the table up?', 'The list is wrong, correct it.', //
    "That's outdated, delete it.", "I'd like a short summary section at the top of my note.", 'I want this paragraph shorter.', 'My notes need more structure.', 'The second heading should be called Indexes.', //
    'Break this into three paragraphs.', 'Split it into two sections.', 'Copy the definition below the table.', 'Check the box next to sheet 4.', 'Leave out the last sentence.', //
    'Swap the first and the last row.', 'Bitte bring die Punkte in eine sinnvolle Reihenfolge.', 'Der zweite Absatz ist zu lang, kürze ihn.', 'Lass den letzten Satz weg.', //
    'Gib dem Abschnitt eine Überschrift.', 'Teil die Notiz in zwei Abschnitte auf.', 'Ich brauche eine Tabelle unter dem ersten Absatz.', 'Kannst du vielleicht die Liste sortieren?', //
    'Sépare la note en deux sections.', 'Donne un titre à chaque section.', 'Le titre est faux, corrige-le.', 'Divide la nota en dos secciones.', 'Ponle un título a la nota.', //
    'Está mal, corrígelo.', 'Dividi la nota in due sezioni.', 'Il titolo è sbagliato, correggilo.', 'Take the second bullet out, it is wrong.', 'Get rid of everything below the table.', //
    'Give the note a proper structure.', 'Bring the two definitions together under Keys.', 'The dates are wrong, fix them.', "I'd like another heading before the exam part.", //
    'This section needs a title.', 'Break the text into short paragraphs.', 'Perhaps move the summary to the top.', 'Fill in the gaps in the table.', 'Could the title be shorter?', //
    'Structure this page a bit better.', 'Die Liste ist durcheinander, sortiere sie.', 'Nimm den zweiten Punkt raus.', 'Gib jedem Kapitel eine Überschrift.', 'Bring bitte Ordnung in das Ganze.', //
    'Streich alles, was doppelt ist.', "Mets les points dans l'ordre.", 'La liste est fausse, corrige-la.', 'Pon la tabla debajo del título.', 'Dai un titolo a questa sezione.',
    ];
    const more = ['Fill in the missing translations.', 'Fill out the table.', 'Complete the definitions.'];
    expect([for (final r in more) if (!asksForChange(r)) r], isEmpty);
    const questions = [
    'Bring me up to speed on joins.', 'What does this bring?', 'Give me an example of a join.', 'Give me a summary.', 'Give an example of a left join.', 'Give the definition of a primary key.', //
    'Take me through the proof.', 'Take a look at my solution.', 'Take the first formula: why is it squared?', 'Drop me a hint.', 'Break it down for me.', 'Break this down for me, please.', //
    'Break down the proof.', 'Use the formula to find s for t = 3.', 'Use an example to explain joins.', 'Use simple words.', 'Check my solution.', 'Check the worked example.', //
    'Check this for mistakes.', 'Combine the two formulas, what do you get?', 'Compare the two lists.', 'Group theory: what is a normal subgroup?', 'Structure of a cell?', //
    'Structure and function of the membrane', 'Note that I have not had integrals yet. What is this?', 'Note taking tips?', 'Cut to the chase.', 'Include sources in your answer.', //
    'Leave the maths out and explain it simply.', 'Start with the basics.', 'Start a quiz.', 'Start from the definition and explain it.', 'Fill me in on what I missed.', 'Clarify the second sentence.', //
    'Spell it out for me.', 'Switch to German.', 'Switch statements in Java?', 'I need help with joins.', 'I need an explanation of joins.', 'I want to understand joins.', //
    "I'd like an example.", 'I want a simple explanation.', 'Should there be a heading above the list?', 'Why does this paragraph need to be shorter?', 'The exam is on Friday.', //
    'The answer should be 5, right?', 'What should the title be?', 'What needs to be in the summary?', 'My note says 40 m, is that right?', 'Can the primary key be empty?', //
    'Could the table have no key?', 'Can a list be sorted in linear time?', 'Join the tables orders and customers: what is the SQL?', 'Copy that.', 'Teile und herrsche: was ist das?', //
    'Teile mir mit, wann die Prüfung ist.', 'Gib mir ein Beispiel.', 'Gib ein Beispiel für einen Join.', 'Gib die Definition von Zelle.', 'Nimm an, t = 3. Was ist s?', 'Nimm die erste Formel: was bedeutet a?', //
    'Notiere ich das richtig?', 'Ich möchte wissen, was ein Join ist.', 'Ich möchte ein Beispiel.', 'Was soll der Titel sein?', 'Soll der Titel kürzer sein?', 'Bring mir Joins bei.', //
    'Bring mich auf den neuesten Stand.', 'Struktur der Zelle?', 'Pack das Thema einfach an, wo fange ich an?', 'Donne-moi un exemple.', 'Donne un exemple de jointure.', 'Structure de la cellule ?', //
    "Note de cours, c'est quoi le thème ?", 'Compare les deux listes.', 'Dame un ejemplo.', 'Da un ejemplo de join.', 'Estructura de la célula?', 'Marca la diferencia: ¿qué es un join?', //
    'Dammi un esempio.', 'Struttura della cellula?', 'Dai, spiegami i join.', 'Compara las dos listas.', 'Take the last paragraph and explain it to me.', 'Take each point and quiz me on it.', //
    'Leave the note as it is, just answer: what is a key?', 'Break the definition down for me.', 'Break the second paragraph down so I understand it.', 'Include an example in your explanation.', //
    'Include the page number in the answer.', 'Copy, thanks!', 'Combine these ideas into an explanation.', 'Separate chaining or open addressing, which is faster?', 'Cut elimination: what is it?', //
    'Drop the formalities and tell me the point.', 'Fill me in on the last chapter.', 'Group these words by meaning for me?', 'I need a list of topics to study.', 'I need the definition of entropy.', //
    'I want a table that compares the joins.', 'I need an example of this.', 'I want to be better at maths.', 'The title of my note is confusing me.', 'This paragraph should be about osmosis, is it?', //
    'The first line is the definition.', 'The note must be from last week.', 'My note is missing something, what is it?', 'Can the list be empty?', 'Can the first line be true?', //
    'Start the next topic.', 'Start a new topic: what is entropy?', 'Give the title of the book.', 'Give me the title of section 2.', 'Give each step of the proof.', 'Give this some thought: why is it negative?', //
    'Get order of magnitude right: is it 10^3?', 'In a B-tree, split the root, then what happens?', 'When a node is full, split it, but which key goes up?', 'If I move the charge, the field changes. Why?', //
    'To solve it, move the 3 to the other side. Did I get that right?', 'You said I should delete the node, move it up, and rebalance.', 'So I just remove the minus, add it back, and that is it.', //
    'Teile den Kuchen in 8 Stücke, wie viel bekommt jeder?', 'Teil 2 verstehe ich nicht.', 'Bring die Gleichung in die Normalform: wie geht das?', 'Bring das bitte auf den Punkt.', //
    'Lass uns weitermachen.', 'Lass mich raten, 5?', 'Nimm den ersten Satz und erkläre ihn.', 'Ich brauche ein Beispiel.', 'Ich brauche eine Erklärung.', 'Ich möchte eine Liste der Themen.', //
    'Der Titel sagt mir nichts.', 'Der zweite Absatz ist zu schwer.', 'Gib mir die Definition.', 'Gib der Reihe nach alle Schritte an.', 'Die Formel stimmt, oder?', 'Marque de politesse ?', //
    "Donne la définition d'une clé.", 'Coupe le son.', 'Combine les deux idées dans ton explication.', 'Complète ma phrase : la cellule est...', 'Divide 12 entre 4.', 'Combina las dos ideas y explícamelo.', //
    'Da la definición de clave.', 'Dividi 12 per 4.', 'Dai la definizione di chiave.', 'Completa: la cellula è...', 'Copia conforme cosa significa?', 'Structure my learning for this week.', //
    'Exchange rates: how do they work?', 'Polish notation, what is that?', 'Flip a coin 3 times: what is the chance of 3 heads?', 'Take the second bullet, what does it mean?', //
    'Take a guess.', 'Leave it, next question.', 'Leave that out of the discussion: is light a wave?', "The dates are wrong, aren't they?", 'The result is negative, why?', //
    'The proof is long, can you explain the idea?', 'The lecture was fast, so explain it slowly.', 'That is hard, tell me more.', 'This is wrong, right?', 'It is clear now, thanks.', //
    'The cell has a nucleus, what else?', 'Bring an example.', 'Put simply, what is entropy?', 'Get to the point.', 'Fill in the blank: the powerhouse of the cell is...', //
    'Give me three titles for my essay.', 'Give the first three steps.', 'Could the answer be shorter?', 'Can the explanation be simpler?', 'Break it into steps for me: how do I integrate this?', //
    'I would like to see the proof.', 'I need to finish this section today.', 'I need this explained.', 'I want the short version.', 'Die Formel ist lang, was bedeutet sie?', //
    'Das ist schwer, erklär es nochmal.', 'Das ist falsch, oder?', 'Nimm einfach an, dass x positiv ist.', 'Gib mir einen Tipp.', 'Gib mir einen Titel für den Aufsatz.', 'Bring mir den ersten Abschnitt näher.', //
    "C'est difficile, explique encore.", 'Donne-moi un titre pour mon exposé.', 'La fórmula es larga, qué significa?', 'Es difícil, explícalo otra vez.', 'È difficile, spiegalo ancora.', //
    'Dammi la definizione.',
    ];
    expect([for (final r in requests) if (!asksForChange(r)) r], isEmpty, reason: 'these ask for a change');
    expect([for (final q in questions) if (asksForChange(q)) q], isEmpty, reason: 'these do not');
  });

  test('the change that is suggested asks for one in every language', () {
    for (final english in ['Fix the spelling mistakes', 'Make a note that sums up my notes about exams']) {
      for (final words in [english, germanTexts[english]!, frenchTexts[english]!, spanishTexts[english]!, italianTexts[english]!]) {
        expect(asksForChange(words), isTrue, reason: words);
      }
    }
  });

  test('the many short ways to ask for a change, and what sounds like them', () {
    const requests = [
      r'Trag noch eine Messung ein: 60 °C, 4,8 s.',
      r'Trag die Messung bei 60 °C ein.',
      r'Trage bitte noch den Wert 4,8 ein',
      r'Häng unten noch einen Satz an.',
      r'Bau noch ein Beispiel ein.',
      r'Nimm den Punkt mit auf.',
      r'Füg noch eine Zeile hinzu.',
      r'Mach noch eine Zeile dazu.',
      r'Setz noch ein Fragezeichen dahinter.',
      r'Lösch noch die letzte Zeile.',
      r'Tausch die beiden Abschnitte.',
      r'Tausche Zeile 2 und 3.',
      r'Hak den zweiten Punkt ab.',
      r'Rück die Unterpunkte ein.',
      r'Kürz den zweiten Absatz.',
      r'Fass den zweiten Absatz kürzer.',
      r'Formulier den ersten Satz um.',
      r'Formuliere das förmlicher.',
      r'Stell den Absatz an den Anfang.',
      r'Schieb das nach oben.',
      r'Verschieb die Aufgabe ans Ende.',
      r'Ersetz Kinder durch Schüler.',
      r'Ergänz das Datum.',
      r'Übersetz die Notiz ins Englische, direkt in der Notiz.',
      r'Die Messung bei 40 °C stimmt nicht, es waren 12,5 Sekunden.',
      r'Der Wert ist falsch, richtig ist 12,5.',
      r'Das Datum ist falsch, die Prüfung ist am 18. April.',
      r'The value at 40 degrees is wrong, it was 12.5 seconds.',
      r'The date is wrong, it should be 18 April.',
      r'My exam date is not right, it is on the 18th.',
      r'The exam has moved to 18 April, update that.',
      r'Log another measurement: 60 degrees, 4.8 s.',
      r'Enter 4.8 seconds for 60 degrees.',
      r'Record that the exam is on Friday.',
      r'Give me one more row in the table for 60 degrees.',
      r'Stick a heading on top.',
      r'Throw out the last bullet.',
      r'Drop the last bullet.',
      r'Shift the table down below the text.',
      r'Pull the summary up to the top.',
      r'Tack on a sentence about buses.',
      r'Slot in an example after the first rule.',
      r'Trim the second paragraph.',
      r'Tighten up the second paragraph.',
      r'Flesh out the second paragraph.',
      r'Turn it into bullets.',
      r'Lowercase the headings.',
      r'Double the space between the paragraphs.',
      r"La date est fausse, c'est le 18 avril.",
      r'Complète le tableau.',
      r'Rajoute une ligne.',
      r'Échange les deux paragraphes.',
      r'Coupe la dernière phrase.',
      r'La fecha está mal, es el 18 de abril.',
      r'Añade otra fila.',
      r'Completa la tabla.',
      r'Intercambia los dos párrafos.',
      r'La data è sbagliata, è il 18 aprile.',
      r'Completa la tabella.',
      r'Scambia i due paragrafi.',
      r'Schreib noch das Datum dazu.',
      r'Lösch das wieder.',
      r'Mach den Titel grösser.',
      r'Ergänz bei Keys noch ein Beispiel.',
      r'Ersetz a durch g.',
      r'Verschieb das unter Joins.',
      r'Trag den 17. April als Prüfungstermin ein.',
      r'Häng das ans Ende.',
      r'Pack das Beispiel in den ersten Abschnitt.',
      r'Schreib das um.',
      r'Schreib den zweiten Absatz neu.',
      r'Mach daraus eine Liste.',
      r'Mach zwei Absätze draus.',
      r'Kürz das.',
      r'Übernimm das in die Notiz.',
      r'Füge das in die Notiz ein.',
      r'Das soll in die Notiz.',
      r'Das kommt unter Joins.',
      r'Das gehört unter Joins.',
      r'Der Titel fehlt noch, schreib einen.',
      r'In der Tabelle fehlt 60 °C, trag es ein.',
      r'Ich brauche noch eine Spalte für Kelvin.',
      r'Bitte alles auf Deutsch.',
      r'Kannst du die Tabelle ergänzen?',
      r'Könntest du das etwas kürzer machen?',
      r'The table is missing a row for 60 degrees, add it.',
      r'This belongs under Joins.',
      r'That should go under Joins.',
      r'Can you put that in my notes?',
      r'Save that to my note.',
      r'Save this in the note.',
      r'Include that in the note.',
      r'Copy your answer into the note.',
      r'Paste that below the table.',
      r'I need another column for kelvin.',
      r'We need a heading here.',
      r'Could you spell check this?',
      r'Spellcheck my note.',
      r'Bold the key terms.',
      r'Make the key terms bold.',
      r'Color the headings.',
      r'Wrap up the note with a conclusion.',
      r'End the note with a question.',
      r'Start the note with a definition.',
      r'Begin the note with a short summary.',
      r'Fill the empty cells.',
      r'Remove everything after the table.',
      r'Empty the note.',
      r'Clear the page.',
      r'Wipe the note.',
      r'Keep only the first section.',
      r'Keep only the headings.',
      r'Leave only the formulas.',
      r'Cut it down to half.',
      r'Halve the text.',
      r'Change kids to pupils.',
      r'Kids should be pupils everywhere.',
      r'Mets ça dans la note.',
      r"Note que l'examen est vendredi.",
      r'Il manque une ligne, ajoute-la.',
      r'Ponlo en la nota.',
      r'Pasa esto a la nota.',
      r'Mettilo nella nota.',
      r'Salva questo nella nota.',
      r'Schreib unter die Tabelle, dass die Messung bei 40 °C ungenau war.',
      r'Lass die letzte Zeile weg.',
      r'Nimm die letzte Zeile raus.',
      r'Mach die Tabelle schöner.',
      r'Mach das übersichtlicher.',
      r'Mach das Ganze übersichtlicher.',
      r'Bring das in eine Tabelle.',
      r'Setz das Datum oben hin.',
      r'Setz die Überschrift eine Stufe tiefer.',
      r'Dreh die Reihenfolge um.',
      r'Fass die beiden Listen zusammen zu einer.',
      r'Trenn die beiden Themen.',
      r'Teil den Absatz auf.',
      r'Nummerier die Schritte.',
      r'Nummeriere die Schritte.',
      r'Streich den letzten Satz.',
      r'Korrigier meine Rechtschreibung.',
      r'Verbesser die Grammatik.',
      r'Mir fehlt noch ein Fazit, schreib bitte eins.',
      r'Schreib mir das in die Notiz.',
      r'Kannst du das eintragen?',
      r'Kannst du mir das reinschreiben?',
      r'Kannst du noch 60 °C eintragen?',
      r'Könntest du die Überschriften einheitlich machen?',
      r'Es heisst Massenwirkungsgesetz, nicht Massengesetz. Korrigier das.',
      r'Statt a soll da g stehen.',
      r'Number the steps.',
      r'Group the words by topic.',
      r'Reverse the order.',
      r'Split the list by topic.',
      r'Merge both lists.',
      r'Take the last line out.',
      r'Take that back.',
      r'Put it back.',
      r'Bring back the old version.',
      r'Undo that.',
      r'Go back to the previous version.',
      r'I want this as a table with two columns.',
      r'The section about transactions should come first.',
      r'Der Abschnitt über Transaktionen soll an den Anfang.',
      r'Ich hätte das gern als Tabelle.',
      r'Actually, go back to how it was at the very beginning.',
      r'Put everything back to the way it was.',
      r'Mach alles wieder so wie am Anfang.',
      r'Set the title to Kinetics.',
      r'Title it Kinetics.',
      r'Give it a title.',
      r'Make a table out of this.',
      r'Summarise the section in one line below it.',
      r'Add on to that.',
      r'Write that down.',
      r'Put in the date.',
      r'Fix up the table.',
      r'Can you jot that down for me?',
      r'Would you mind adding the date?',
      r"I'd like you to add the date.",
      r'I want the date at the top.',
      r'It should say g, not a.',
      r'Use g instead of a.',
      r'Use commas instead of points.',
      r"Don't forget to add the date.",
      r'Everything in English, please.',
      r'Translate the note into English.',
      r'Translate the whole note.',
      r'Mets la date en haut.',
      r'Remets comme avant.',
      r'Reviens à la version précédente.',
      r'Peux-tu numéroter les étapes ?',
      r'Vuelve a la versión anterior.',
      r'Numera los pasos.',
      r'Numera i passaggi.',
      r'Torna alla versione precedente.',
      r'Kannst du unter Joins noch was zu Cross Joins schreiben?',
      r'Mach die Notiz fertig.',
      r'Schreib den Satz zu Ende.',
      r'Ändere 40 auf 45.',
      r'Mach aus 40 eine 45.',
      r'Lösche alles unter Auswertung.',
      r'Räum die Notiz auf.',
      r'Sortier die Vokabeln nach dem Alphabet.',
      r'Gib den Abschnitten Überschriften.',
      r'Füge nach jedem Absatz eine Leerzeile ein.',
      r'Korrigiere nur die Kommas.',
      r'Schreib alles gross.',
      r'Mach die Formeln schöner.',
      r'Mach eine Checkliste aus den Aufgaben.',
      r'Die Überschrift soll "Kinetik" heissen.',
      r'Die letzte Zeile kann weg.',
      r'Der letzte Absatz kann raus.',
      r'Das Wort Joins bitte fett.',
      r'Alle Überschriften fett.',
      r'Bitte einen Titel.',
      r'Noch ein Beispiel unter Joins, bitte.',
      r'Change 40 to 45.',
      r'Make 40 into 45.',
      r'The last line can go.',
      r'You can delete the last line.',
      r'Remove the part about buses.',
      r'Finish the sentence at the end.',
      r'Finish my note.',
      r'Complete the table.',
      r'Correct only the commas.',
      r'Put everything about joins together.',
      r'Put a line between the sections.',
      r'Write a summary at the end.',
      r'Write three questions below my notes.',
      r'Add what we just discussed.',
      r'Add your explanation to the note.',
      r'Work that into the note.',
      r'Weave that into the second paragraph.',
      r'Append the result.',
      r'Turn the tasks into a checklist.',
      r'Mark the homework as done.',
      r'Highlight the definitions.',
      r'Underline the key terms.',
      r'Rename section two.',
      r'A title, please.',
      r'One more example under Joins, please.',
      r'All headings bold.',
      r'Bold headings please.',
      r"Ajoute ce qu'on vient de dire.",
      r'Tu peux supprimer la dernière ligne.',
      r'Mets les titres en gras.',
      r'La dernière ligne peut partir.',
      r'Termine la phrase.',
      r'Pon los títulos en negrita.',
      r'Quita la última línea.',
      r'Termina la frase.',
      r'Metti i titoli in grassetto.',
      r'Finisci la frase.',
    ];
    const questions = [
      r'Is the value at 40 degrees wrong?',
      r'Stimmt die Messung bei 40 °C nicht?',
      r'Your answer is wrong, it was 1517.',
      r'Deine Antwort stimmt nicht, es war 1517.',
      r'Was that wrong, or should it be 18?',
      r'Trägt die Messung etwas bei?',
      r'Tausch mit mir Ideen aus?',
      r'Was trägt das Subjekt ein?',
      r'Give me one more example.',
      r'Enter the Dragon, what is that film about?',
      r'Record types in Pascal, how do they work?',
      r'Nimm an, es sind 60 Grad. Was passiert?',
      r'Stell dir vor, es sind 60 Grad.',
      r'Fass den zweiten Absatz zusammen.',
      r'Bau mir eine Eselsbrücke.',
      r'Trim functions in Excel, what do they do?',
      r'Drop rate, what is it?',
      r'Shift registers: how do they work?',
      r'The theory is wrong, is it not?',
      r'I think that is wrong, why is it 40?',
      r"Ta réponse est fausse, c'est 1517.",
      r'Tu respuesta está mal, es 1517.',
      r'La tua risposta è sbagliata, è il 1517.',
      r'Coupe du monde 1998, qui a gagné ?',
      r'Mach mir ein Beispiel.',
      r'Nimm mich zum Thema Joins dran.',
      r'Häng ich da vom Subjekt ab?',
      r'Formulier mir eine Frage dazu.',
      r'Nothing is wrong, it was a question.',
      r'Was gehört unter Joins?',
      r'Gehört das unter Joins?',
      r'Das kommt in der Prüfung, oder?',
      r'Das kommt mir bekannt vor.',
      r'What should go under Joins?',
      r'Should that go under Joins?',
      r'What belongs under Joins?',
      r'I need another example.',
      r'I need help with joins.',
      r'Ich brauche noch ein Beispiel.',
      r'Ich brauche Hilfe.',
      r'Keep it short: what is a join?',
      r'Keep only to the note: what is a join?',
      r'Clear, thanks.',
      r'Is the page clear?',
      r'End of the war: when?',
      r'Start with the first question.',
      r'Start with joins.',
      r'Begin with an easy question.',
      r'Fang mit den Joins an.',
      r'Fang an.',
      r'Wrap up: what did we learn?',
      r'Save the date, what does it mean?',
      r'How do I save a note?',
      r'Color theory, what is it?',
      r'We need to know this for the exam.',
      r'Note the difference: which is faster?',
      r'What does the empty cell mean?',
      r'Kannst du die Tabelle erklären?',
      r'Könntest du das etwas genauer erklären?',
      r'Keep going.',
      r'Half of the text is about what?',
      r'Which kids should be pupils?',
      r'Pasa algo si el valor es cero?',
      r'Kids should be in school at eight, what do you think?',
      r'This belongs to which topic?',
      r'Was steht unter der Tabelle?',
      r'Lass uns üben.',
      r'Lass uns mit den Joins anfangen.',
      r'Fass die Notiz zusammen.',
      r'Fass das zusammen.',
      r'Fehlt noch etwas?',
      r'Kannst du mir das erklären?',
      r'Kannst du mich abfragen?',
      r'Setzen wir das Thema fort?',
      r'Mach weiter mit der nächsten Frage.',
      r'Mach es mir einfacher zu verstehen.',
      r'Dreht sich die Erde um die Sonne?',
      r'Number of rows?',
      r'Group theory, what is it?',
      r'Reverse proxies, what are they for?',
      r'Take me through the steps.',
      r'Take the derivative of x squared.',
      r'Take a guess.',
      r'Go back to the previous question.',
      r'I need a table of this for tomorrow, what would you put in it?',
      r'The section about joins should be in the exam, right?',
      r'Get to how it was discovered.',
      r'Wie war es am Anfang?',
      r'Was it like that at the beginning?',
      r'Go back to what you said about joins.',
      r'Use simple words.',
      r'Use an example.',
      r'Use less jargon.',
      r'Would you mind explaining that?',
      r"I'd like you to explain the date.",
      r'I want to understand the date.',
      r'Set theory: what is a union?',
      r'Translate "la maison".',
      r'Translate this sentence for me: la maison est grande.',
      r'What would it look like in English?',
      r'In English, please.',
      r'Auf Deutsch bitte.',
      r'It says g, not a, why?',
      r'Peux-tu expliquer les étapes ?',
      r'Reviens à la question précédente.',
      r'Vuelve a explicarlo.',
      r'Torna alla domanda precedente.',
      r'Bring me up to speed.',
      r'Give me a title idea.',
      r'Give me a hint.',
      r'Kannst du mir noch was zu Cross Joins sagen?',
      r'Gib mir ein Beispiel.',
      r'Gib mir die Formel.',
      r'Noch ein Beispiel bitte.',
      r'Noch eine Frage bitte.',
      r'Alle Formeln?',
      r'Kann die letzte Zeile weg?',
      r'Kann man die Formel kürzen?',
      r'Darf ich das kürzen?',
      r'Can the last line go?',
      r'Can I delete the last line?',
      r'Should I add an example?',
      r'Do I have to change 40 to 45?',
      r'How do I make a checklist?',
      r'One more example, please.',
      r'Another question, please.',
      r'Same question for joins.',
      r'Finish: what is next?',
      r'Mark Twain wrote what?',
      r'Work out the average.',
      r'Work through it with me.',
      r'Complete sentences or bullet points in the exam?',
      r'What can go wrong?',
      r'You can explain it.',
      r'You can ask me now.',
      r"Tu peux m'expliquer ?",
      r'Puedes explicar la última línea?',
      r'Mi puoi spiegare la frase?',
      r'Termina con una pregunta?',
    ];
    expect([for (final r in requests) if (!asksForChange(r)) r], isEmpty, reason: 'these ask for a change');
    expect([for (final q in questions) if (asksForChange(q)) q], isEmpty, reason: 'these do not');
  });

  test('another time or day corrects what was just done', () {
    for (final r in const ['Actually make that the day after tomorrow.', 'Nein, lieber übermorgen.', 'No, on Friday instead.', 'Finalement, à 10 h.', 'Mejor el viernes.', 'Anzi, venerdì.', 'Wait, Thursday.', 'Warte, lieber am Montag.']) {
      expect(correctsChange(r), isTrue, reason: r);
    }
    expect(correctsChange('Wait, explain that again.'), isFalse);
  });

  test('what is wanted of the app beside the text of the note', () {
    for (final r in const [
      'Remind me tomorrow at 8 in the morning to bring my lab coat.', 'remind me about the exam on friday', 'Can you remind me to call Sam?', 'Erinnere mich morgen um 8 an den Laborkittel.',
      'Kannst du mich morgen an die Prüfung erinnern?', 'Rappelle-moi demain à 8 h de prendre ma blouse.', 'Recuérdame mañana a las 8 llevar la bata.', 'Ricordami domani alle 8 di portare il camice.',
      'Cancel the reminder about the plants.', 'Favorisiere diese Notiz', 'Gib der Notiz den Tag Prüfung', 'Plan my learning for the exam', 'Plan learning sessions for this note until next Friday, 30 minutes a day.', 'Plane drei Lerneinheiten für Biologie', 'Block two hours for biology on Monday', 'Mach mir Karteikarten',
      'Hazme tarjetas de esta nota', 'Fammi delle flashcard', 'Get me ready for the exam', 'Bereite mich auf die Prüfung vor', 'Prépare-moi à l’examen', 'Summarise this note in a new note', 'Neue Seite bitte',
      'Copy the formula to the clipboard', 'Hol die gelöschte Notiz zurück', 'I need to buy pens, put it on my to-do list', 'Setz Stifte kaufen auf meine To-do-Liste', 'Mach Seite 2 kariert', 'Empty the trash',
      'Duplicate this page', 'Bookmark this page', 'Note to self: call grandma',
      'Accept all the changes in this note.', 'Reject the tracked changes.', 'Verwirf die Änderungen in dieser Notiz.', 'Nimm alle Änderungen an.', 'Accepte toutes les modifications.', 'Accetta tutte le modifiche.',
      'I missed the last sessions. Plan the sessions of my biology study plan again.', 'Replan my study sessions.', 'Plane meine Lernsitzungen neu.', 'Postpone the lab report until Monday.', 'Push the lab report back by a week.',
      'Remind me 30 minutes before that.', 'Erinnere mich eine Stunde vorher daran.', 'Rappelle-moi une heure avant.', 'Pin this note.', 'Give the note lined paper.', 'Empty page at the end please.',
      'I do not need the milk task any more, delete it.', 'Die Aufgabe mit der Milch brauche ich nicht mehr, lösch sie bitte.', 'Look in my note Biology exercises for what I have to hand in and make a task of it.',
    ]) {
      expect(asksForChange(r), isTrue, reason: r);
    }
    for (final r in const [
      'Remind me what osmosis is', 'Remind me how mitosis works', 'Erinnere mich nochmal: was ist Osmose?', 'Rappelle-moi ce qu’est l’osmose', 'Remind me of the difference.', 'What reminders do I have?',
      'What is in my calendar tomorrow?', 'When is my exam?', 'Give me a summary.', 'Gib mir eine Zusammenfassung', 'How do I make flashcards?', 'What does the plan for the week say?',
      'Pin down the difference between mitosis and meiosis.', 'Keep the changes in mind and explain osmosis.', 'Accept that I am slow. Explain it again.', 'The changes in the climate are fast.', 'Explain the plan again', 'Empty set: what is it?', 'He wanted to look at it and make the task easier.', 'How do I open a note and make a task of it',
    ]) {
      expect(asksForChange(r), isFalse, reason: r);
    }
  });

  test('a line is to be called something', () {
    for (final q in const ['Actually call the vacuole line "Vacuole: stores water and salts".', 'Nenn die erste Überschrift „Zellen“', 'Call it "Cells"']) {
      expect(asksForChange(q), isTrue, reason: q);
    }
    for (final q in const ['Do they call the first stage "prophase"?', 'They call this stage "prophase".']) {
      expect(asksForChange(q), isFalse, reason: q);
    }
  });
}
