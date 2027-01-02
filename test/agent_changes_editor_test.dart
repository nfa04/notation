import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/agent_changes.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/review_bar.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_model.dart';

/// Opens a note made by [fill] and has the assistant answer with [replies]: what was asked for is changed without a card.
Future<({NoteRepository repo, String id})> _assistantDoes(WidgetTester tester, void Function(NoteData note) fill, List<String> replies) async {
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late NoteRepository repo;
  late String id;
  await tester.runAsync(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    repo = NoteRepository(db);
    id = await repo.createNote();
    final note = (await repo.loadNote(id))!;
    fill(note);
    await repo.saveNote(note);
  });
  final left = [...replies, 'Done.'];
  final model = FakeModel()..respond = (_) => left.removeAt(0);
  await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [model]))));
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(const ValueKey('assistant-button')));
  await tester.tap(find.byKey(const ValueKey('assistant-button')));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'Change it');
  await tester.tap(find.byKey(const ValueKey('assistant-send')));
  Future<void> until(Finder f) async {
    for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    expect(f, findsOneWidget);
  }

  await until(find.text(replies.contains('Changed.') ? 'Changed.' : 'Done.'));
  await _finished(tester);
  return (repo: repo, id: id);
}

Future<NoteData> _saved(WidgetTester tester, NoteRepository repo, String id) async {
  await tester.pump(const Duration(seconds: 2)); // (the note is saved a moment after a change)
  return (await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return (await repo.loadNote(id))!;
  }))!;
}

AgentChanges _changes(WidgetTester tester) => debugAgentChanges(tester.state(find.byType(FixedPageNoteEditor)))!;

const _replace = '<tool>{"name":"note.replaceText","args":{"find":"old","replacement":"new"}}</tool>';

/// Until the assistant is done: after its last words it looks up where the text it read is from, and after taking something back it reads
/// the note as it is saved, which take real time.
Future<void> _finished(WidgetTester tester) async {
  for (var i = 0; i < 100 && tester.hasRunningAnimations; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('"undo that" takes back what the last request changed, and marks nothing new', (tester) async {
    final at = await _assistantDoes(tester, (note) => note.documentText = 'Alpha stays.\n\nBeta is old.', [_replace, 'Changed.', '<tool>{"name":"note.undo","args":{}}</tool>']);
    expect(_changes(tester).open, hasLength(1));
    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'Undo that');
    await tester.tap(find.byKey(const ValueKey('assistant-send')));
    for (var i = 0; i < 60 && _changes(tester).open.isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    await _finished(tester);
    expect(_changes(tester).open, isEmpty);
    expect((await _saved(tester, at.repo, at.id)).documentText, 'Alpha stays.\n\nBeta is old.');
  });

  testWidgets('something else was meant: what was changed is taken back first, also when the model forgets it', (tester) async {
    const other = '<tool>{"name":"note.replaceText","args":{"find":"Alpha","replacement":"Gamma"}}</tool>';
    final at = await _assistantDoes(tester, (note) => note.documentText = 'Alpha stays.\n\nBeta is old.',
        [_replace, 'Changed.', other, '<tool>{"name":"note.undo","args":{}}</tool>', 'It is as it was.', other, 'All right now.']);
    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'No, I meant the first line.');
    await tester.tap(find.byKey(const ValueKey('assistant-send')));
    for (var i = 0; i < 100 && find.text('All right now.').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    await _finished(tester);
    expect((await _saved(tester, at.repo, at.id)).documentText, 'Gamma stays.\n\nBeta is old.');
  });

  testWidgets('moved text is not marked as written by the AI, and the move can be taken back', (tester) async {
    const text = '## A\n\nAlpha stays.\nBeta moves.\n\n## B\n\nGamma stays.';
    final at = await _assistantDoes(tester, (note) => note.documentText = text, ['<tool>{"name":"note.moveText","args":{"text":"Beta moves.","after":"Gamma stays."}}</tool>', 'Changed.', '<tool>{"name":"note.undo","args":{}}</tool>']);
    final moved = await _saved(tester, at.repo, at.id);
    expect(moved.documentText, '## A\n\nAlpha stays.\n\n## B\n\nGamma stays.\nBeta moves.');
    expect(moved.documentSpans.where((a) => a.type == AttributeType.origin), isEmpty);
    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'Undo that');
    await tester.tap(find.byKey(const ValueKey('assistant-send')));
    for (var i = 0; i < 60 && _changes(tester).open.isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    await _finished(tester);
    expect((await _saved(tester, at.repo, at.id)).documentText, text);
  });

  testWidgets('a change of the assistant is marked; undo puts the words back and leaves what was typed; the note\'s undo still goes', (tester) async {
    final at = await _assistantDoes(tester, (note) => note.documentText = 'Alpha stays.\n\nBeta is old.', [_replace]);
    expect(find.byKey(const ValueKey('review-bar')), findsOneWidget);
    expect(find.text('The assistant changed 1 place'), findsOneWidget);
    expect(find.byKey(const ValueKey('review-chip-undo')), findsOneWidget, reason: 'the change is found on the page');

    // (typed elsewhere in the same text)
    final text = (_changes(tester).open.single as AgentTextChange).text;
    text.value = TextEditingValue(text: 'Mine. ${text.text}');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review-undo-all')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('review-bar')), findsNothing);
    expect((await _saved(tester, at.repo, at.id)).documentText, 'Mine. Alpha stays.\n\nBeta is old.');

    // the undo of all was one step of the note
    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pumpAndSettle();
    expect((await _saved(tester, at.repo, at.id)).documentText, 'Mine. Alpha stays.\n\nBeta is new.');
  });

  testWidgets('the undo of the note takes the mark with it', (tester) async {
    await _assistantDoes(tester, (note) => note.documentText = 'Beta is old.', [_replace]);
    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('review-bar')), findsNothing);
  });

  testWidgets('formatting and the title in a text box: undone together; nothing of the marks is saved', (tester) async {
    final at = await _assistantDoes(tester, (note) {
      note.title = 'Physics';
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(100, 100), initialText: 'Entropy never decreases.')];
    }, [
      '<tool>{"name":"note.format","args":{"target":"Entropy","underline":true}}</tool>',
      '<tool>{"name":"note.setTitle","args":{"title":"Thermodynamics"}}</tool>',
    ]);
    expect(_changes(tester).open, hasLength(2));
    final changed = await _saved(tester, at.repo, at.id);
    final box = changed.textBoxes[0]!.single;
    expect(box.attributes.map((a) => a.type), everyElement(isIn([AttributeType.underline, AttributeType.origin])));
    await tester.tap(find.byKey(const ValueKey('review-undo-all')));
    await tester.pumpAndSettle();
    final back = await _saved(tester, at.repo, at.id);
    expect(back.title, 'Physics');
    expect(back.textBoxes[0]!.single.text, 'Entropy never decreases.');
    expect(back.textBoxes[0]!.single.attributes.where((a) => a.type == AttributeType.underline), isEmpty);
  });

  testWidgets('keep all takes the bar away and leaves the words', (tester) async {
    final at = await _assistantDoes(tester, (note) => note.documentText = 'Beta is old.', [_replace]);
    await tester.tap(find.byKey(const ValueKey('review-keep-all')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('review-bar')), findsNothing);
    expect(find.byKey(const ValueKey('review-chip-undo')), findsNothing);
    expect((await _saved(tester, at.repo, at.id)).documentText, 'Beta is new.');
  });

  testWidgets('tapping a change under the answer goes to it in the note', (tester) async {
    await _assistantDoes(tester, (note) => note.documentText = 'Alpha is old.\n\nBeta stays.\n\nGamma is late.', [
      _replace,
      '<tool>{"name":"note.replaceText","args":{"find":"late","replacement":"early"}}</tool>',
    ]);
    expect(_changes(tester).open, hasLength(2));
    expect(_changes(tester).current, 1);
    final first = find.byWidgetPredicate((w) => w is InkWell && w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('agent-step-')).first;
    await tester.ensureVisible(first);
    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(_changes(tester).current, 0);
  });

  testWidgets('the bar fits a narrow phone with large text; while the note is read nothing can be taken back', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var kept = 0;
    Widget bar(VoidCallback? undo) => MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: Column(children: [
                const Spacer(),
                ReviewBar(
                  count: 3,
                  index: 2,
                  phone: true,
                  summary: 'Replace "old"',
                  newWords: 'If A is real and symmetric, its eigenvalues are real and it can be diagonalised.',
                  oldWords: 'For a symmetric matrix all eigenvalues are real.',
                  onPrevious: () {},
                  onNext: () {},
                  onKeep: () => kept++,
                  onUndo: undo,
                  onKeepAll: () {},
                  onUndoAll: undo,
                ),
              ]),
            ),
          ),
        );
    await tester.pumpWidget(bar(() {}));
    expect(tester.takeException(), isNull);
    expect(find.text('3 changes'), findsOneWidget);
    expect(find.text('3 of 3'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('review-keep')));
    await tester.tap(find.byKey(const ValueKey('review-keep')));
    expect(kept, 1);
    await tester.pumpWidget(bar(null));
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('review-undo-all'))).onPressed, isNull);
    expect(tester.widget<TextButton>(find.byKey(const ValueKey('review-undo'))).onPressed, isNull);
  });
}
