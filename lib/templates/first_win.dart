import '../algebra/checker.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/settings_repository.dart';
import '../features/feature.dart';
import '../l10n/language.dart';
import 'package:notation_content/models/page_background.dart';

/// What a step of a first win asks the person to do, and what the screen can do for them.
enum FirstWinAction {
  /// Open the example note (the person writes in it).
  openNote,

  /// Make the example note a favourite.
  favourite,

  /// Make a flashcard of the line of the example note.
  makeCard,

  /// Open the learning hub, where the card is reviewed.
  review,

  /// Run the maths checker on a few lines and show the marks.
  checkExample,

  /// Something to do in the note itself: the person ticks it off.
  hint,
}

/// A model a step needs when it is done by hand on the page (else the step says what is missing and offers the download).
enum FirstWinNeeds { none, handwriting, math }

class FirstWinStep {
  final String id;
  final String title;
  final String body;
  final FirstWinAction action;
  final FirstWinNeeds needs;

  const FirstWinStep(this.id, this.title, this.body, this.action, {this.needs = FirstWinNeeds.none});
}

/// One first win: an example note made for a use area and three short steps that make the person do the area's key thing once.
class FirstWin {
  final UseArea area;
  final String noteTitle;
  final String intro;
  final List<FirstWinStep> steps;

  /// The line the person is asked to write, as the note holds it ready (a card is made of it too).
  final String? exampleLine;

  const FirstWin(this.area, this.noteTitle, this.intro, this.steps, {this.exampleLine});
}

/// The lines of the maths example: the last one has a mistake in it, so that the checker shows a cross as well as checks.
const firstWinSum = [r'3x + 2 = 11', r'3x = 9', r'x = 4'];

/// The first win of [area], in the words of the language in use.
FirstWin firstWinFor(UseArea area) {
  final name = tr(area.shortTitle);
  final title = tr('First steps: {area}', {'area': name});
  FirstWinStep write(String body) => FirstWinStep('write', tr('Write a line'), body, FirstWinAction.openNote);
  switch (area) {
    case UseArea.everyday:
      return FirstWin(area, title, tr('Three steps for notes and things to remember. Each takes a minute.'), [
        write(tr('Open the note and write one thing to remember under "Your line", by hand or typed.')),
        FirstWinStep('favourite', tr('Make it a favourite'), tr('Favourites stay at the top of the list, so the note you need is always at hand.'), FirstWinAction.favourite),
        FirstWinStep('find', tr('Find it again'), tr('On the notes page, type a word of your line into the search box: notes are found by what is in them, also by handwriting.'), FirstWinAction.hint, needs: FirstWinNeeds.handwriting),
      ], exampleLine: tr('Book the dentist before Friday.'));
    case UseArea.maths:
      return FirstWin(area, title, tr('Three steps for working that is checked line by line.'), [
        FirstWinStep('write', tr('Write a sum'), tr('Open the note and write the first line of a working under "Your working", for example 3x + 2 = 11.'), FirstWinAction.openNote),
        FirstWinStep('check', tr('Let the checker mark it'), tr('A moment after you stop writing, each line gets a green check or a red cross. Not writing yet? Try it on the example.'), FirstWinAction.checkExample, needs: FirstWinNeeds.math),
        FirstWinStep('answer', tr('Ask for a result'), tr('End a calculation with = and the answer appears. Try 17 · 24 = in the note.'), FirstWinAction.hint),
      ]);
    case UseArea.sciences:
    case UseArea.humanities:
    case UseArea.languages:
    case UseArea.society:
      final line = switch (area) {
        UseArea.sciences => tr('Mitochondria make most of the energy a cell uses.'),
        UseArea.humanities => tr('Kant: act only on a rule you could want everyone to follow.'),
        UseArea.languages => tr('la casa = the house'),
        _ => tr('A contract needs an offer, an acceptance and something given in return.'),
      };
      return FirstWin(area, title, tr('Three steps for things you want to know by heart.'), [
        write(tr('Open the note and write one line you want to know by heart, or keep the example.')),
        FirstWinStep('card', tr('Turn it into a card'), tr('Press Make the card: the line becomes a flashcard with a question and an answer.'), FirstWinAction.makeCard),
        FirstWinStep('review', tr('Review it'), tr('Open the learning hub and answer the card. How well you knew it decides when it comes back.'), FirstWinAction.review),
      ], exampleLine: line);
    case UseArea.computing:
      return FirstWin(area, title, tr('Three steps for diagrams, specifications and terms to learn.'), [
        FirstWinStep('write', tr('Write a list of parts'), tr('Open the note and add a part or two to the list under "Your list".'), FirstWinAction.openNote),
        FirstWinStep('diagram', tr('Turn it into a diagram'), tr('In the note, press the diagram button and choose the list: it becomes a mind map you can move around.'), FirstWinAction.hint),
        FirstWinStep('card', tr('Keep a term as a card'), tr('Press Make the card: the line becomes a flashcard to review later.'), FirstWinAction.makeCard),
      ], exampleLine: tr('Stack: last in, first out.'));
    case UseArea.arts:
      return FirstWin(area, title, tr('Three steps for sketches and pictures.'), [
        FirstWinStep('brush', tr('Pick a brush'), tr('Open the note, open the brushes in the drawing bar, choose one and draw a few strokes on the page.'), FirstWinAction.openNote),
        FirstWinStep('layers', tr('Put a drawing on a layer'), tr('Open the layers and add one. What you draw on it can be hidden or moved without touching the rest.'), FirstWinAction.hint),
        FirstWinStep('export', tr('Save it as a picture'), tr('Press Export... in the note and choose a picture format.'), FirstWinAction.hint),
      ]);
    case UseArea.together:
      return FirstWin(area, title, tr('Three steps for notes written with others.'), [
        FirstWinStep('write', tr('Write something to share'), tr('Open the note and write a line, so that there is something to share.'), FirstWinAction.openNote),
        FirstWinStep('share', tr('Share the note'), tr('Press Share... in the note: invite people, start a live session or send it to another app.'), FirstWinAction.hint),
        FirstWinStep('history', tr('See what changed'), tr('The history button lists earlier versions of the note, so that a change by anyone can be undone.'), FirstWinAction.hint),
      ]);
  }
}

/// Fills [note] with the example note of [win]: a short written document with the area's example ready to be tried.
void fillFirstWinNote(NoteData note, FirstWin win) {
  note.background = PageBackground.blank;
  final doc = StringBuffer()
    ..writeln('# ${win.noteTitle}')
    ..writeln()
    ..writeln(win.intro)
    ..writeln()
    ..writeln(tr('This note is only here to try things on. Change it or delete it whenever you like.'))
    ..writeln();
  switch (win.area) {
    case UseArea.maths:
      final checks = checkLines(firstWinSum);
      doc
        ..writeln('## ${tr('Your working')}')
        ..writeln()
        ..writeln(firstWinSum.map((l) => '> $l').join('\n'))
        ..writeln()
        ..writeln(tr('The last line has a mistake on purpose: the checker marks it. {n} lines are right.', {'n': checks.where((c) => c.verdict == Verdict.right).length}))
        ..writeln();
    case UseArea.computing:
      doc
        ..writeln('## ${tr('Your list')}')
        ..writeln()
        ..writeln('- ${tr('Client')}')
        ..writeln('- ${tr('Server')}')
        ..writeln('- ${tr('Database')}')
        ..writeln();
      doc
        ..writeln('## ${tr('Your line')}')
        ..writeln()
        ..writeln('> ${win.exampleLine}')
        ..writeln();
    case UseArea.arts:
      doc
        ..writeln('## ${tr('Your sketch')}')
        ..writeln()
        ..writeln(tr('Draw on the next page.'))
        ..writeln();
    case UseArea.together:
      doc
        ..writeln('## ${tr('Your line')}')
        ..writeln()
        ..writeln('> ${tr('Write something here.')}')
        ..writeln();
    default:
      doc
        ..writeln('## ${tr('Your line')}')
        ..writeln()
        ..writeln('> ${win.exampleLine}')
        ..writeln();
  }
  note.documentText = doc.toString();
}

/// What was done with the first wins, kept in the settings: the areas whose win was finished or skipped (so each is offered once), the
/// example note made for an area, and the steps ticked off.
class FirstWinStore {
  final SettingsRepository settings;

  const FirstWinStore(this.settings);

  static const _doneKey = 'first_wins_done';
  static String _noteKey(UseArea a) => 'first_win_note_${a.name}';
  static String _stepsKey(UseArea a) => 'first_win_steps_${a.name}';

  Future<Set<UseArea>> done() async => _areas(await settings.get(_doneKey));

  Set<UseArea> _areas(String? text) => {
        for (final name in (text ?? '').split(','))
          for (final a in UseArea.values)
            if (a.name == name) a,
      };

  Future<void> markDone(UseArea area) async => settings.set(_doneKey, [...{...await done(), area}.map((a) => a.name)].join(','));

  /// The first of [chosen] (in the order of the list of uses) whose win is still to be offered; null: none.
  Future<UseArea?> nextOffer(Set<UseArea> chosen) async {
    final finished = await done();
    for (final a in UseArea.values) {
      if (chosen.contains(a) && !finished.contains(a)) return a;
    }
    return null;
  }

  Future<String?> noteOf(UseArea area) => settings.get(_noteKey(area));
  Future<void> keepNote(UseArea area, String noteId) => settings.set(_noteKey(area), noteId);

  Future<Set<String>> stepsDone(UseArea area) async => {...((await settings.get(_stepsKey(area))) ?? '').split(',').where((s) => s.isNotEmpty)};
  Future<void> tick(UseArea area, String step) async => settings.set(_stepsKey(area), [...{...await stepsDone(area), step}].join(','));
}
