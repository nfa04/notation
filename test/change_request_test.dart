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
    // German
    'Mach eine Tabelle daraus', 'Füge eine Zusammenfassung hinzu', 'Korrigiere die Rechtschreibung', 'Kannst du die Fehler korrigieren?', 'Bitte die Überschriften fett machen',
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

  test('what only says to go on', () {
    for (final m in ['yes', 'Yes, please', 'go on', 'Go on with the rest', 'do it', 'ja bitte', 'mach weiter', 'oui', 'sí', 'vai avanti', 'continue']) {
      expect(goesOn(m), isTrue, reason: m);
    }
    for (final m in ['no', 'what?', 'yes but delete the last page', 'the second one', '']) {
      expect(goesOn(m), isFalse, reason: m);
    }
  });

  test('the change that is suggested asks for one in every language', () {
    for (final english in ['Fix the spelling mistakes', 'Make a note that sums up my notes about exams']) {
      for (final words in [english, germanTexts[english]!, frenchTexts[english]!, spanishTexts[english]!, italianTexts[english]!]) {
        expect(asksForChange(words), isTrue, reason: words);
      }
    }
  });
}
