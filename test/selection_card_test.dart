import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/block_editor/block_editor.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/own_actions.dart';
import 'package:notes/ai/selection_reading.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/assistant_panel.dart' show ChatText;
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/own_actions_settings.dart';
import 'package:notes/screens/selection_card.dart';
import 'package:notes/screens/selection_card_actions.dart';
import 'package:notes/screens/selection_card_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'support/fake_model.dart';
import 'pick_mode.dart';
import 'support/selection_more.dart';

/// A model with enough room for every helper.
class _Big extends FakeModel {
  _Big([super.answer]);
  @override
  int get contextChars => 50000;
}

/// A big model that can see; [refuses] the pictures it is sent.
class _Seeing extends _Big implements VisionCapable {
  _Seeing({this.refuses = false}) : super('seen');
  final bool refuses;
  @override
  bool get supportsImages => true;
  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) {
    if (refuses && prompt.images.isNotEmpty) {
      prompts.add(prompt);
      throw ImagesNotSupported('no pictures');
    }
    return super.complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);
  }
}

SelectionReading _text(String text) => SelectionReading(kind: SelectionKind.textBox, text: text);
SelectionReading _ink(String text) => SelectionReading(kind: SelectionKind.ink, text: text, strokeIds: const ['a']);

SelectionCardController _controller(FakeModel model, SelectionReading reading, {SelectionCardHost host = const SelectionCardHost(), bool drawing = false}) =>
    SelectionCardController(ai: AiService(providers: [model]), reading: reading, host: host, drawing: drawing);

List<String> _ids(List<CardAction> actions) => [for (final a in actions) a.id];

void main() {
  setUpAll(AppDatabase.initFfi);

  group('which actions', () {
    test('words, maths and figures each have their own first three', () {
      final text = cardActions(content: SelectionContent.text, ai: true);
      expect(_ids(text.primary), ['explain', 'simplify', 'quiz']);
      expect(_ids(text.more), ['example', 'summarise', 'rewrite', 'translate']);
      final maths = cardActions(content: SelectionContent.maths, ai: true);
      expect(_ids(maths.primary), ['hint', 'check', 'nextStep']);
      expect(_ids(maths.more), ['explain', 'solve', 'similar']);
      final figure = cardActions(content: SelectionContent.figure, ai: true, cards: true);
      expect(_ids(figure.primary), ['explain', 'quiz']);
      expect(_ids(figure.more), ['describe', 'makeCards']);
    });

    test('a small model gets the simple ones; without a model only what the app does itself', () {
      const own = [OwnAction(id: '1', name: 'Mnemonic', prompt: 'Make one.')];
      final small = cardActions(content: SelectionContent.text, ai: true, small: true, own: own);
      expect([..._ids(small.primary), ..._ids(small.more)], ['explain', 'simplify', 'quiz', 'summarise', 'translate']);
      expect(_ids(cardActions(content: SelectionContent.text, ai: true, own: own).more).last, 'own-1');
      expect(cardActions(content: SelectionContent.text, ai: false).primary, isEmpty);
      expect(_ids(cardActions(content: SelectionContent.maths, ai: false).primary), ['hint', 'check', 'solve']);
    });

    test('what a selection is', () {
      expect(looksLikeMaths('2x + 3 = 7'), isTrue);
      expect(looksLikeMaths(r'\int_0^1 x^2 dx'), isTrue);
      expect(looksLikeMaths('The mass of the sample was 3 = three grams in total'), isFalse);
      expect(looksLikeMaths('Eigenvalues of a matrix'), isFalse);
      expect(contentOf(const SelectionReading(kind: SelectionKind.ink, text: '', latex: r'\lambda = 2')), SelectionContent.maths);
      expect(contentOf(_ink(''), drawing: true), SelectionContent.figure);
      expect(contentOf(_text('words')), SelectionContent.text);
    });
  });

  group('asking', () {
    const wrong = '2x + 3 = 7\n2x = 10';

    test('the app hints at a wrong line before any model is asked, one step at a time', () async {
      final model = _Big('model');
      final c = _controller(model, _ink(wrong));
      await c.show(c.actions.primary.first);
      expect(c.answer.byApp, isTrue);
      expect(c.answer.hints, hasLength(1));
      await c.nextHint();
      await c.nextHint();
      expect(c.answer.hints, hasLength(3));
      expect(c.hasMoreHints, isFalse);
      await c.show(const CardAction(SelectionHelp.check));
      expect(c.answer.byApp, isTrue);
      expect(model.prompts, isEmpty);
    });

    test('where the app finds nothing to hint at, the model gives the hint', () async {
      final model = _Big('Think about both sides.');
      final c = _controller(model, _ink('x^2 = 4'));
      await c.show(const CardAction(SelectionHelp.hint));
      expect(c.answer.byApp, isFalse);
      expect(c.answer.hints, ['Think about both sides.']);
      expect(model.prompts.single.user, contains('Give hint 1 of 3'));
    });

    test('a failure is shown and can be tried again; a model that is not downloaded asks for that first', () async {
      final model = _Big('ok')..respond = (_) => throw StateError('network down');
      final c = _controller(model, _text('one two three four'));
      await c.show(const CardAction(SelectionHelp.summarise));
      expect(c.answer.error, contains('network down'));
      model.respond = null;
      await c.retry();
      expect((c.answer.text, c.answer.error), ('ok', null));
      final waiting = _Big('ok')..current = ProviderStateForTest.notReady;
      final d = _controller(waiting, _text('words'));
      await d.show(const CardAction(SelectionHelp.explain));
      expect(d.answer.needsDownload, isTrue);
      expect(waiting.prompts, isEmpty);
      waiting.current = ProviderState.ready;
      await d.download();
      expect(d.answer.text, 'ok');
    });

    test('a picture only goes to a model that sees, and is left out where it is refused', () async {
      var made = 0;
      final host = SelectionCardHost(picture: () async {
        made++;
        return AiImage(Uint8List.fromList([1]));
      });
      final blind = _Big('ok');
      await _controller(blind, _ink('some words here'), host: host).show(const CardAction(SelectionHelp.explain));
      expect(blind.prompts.single.images, isEmpty);
      expect(made, 0);
      final seeing = _Seeing();
      await _controller(seeing, _ink('some words here'), host: host).show(const CardAction(SelectionHelp.explain));
      expect(seeing.prompts.single.images, hasLength(1));
      final refusing = _Seeing(refuses: true);
      final c = _controller(refusing, _ink('some words here'), host: host);
      await c.show(const CardAction(SelectionHelp.explain));
      expect(refusing.prompts.last.images, isEmpty);
      expect(c.answer.text, 'seen');
    });

    test('a question typed under the answer goes on from it, and answers are kept while the card is open', () async {
      final model = _Big('First.');
      final c = _controller(model, _text('The trace of a matrix.'));
      await c.show(const CardAction(SelectionHelp.explain));
      model.answer = 'Second.';
      await c.ask('And then?');
      expect(model.prompts.last.history.map((t) => t.text), ['Explain', 'First.']);
      expect(model.prompts.last.user, allOf(contains('And then?'), contains('The trace of a matrix.')));
      expect(c.answer.said, [(question: 'And then?', answer: 'Second.')]);
      expect(c.said.map((s) => s.answer), ['First.', 'Second.']);
      await c.show(const CardAction(SelectionHelp.simplify));
      final asked = model.prompts.length;
      await c.show(const CardAction(SelectionHelp.explain));
      expect(model.prompts, hasLength(asked), reason: 'it was got already');
    });

    test('a quiz asks, marks what was typed and asks something else', () async {
      final model = _Big('What is the trace?');
      final c = _controller(model, _text('The trace of a matrix.'));
      await c.show(const CardAction(SelectionHelp.quiz));
      expect(c.answer.awaiting, isTrue);
      model.answer = 'Right: it is.';
      await c.ask('The sum of the diagonal');
      expect(model.prompts.last.user, allOf(contains('What is the trace?'), contains('The sum of the diagonal')));
      expect(c.answer.awaiting, isFalse);
      model.answer = 'Another?';
      await c.nextQuestion();
      expect(model.prompts.last.user, contains('What is the trace?'));
    });

    test('a card gets a suggested question and another one; without a model the field is empty', () async {
      final model = _Big('What is it?');
      final c = _controller(model, _text('The answer'));
      await c.showCardMaker();
      expect((c.question, c.back), ('What is it?', 'The answer'));
      model.answer = 'And this?';
      await c.suggest();
      expect(c.question, 'And this?');
      final none = SelectionCardController(ai: null, reading: _text('The answer'), host: const SelectionCardHost());
      await none.showCardMaker();
      expect((none.question, none.back), ('', 'The answer'));
    });

    test('an own action sends its request with the passage', () async {
      final model = _Big('done');
      final ai = AiService(providers: [model]);
      await ai.setOwnActions(const [OwnAction(id: '1', name: 'Mnemonic', prompt: 'Make a mnemonic.')]);
      final c = SelectionCardController(ai: ai, reading: _text('Red orange yellow'), host: const SelectionCardHost());
      await c.show(c.actions.more.last);
      expect(model.prompts.single.user, allOf(startsWith('Make a mnemonic.'), contains('Red orange yellow')));
    });

    test('what was said is taken into the chat, not while it is busy', () {
      final chat = AssistantChat(ai: AiService(providers: [FakeModel()]), index: () async => DocumentIndex([]));
      addTearDown(chat.dispose);
      expect(chat.adopt(question: 'Explain', answer: 'So.', quote: _text('words'), drew: {'n'}), isTrue);
      expect([for (final m in chat.messages) (m.fromUser, m.text)], [(true, 'Explain'), (false, 'So.')]);
      expect(chat.messages.first.quote?.quote, 'words');
      expect(chat.messages.last.drew, {'n'});
    });
  });

  test('the card stands beside the selection and stays on the screen at every edge', () {
    const area = Size(1200, 800);
    for (final selection in [
      const Rect.fromLTWH(10, 10, 200, 40),
      const Rect.fromLTWH(1000, 10, 190, 40),
      const Rect.fromLTWH(10, 750, 200, 40),
      const Rect.fromLTWH(1000, 750, 190, 40),
      const Rect.fromLTWH(200, 300, 800, 40),
      const Rect.fromLTWH(0, 0, 1200, 800),
    ]) {
      final at = placeSelectionCard(selection, area);
      expect(at.left, greaterThanOrEqualTo(0), reason: '$selection');
      expect(at.left + at.width, lessThanOrEqualTo(area.width), reason: '$selection');
      final top = at.top ?? area.height - at.bottom! - at.maxHeight;
      expect(top, greaterThanOrEqualTo(0), reason: '$selection');
      expect(top + at.maxHeight, lessThanOrEqualTo(area.height), reason: '$selection');
    }
    final right = placeSelectionCard(const Rect.fromLTWH(100, 100, 200, 40), area);
    expect(right.left, greaterThan(300));
    final left = placeSelectionCard(const Rect.fromLTWH(900, 100, 200, 40), area);
    expect(left.left + left.width, lessThan(900));
    final below = placeSelectionCard(const Rect.fromLTWH(200, 100, 800, 40), area);
    expect(below.top, greaterThan(140));
  });

  testWidgets('320 px wide with text twice as large: nothing overflows', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = _controller(_Big('A long enough answer to wrap over a few lines of the card.'), _ink('2x + 3 = 7'));
    addTearDown(c.dispose);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)), child: child!),
      home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: ConstrainedBox(constraints: const BoxConstraints(maxHeight: 420), child: SelectionCard(controller: c, sheet: true, onClose: () {})))),
    ));
    await tester.runAsync(() => c.show(const CardAction(SelectionHelp.explain)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('selection-card-close')), findsOneWidget);
  });

  testWidgets('own actions are made and removed in the settings', (tester) async {
    final ai = AiService(providers: [FakeModel()]);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: OwnActionsSettings(ai: ai))));
    await tester.tap(find.byKey(const ValueKey('own-action-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('own-action-name')), 'Mnemonic');
    await tester.enterText(find.byKey(const ValueKey('own-action-prompt')), 'Make one.');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('own-action-save')));
    await tester.pumpAndSettle();
    expect([for (final a in ai.ownActions) (a.name, a.prompt)], [('Mnemonic', 'Make one.')]);
    expect(OwnAction.decode(OwnAction.encode(ai.ownActions)).single.name, 'Mnemonic');
    await tester.tap(find.byKey(ValueKey('own-action-delete-${ai.ownActions.single.id}')));
    await tester.pumpAndSettle();
    expect(ai.ownActions, isEmpty);
  });

  group('in the editor', () {
    late NoteRepository repo;
    late String id;
    late _Big model;

    Future<void> open(WidgetTester tester, {double width = 1600}) async {
      tester.view.physicalSize = Size(width, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        repo = NoteRepository(db);
        await repo.settings.set('index_handwriting', '0');
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        note.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(100, 100), initialText: 'The cat sat on the mat.')];
        await repo.saveNote(note);
      });
      model = _Big('It is about a cat.');
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [model]))));
      await settleEditor(tester);
    }

    Future<void> select(WidgetTester tester) async {
      final page = find.byKey(const ValueKey('page-0'));
      final scale = tester.getSize(page).width / 800;
      await tester.tapAt(tester.getTopLeft(page) + const Offset(150, 130) * scale, kind: PointerDeviceKind.touch);
      await tester.pumpAndSettle();
    }

    TextEditingController box(WidgetTester tester) => tester.state<EditableTextState>(find.byType(EditableText).first).widget.controller;

    testWidgets('Explain opens a card beside the box, the note stays usable and Escape closes it', (tester) async {
      await open(tester);
      await select(tester);
      await tester.tap(find.byKey(const ValueKey('selection-explain')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('selection-card')), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(tester.widget<ChatText>(find.byKey(const ValueKey('card-answer'))).text, 'It is about a cat.');
      final card = tester.getRect(find.byKey(const ValueKey('selection-card')));
      expect((Offset.zero & const Size(1600, 1400)).contains(card.topLeft) && card.right <= 1600 && card.bottom <= 1400, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('selection-card')), findsNothing);
      await closeEditor(tester);
    });

    Future<void> rewrite(WidgetTester tester) async {
      await select(tester);
      await tester.tap(find.byKey(const ValueKey('selection-explain')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('selection-card-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('card-more-rewrite')));
      await tester.pumpAndSettle();
      model.answer = 'A cat sat.';
      await tester.tap(find.byKey(const ValueKey('rewrite-shorter')));
      await tester.pumpAndSettle();
    }

    testWidgets('Replace puts the rewrite in the place of the text', (tester) async {
      await open(tester);
      await rewrite(tester);
      final field = box(tester);
      await tester.tap(find.byKey(const ValueKey('card-replace')));
      await tester.pumpAndSettle();
      expect(field.text, 'A cat sat.');
      await closeEditor(tester);
    });

    testWidgets('Replace is refused when the text changed meanwhile', (tester) async {
      await open(tester);
      await rewrite(tester);
      final field = box(tester);
      field.text = 'The dog sat on the mat.';
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('card-replace')));
      await tester.pumpAndSettle();
      expect(field.text, 'The dog sat on the mat.');
      expect(find.text('The text changed meanwhile: nothing was replaced.'), findsOneWidget);
      await closeEditor(tester);
    });

    testWidgets('Open in chat shows the assistant with what was said', (tester) async {
      await open(tester);
      await select(tester);
      await tester.tap(find.byKey(const ValueKey('selection-explain')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('card-chat')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('selection-card')), findsNothing);
      expect(find.byKey(const ValueKey('assistant-panel')), findsOneWidget);
      expect(find.byKey(const ValueKey('assistant-quote')), findsOneWidget);
      expect(find.byKey(const ValueKey('assistant-answer-1')), findsOneWidget);
      await closeEditor(tester);
    });

    testWidgets('on a phone the card is a sheet at the bottom that leaves the note usable', (tester) async {
      await open(tester, width: 500);
      await select(tester);
      await tester.tap(find.byKey(const ValueKey('selection-sheet-open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('selection-explain')));
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('selection-card'));
      expect(card, findsOneWidget);
      expect(tester.getSize(card).width, 500);
      expect(find.byKey(const ValueKey('page-0')).hitTestable(at: Alignment.topCenter), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('selection-card-close')));
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      await closeEditor(tester);
    });
  });

  group('over the written document', () {
    final text = [for (var i = 0; i < 300; i++) 'Line number $i of the old text.'].join('\n');

    Future<BlockEditorState> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late NoteRepository repo;
      late String id;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        repo = NoteRepository(db);
        await repo.settings.set('index_handwriting', '0');
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        note.documentText = text;
        await repo.saveNote(note);
      });
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [_Big('It is a line.')]))));
      await settleEditor(tester);
      await pickMode(tester, 'Document');
      await tester.pumpAndSettle();
      return tester.state<BlockEditorState>(find.byType(BlockEditor).first);
    }

    /// Selects the first word of line [line] with a held finger and asks to explain it.
    Future<TextRange> explain(WidgetTester tester, BlockEditorState written, int line) async {
      final at = text.indexOf('Line number $line of');
      await tester.longPressAt(written.screenRectOf(TextRange(start: at + 1, end: at + 2))!.center);
      await tester.pump(const Duration(milliseconds: 400));
      await tapSelectionMenu(tester, 'Explain');
      await tester.pumpAndSettle();
      return TextRange(start: at, end: at + 4);
    }

    final card = find.byKey(const ValueKey('selection-card'));

    testWidgets('the card stands beside the words, moves with the page and stays when they are scrolled away', (tester) async {
      final written = await open(tester);
      final word = await explain(tester, written, 4);
      Rect words() => written.screenRectsOf(word).single;
      expect(tester.getRect(card).left, closeTo(words().right + 12, 2));
      expect(tester.getRect(card).top, closeTo(words().top, 2));

      final page = tester.state<ScrollableState>(find.ancestor(of: find.byType(BlockEditor), matching: find.byType(Scrollable)).first).position;
      final before = tester.getRect(card).top;
      page.jumpTo(page.pixels + 60);
      await tester.pumpAndSettle();
      expect(tester.getRect(card).top, closeTo(before - 60, 2));

      final kept = tester.getRect(card);
      page.jumpTo(page.pixels + 4000);
      await tester.pumpAndSettle();
      expect(tester.getRect(card).topLeft, kept.topLeft);
      await closeEditor(tester);
    });

    testWidgets('Keep and Undo beside a change are not shown while a card is open', (tester) async {
      final written = await open(tester);
      final document = tester.widget<BlockEditor>(find.byType(BlockEditor).first).controller;
      final changes = debugAgentChanges(tester.state(find.byType(FixedPageNoteEditor)))!;
      changes.begin([document]);
      final old = document.text.indexOf('old');
      document.replaceRanges([(start: old, end: old + 3, text: 'new')]);
      changes.record('note.replaceText', [document]);
      await tester.pumpAndSettle();
      final chip = find.byKey(const ValueKey('review-chip-keep'));
      expect(chip, findsOneWidget);
      await explain(tester, written, 6);
      expect(card, findsOneWidget);
      expect(chip, findsNothing);
      await tester.tap(find.byKey(const ValueKey('selection-card-close')));
      await tester.pumpAndSettle();
      expect(chip, findsOneWidget);
      await closeEditor(tester);
    });
  });
}
