import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/app_request.dart';
import 'package:notes/ai/change_request.dart';
import 'package:notes/ai/note_agent.dart';

void main() {
  test('the tools a request is about by its words', () {
    void has(String request, List<String> tools, {List<String> before = const []}) {
      final got = toolsNamedIn(request, before: before);
      for (final t in tools) {
        expect(got, contains(t), reason: request);
      }
    }

    has('Remind me tomorrow at 8 in the morning to bring my lab coat.', ['reminders.add']);
    has('Erinnere mich eine Stunde vorher daran.', ['reminders.add', 'calendar.events']);
    has('I missed the last sessions. Plan the sessions of my biology study plan again.', ['study.list', 'study.replan']);
    has('Accept all the changes in this note.', ['note.resolveChanges']);
    has('Verwirf die Änderungen in dieser Notiz.', ['note.resolveChanges']);
    has('Tag this note with exam', ['note.addTags']);
    has('Move page 3 to the front.', ['pages.move']);
    has('Move the text box with the exam questions to page 1.', ['textBoxes.list', 'textBoxes.move']);
    has('Delete my note called Old draft.', ['notes.trash', 'notes.list']);
    has('Make a new note called Osmosis with three points about osmosis.', ['notes.create']);
    has('Oh no, I still need it. Bring it back.', ['notes.restore'], before: ['notes.trash']);
    has('Actually make that the day after tomorrow.', ['tasks.list', 'tasks.update'], before: ['tasks.add']);
    has('Ajoute une tâche pour demain : acheter des stylos.', ['tasks.list']);
    has('Recuérdame mañana a las 9 que tengo que llevar la bata.', ['reminders.add']);
    expect(toolsNamedIn('Add the Golgi apparatus to the organelles, with what it does.'), isEmpty);
    expect(toolsNamedIn('Make this shorter', before: ['note.insertText', 'notes.search']), isEmpty);
    // (each of them exists)
    final all = {for (final t in agentTools) t.name, 'cards.make', 'quiz.make', 'exam.make', 'note.make', 'study.weak', 'study.propose', 'job.plan'};
    has('Make the word Mitochondria bold.', ['note.format']);
    has('Get me ready for the exam', ['job.plan', 'quiz.make']);
    has('Three flashcards from the slides', ['cards.make', 'pdf.read']);
    has('And the next one too', ['note.format'], before: ['note.format']);
    expect(toolsNamedIn('reminder task calendar exam flashcards clipboard changes page text box picture draw folder tag star new note delete note').difference(all), isEmpty);
  });

  test('questions about what the person has in the app', () {
    for (final q in const [
      'What is in my calendar in the next seven days?', 'Which of my tasks are still open?', 'Was steht als Nächstes in meinem Kalender?', 'When is my biology exam, and how many days are left?', 'Which reminders do I have?',
      'Habe ich am Freitag Zeit?', 'Do I have time on Friday?', 'Was steht morgen an?', 'Quelles sont mes tâches ?', '¿Qué tengo en el calendario mañana?', 'Show my tasks', 'What is due this week?',
    ]) {
      expect(asksOwnPlans(q), isTrue, reason: q);
    }
    for (final q in const [
      'What is osmosis?', 'Which tasks are in this note?', 'When is the exam according to my note?', 'How do I plan my essay?', 'What does a ribosome do?', 'Wann war die Französische Revolution?', 'Is my solution right?', 'Add a task to buy pens, due tomorrow.', 'Explain the term calendar effect',
    ]) {
      expect(asksOwnPlans(q), isFalse, reason: q);
    }
  });

  test('weak places, work to be checked, reminders, planning again', () {
    expect(asksOwnWeakness('What am I worst at in this note?'), isTrue);
    expect(asksOwnWeakness('Wo bin ich noch schwach?'), isTrue);
    expect(asksOwnWeakness('What is a weak acid?'), isFalse);
    expect(asksOwnWeakness('Which bonds are the weakest?'), isFalse);
    expect(asksToCheckWork('Check my work on page 4.'), isTrue);
    expect(asksToCheckWork('Kontrolliere meine Rechnung'), isTrue);
    expect(asksToCheckWork('How does the heart do its work?'), isFalse);
    expect(wantsReminder('Tag this note with exam, and remind me on Friday to go through it.'), isTrue);
    expect(wantsReminder('Add a task to buy pens.'), isFalse);
    expect(replans('I missed the last sessions. Plan the sessions of my biology study plan again.'), isTrue);
    expect(replans('Plane meine Lernsitzungen neu.'), isTrue);
    expect(replans('Explain the plan of the French again'), isFalse);
  });

  test('what of a request is still to be done', () {
    const two = 'Tag this note with exam, and remind me on the day after tomorrow at 5 pm to go through it.';
    expect(stillAsked(two, {'note.addTags'}).single, contains('reminders.add'));
    expect(stillAsked(two, {'reminders.add'}).single, contains('note.addTags'));
    expect(stillAsked(two, {'note.addTags', 'reminders.add'}), isEmpty);
    expect(stillAsked('Get me ready for the exam: write a summary of this note, make flashcards and a quiz.', {'job.plan'}), isEmpty);
    expect(stillAsked('Make four flashcards from this note.', {'cards.make'}), isEmpty);
    expect(stillAsked('Explain osmosis', {}), isEmpty);
    expect(stillAsked('Write a line about how to make flashcards', {'note.insertText'}), isEmpty);
  });

  test('a note named by its title, and what is in a calendar by its nature', () {
    for (final q in ['Should I delete my note Old draft? What is in it?', 'What does my note "Cells" say?', 'Was steht in meiner Notiz Zellbiologie?']) {
      expect(asksOtherNotes(q), isTrue, reason: q);
    }
    for (final q in ['Is my note good enough?', 'Make my note shorter.', 'Was fehlt in meiner Notiz noch?']) {
      expect(asksOtherNotes(q), isFalse, reason: q);
    }
    for (final q in ['When is the dentist, and do I have time at 2 pm on the day of the lab course?', 'Wann ist die nächste Vorlesung?', 'Der Zahnarzt ist um 9. Bin ich danach frei?', 'Can we meet, or am I busy on Friday?']) {
      expect(asksOwnPlans(q), isTrue, reason: q);
    }
    for (final q in ['When is the membrane permeable?', 'Why do I have to learn this?', 'When was the first lecture on genetics, according to this note?', 'Is the radical free?']) {
      expect(asksOwnPlans(q), isFalse, reason: q);
    }
  });

  test('what is to be written into another note', () {
    for (final q in ['Add a line to my note Biology exercises: Exercise 5: label a plant cell.', 'Schreib in meine Notiz Biologie: Abgabe am Freitag.', 'Put that into my Biology exercises note.', 'Ajoute une ligne à ma note Chimie.', 'Add the definition to my note about osmosis.']) {
      expect(writesIntoOther(q), isTrue, reason: q);
      expect(toolsNamedIn(q), contains('notes.addText'), reason: q);
    }
    for (final q in ['Add a line to my note.', 'Add one line at the end of this note that says what I have to draw according to my Biology exercises note.', 'Add a line to my list: Golgi.', 'Add what my note Biology says about cells.']) {
      expect(writesIntoOther(q), isFalse, reason: q);
    }
  });

  test('how many were asked for, and which task is meant', () {
    expect(countAsked('Add three tasks: read, print, and email.'), (count: 3, tool: 'tasks.add'));
    expect(countAsked('Erstelle zwei Erinnerungen: eine um 8, eine um 9'), (count: 2, tool: 'reminders.add'));
    expect(countAsked('Add a task to read 3 chapters'), isNull);
    expect(countAsked('Add these tasks: a, b'), isNull);
    const tasks = {'1': 'Hand in lab report', '2': 'Buy milk', '3': 'Read the lab rules'};
    expect(titleMeant('Call the task about the lab report "Hand in lab report 2" and take its date away.', tasks), '1');
    expect(titleMeant('Tick off the milk', tasks), isNull);
    expect(titleMeant('Hak "Auto waschen" ab', tasks), isNull);
  });

  test('an event that runs at the time asked about is pointed out', () {
    const events = '- 2027-01-04T09:00 to 2027-01-04T10:00: "Dentist" (Home)\n- 2027-01-06T13:00 to 2027-01-06T17:00: "Lab course" (Home)';
    expect(busyThen('When is the dentist, and do I have time at 2 pm on the day of the lab course?', events), allOf(contains('"Lab course" on 2027-01-06'), isNot(contains('Dentist'))));
    expect(busyThen('Habe ich am Mittwoch um 14 Uhr Zeit?', events), contains('Lab course'));
    expect(busyThen('Do I have time at 5 pm?', events), isEmpty);
    expect(busyThen('What is on at the dentist?', events), isEmpty);
  });

  test('an appointment that moves, with a reminder of it', () {
    const ill = 'I am ill. Push the lab report back by a week, and remind me of it the evening before.';
    expect(asksForChange(ill), isTrue);
    expect(toolsNamedIn(ill), containsAll(['tasks.update', 'reminders.add']));
    expect(asksForChange('Remind me of it the evening before.'), isTrue);
    expect(asksForChange('Remind me of the three laws.'), isFalse);
    expect(asksForChange('Remind me what osmosis is.'), isFalse);
    expect(toLookUp('I have the exam in 9 days. Change that in my study plan.', {})?.tools, ['study.list']);
  });

  test('a task that is there, something put off, and only the looks', () {
    expect(aboutTaskThere('I do not need the milk task any more, delete it.'), isTrue);
    expect(aboutTaskThere('Delete the heading and add a task to buy milk'), isFalse);
    expect(toLookUp('I do not need the milk task any more, delete it.', {})?.tools, ['tasks.list']);
    expect(putsOff('I am ill. Push the lab report back by a week.'), isTrue);
    expect(putsOff('Put the sentence about DNA back'), isTrue, reason: 'only asked when a task is added');
    expect(putsOff('Add a task to buy milk'), isFalse);
    expect(onlyLooks('Make page 1 look nicer.'), isTrue);
    expect(onlyLooks('Mach die Seite schöner'), isTrue);
    expect(onlyLooks('Make the sentence shorter'), isFalse);
    const slides = 'Add a line to my notes: which temperature is best for most human enzymes, according to the slides?';
    expect(isTheQuestion(slides, 'Which temperature is best for most human enzymes, according to the slides?'), isTrue);
    expect(isTheQuestion(slides, 'Most human enzymes work best at 37 °C.'), isFalse);
  });

  test('an event of the same name at another time still stands', () {
    const listed = '- 2027-01-05T09:00 to 2027-01-05T10:00: "Dentist" (Home)\n- 2027-01-07T13:00 to 2027-01-07T17:00: "Lab course" (Home)';
    expect(oldEventStands(listed, 'dentist', '2027-01-06T09:00'), contains('"Dentist" on 2027-01-05T09:00'));
    expect(oldEventStands(listed, 'Dentist', '2027-01-05T09:00'), isEmpty);
    expect(oldEventStands(listed, 'Study group', '2027-01-06T09:00'), isEmpty);
    expect(oldEventStands('', 'Dentist', '2027-01-06T09:00'), isEmpty);
  });

  test('how something is done in the app, and the words of a reminder', () {
    expect(asksHowInApp('How do I delete a page in this app?'), isTrue);
    expect(asksHowInApp('Wie lösche ich in dieser App eine Seite?'), isTrue);
    expect(asksHowInApp('Wie kann ich in der App eine Notiz teilen?'), isTrue);
    expect(asksHowInApp('How do I solve this equation?'), isFalse);
    expect(asksHowInApp('Delete page 2'), isFalse);
    expect(isReminderRequest('Erinnere mich jeden Montag um 7 Uhr daran, die Karten zu wiederholen.'), isTrue);
    expect(isReminderRequest('Remind me to drink'), isTrue);
    expect(isReminderRequest('Karten wiederholen'), isFalse);
    expect(isReminderRequest('Reminder: hand in the report'), isFalse);
  });

  test('whether anything is said of when', () {
    for (final t in ['Add a task to buy pens, due tomorrow', 'In 3 days I hand it in', 'Bis nächste Woche', 'by 14 May', 'on 2027-01-09', 'le 3 mars', 'dans deux semaines']) {
      expect(saysWhen(t), isTrue, reason: t);
    }
    expect(saysWhen('Look in my note Biology exercises for what I have to hand in and make a task of it.'), isFalse);
    expect(saysWhen('Add a task to buy milk'), isFalse);
  });

  test('words typed in a hurry', () {
    expect(mended('mkae a taks: cal the dentits tomorow'), 'make a task: cal the dentits tomorow');
    expect(mended('Put it in my calender and set a remindr'), 'Put it in my calendar and set a reminder');
    for (final right in ['She reminded me of the talks', 'He deleted the folded masks', 'I made two tasks', 'Die Aufgaben im Kalender', 'the area under the curve', 'the calendars of 2026', 'The remainder is 3', 'Reverse the order', 'remote sensing', 'Ich kann mich nicht erinnern']) {
      expect(mended(right), right);
    }
    expect(toolsNamedIn('mkae a taks: cal the dentits tomorow'), contains('tasks.list'), reason: 'tasks.add is at hand anyway');
    expect(asksForChange('mkae a taks: cal the dentits tomorow'), isTrue);
  });

  test('a calendar question without a day looks at more than today', () {
    expect(toolsNamedIn('When is the dentist?'), containsAll(['calendar.events', 'tasks.list', 'study.list', 'reminders.list']));
    expect(daysToLook('When is the dentist?', '2027-01-01', '2027-01-01'), '2027-01-31');
    expect(daysToLook('What do I have today?', '2027-01-01', '2027-01-01'), '2027-01-01');
    expect(daysToLook('What is on tomorrow?', '2027-01-02', '2027-01-02'), '2027-01-02');
    expect(daysToLook('When is the dentist?', '2027-01-01', '2027-01-08'), '2027-01-08');
  });

  test('which notes a request may mean', () {
    const titles = {'a': 'Cell biology', 'b': 'Biology exercises', 'c': 'French Revolution', 'd': 'Cells', 'e': 'Week 3: Latin verbs', 'f': 'Week 4: Latin verbs'};
    expect(notesThatFit('Delete my biology note.', 'b', titles), ['Biology exercises', 'Cell biology']);
    expect(notesThatFit('Delete my note Biology exercises.', 'b', titles), ['Biology exercises']);
    expect(notesThatFit('Delete both biology notes.', 'b', titles), isEmpty);
    expect(notesThatFit('Delete my note about the French Revolution.', 'c', titles), ['French Revolution']);
    expect(notesThatFit('Lösch die Notiz über Latin verbs.', 'e', titles), hasLength(2));
    expect(notesThatFit('Delete the one of week 4 on Latin verbs.', 'f', titles), ['Week 4: Latin verbs']);
    expect(notesThatFit('The second one.', 'a', titles), isEmpty);
  });

  test('questions about other notes than the open one', () {
    for (final q in const [
      'What does my note about the French Revolution say about the king?', 'In welcher meiner Notizen steht, was ich abgeben muss?', 'Which of my notes mention a year, and which years?', 'Which note has the formula for entropy?',
      'Search all my notes for osmosis', 'Is there anything on enzymes in my other notes?', 'Was steht in meiner Notiz über die Französische Revolution?', 'Dans quelles notes est-ce que je parle de Kant ?', '¿En qué notas hablo de Kant?', 'In quali note parlo di Kant?',
    ]) {
      expect(asksOtherNotes(q), isTrue, reason: q);
      expect(toLookUp(q, {})!.tools, contains('notes.search'), reason: q);
      expect(toLookUp(q, {'notes.search'}), isNull, reason: q);
    }
    for (final q in const ['What does this note say about ribosomes?', 'Summarise my note', 'What is osmosis?', 'What did I write on page 2 of this note?', 'Which organelles are missing in the note?', 'Note that the king was executed.', 'Explain it with other words']) {
      expect(asksOtherNotes(q), isFalse, reason: q);
      expect(toLookUp(q, {}), isNull, reason: q);
    }
    expect(toLookUp('When is my biology exam, and how many days are left?', {})!.tools, contains('study.list'));
    expect(toLookUp('When is my biology exam, and how many days are left?', {'study.list'}), isNull);
  });

  test('a request that may mean today', () {
    for (final q in const ['Add a task for today', 'Neue Aufgabe für heute: lesen', 'Add a task due Thursday', 'Add a task due 31.12.', 'A task for December 31st', 'I need to call him tonight']) {
      expect(mayMeanToday(q), isTrue, reason: q);
    }
    for (final q in const ['Add three tasks: read chapter 4 by tomorrow, print the lab sheet, and email Mr Keller by the day after tomorrow.', 'Add a task to buy pens.', 'Neue Aufgabe: Stifte kaufen']) {
      expect(mayMeanToday(q), isFalse, reason: q);
    }
  });

  test('a request about a task there is already', () {
    for (final q in const ['Hak die Aufgabe "Auto waschen" ab.', 'Tick off the task about the lab sheet', 'Mark the lab sheet as done', 'Delete the task about the car']) {
      expect(aboutTaskThere(q), isTrue, reason: q);
    }
    for (final q in const ['Add a task to buy pens.', 'Tick off the lab sheet and add a task to buy pens', 'Neue Aufgabe: Auto waschen', 'Remind me to check the oven']) {
      expect(aboutTaskThere(q), isFalse, reason: q);
    }
  });

  test('an answer that says that something is not there', () {
    for (final a in const ["The notes don't say anything about a talk on bees. The passage there is only exercise 4 [Biology exercise - page 1]. I couldn't find it.", 'Davon steht in deinen Notizen nichts [Zellen - Seite 2].', 'I couldn’t find that information in your notes.', 
      'I do not find the date of your biology exam in the note.', 'None of the notes I have access to mention a year.', "I can't see your calendar.", 'In den Notizen steht keine Information darüber.', 'Je ne trouve pas cette note.', 'No encuentro esa nota.', 'Non trovo questa nota.',
    ]) {
      expect(saysNotThere(a), isTrue, reason: a);
    }
    for (final a in const ['The final exam is on 20 June.', 'Your note "French Revolution" says that the king was executed in 1793.', 'Das steht in Biology exercises.', 'Exercise 4, on paper, no pencil [Biology exercises - Page 1].']) {
      expect(saysNotThere(a), isFalse, reason: a);
    }
  });

  test('the next days are told with their dates when a day is named by a word', () {
    final now = DateTime(2026, 12, 31, 15); // a Thursday
    expect(daysAhead('Erinnere mich jeden Montag um 7 Uhr daran.', now), contains('Monday 2027-01-04'));
    expect(daysAhead('Email Mr Keller by the day after tomorrow.', now), allOf(contains('Friday 2027-01-01 (tomorrow)'), contains('Saturday 2027-01-02 (the day after tomorrow)'), contains('Thursday 2027-01-07 (in a week)')));
    expect(daysAhead('What is osmosis?', now), isEmpty);
    expect(daysAhead('Add a task to buy pens.', now), isEmpty);
  });

  test('what time it is, where a request depends on it', () {
    final now = DateTime(2027, 1, 1, 23, 50);
    expect(clockFor('Remind me in 20 minutes to drink something.', now), 'It is 23:50 now. "in 20 minutes" is 2027-01-02T00:10.');
    expect(clockFor('Erinnere mich in einer halben Stunde.', now), contains('2027-01-02T00:20'));
    expect(clockFor('Erinnere mich in zwei Stunden ans Essen.', now), contains('2027-01-02T01:50'));
    expect(clockFor('Rappelle-moi dans une heure.', now), contains('2027-01-02T00:50'));
    expect(clockFor('Recuérdame en diez minutos.', now), contains('2027-01-02T00:00'));
    expect(clockFor('Ricordami tra un\'ora di studiare.', now), contains('2027-01-02T00:50'));
    expect(clockFor('Remind me in an hour and a half.', now), 'It is 23:50 now.');
    expect(clockFor('Remind me at 6 to call Tom.', now), 'It is 23:50 now.');
    expect(clockFor('What is osmosis?', now), isEmpty);
    expect(clockFor('Make four flashcards from this note.', now), isEmpty);
  });
  test('a date that is not the day of the week that was named', () {
    final now = DateTime(2026, 12, 31, 15);
    expect(wrongWeekday('Erinnere mich jeden Montag um 7 Uhr daran.', '2027-01-02T07:00', now), contains('the next one is 2027-01-04'));
    expect(wrongWeekday('Erinnere mich jeden Montag um 7 Uhr daran.', '2027-01-04T07:00', now), isEmpty);
    expect(wrongWeekday('Remind me on Thursday', '2027-01-06', now), contains('2027-01-07'));
    expect(wrongWeekday('Remind me the day before Monday', '2027-01-03', now), isEmpty);
    expect(wrongWeekday('Add a task for Monday and one for Friday', '2027-01-01', now), isEmpty);
    expect(wrongWeekday('Add a task to buy pens', '2027-01-01', now), isEmpty);
    expect(wrongWeekday('Remind me on Monday', null, now), isEmpty);
  });

  test('all notes of a kind, and whether something can be done another way', () {
    for (final q in const ['Put all my notes about biology into the School folder and tag them with biology.', 'Tagge alle meine Notizen zu Bio mit bio', 'Star every biology note', 'Range toutes mes notes de chimie dans École']) {
      expect(meansAllNotes(q), isTrue, reason: q);
    }
    for (final q in const ['Tag this note with exam', 'Delete all the empty lines in this note', 'Accept all changes']) {
      expect(meansAllNotes(q), isFalse, reason: q);
    }
    for (final q in const ['posso farlo senza uova?', 'Can I make it without eggs?', 'Kann ich Butter statt Öl nehmen?', 'Puis-je remplacer le beurre ?', '¿Puedo hacerlo sin huevos?']) {
      expect(asksOtherWay(q), isTrue, reason: q);
    }
    for (final q in const ['can i use a calculator', 'What happens without oxygen?', 'Can you add a line instead of the last one']) {
      expect(asksOtherWay(q), isFalse, reason: q);
    }
  });

  test('a reminder that is moved to another time stays on its day', () {
    final now = DateTime(2027, 1, 1, 15);
    const listed = '- id r1: "Water the plants" at 2027-01-02T18:00';
    expect(movedToOtherDay('Move the reminder about the plants to 8 pm.', 'Water the plants', '2027-01-01T20:00', listed, const {}, now), contains('2027-01-02'));
    expect(movedToOtherDay('Move the reminder about the plants to 8 pm.', 'Plants', '2027-01-01T20:00', listed, const {'r1'}, now), contains('2027-01-02'));
    expect(movedToOtherDay('Move the reminder about the plants to 8 pm.', 'Water the plants', '2027-01-02T20:00', listed, const {}, now), isEmpty);
    for (final q in const ['Move the plants reminder to today at 8 pm.', 'Move it to Monday at 8.', 'Put it on the day after tomorrow.', 'Move it to 5 March.']) {
      expect(movedToOtherDay(q, 'Water the plants', '2027-03-05T20:00', listed, const {}, now), isEmpty, reason: q);
    }
    expect(movedToOtherDay('Remind me at 8 pm to call Anna.', 'Call Anna', '2027-01-01T20:00', listed, const {}, now), isEmpty);
  });

  test('a day that belongs to another task', () {
    const q = 'Add three tasks: read chapter 4 by tomorrow, print the lab sheet, and email Mr Keller by the day after tomorrow.';
    expect(dayOfAnother(q, 'print the lab sheet'), isTrue);
    expect(dayOfAnother(q, 'Read chapter 4'), isFalse);
    expect(dayOfAnother(q, 'Email Mr Keller'), isFalse);
    expect(dayOfAnother('For tomorrow: read chapter 4, print the lab sheet', 'print the lab sheet'), isFalse);
    expect(dayOfAnother('Read chapter 4, print the lab sheet and email Mr Keller by tomorrow.', 'print the lab sheet'), isFalse);
  });

  test('what is asked back for no reason, sessions to plan, and a note named by its title', () {
    expect(asksForDue('Look in my note Biology exercises for what I have to hand in and make a task of it.', 'I found exercise 4. When would you like this to be due?'), isTrue);
    expect(asksForDue('Make a task of it.', 'Which of the two do you mean?'), isFalse);
    expect(plansSessions('Plan learning sessions for this note until next Friday, 30 minutes a day.'), isTrue);
    expect(plansSessions('Plane Lernsitzungen für diese Notiz.'), isTrue);
    expect(plansSessions('Write a plan for the essay.'), isFalse);
    expect(wantsItInNote('Plan learning sessions for this note until next Friday.'), isFalse);
    expect(wantsItInNote('Plan learning sessions and write them into the note.'), isTrue);
    expect(asksOtherNotes('Add one line at the end of this note that says what I have to draw according to my Biology exercises note.'), isTrue);
    expect(asksOtherNotes('Make my whole note shorter.'), isFalse);
    expect(asksOtherNotes('Add a line to my note.'), isFalse);
  });
}
