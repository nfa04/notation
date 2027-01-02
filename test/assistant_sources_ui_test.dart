import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/chat_scope.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/selection_reading.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/course.dart';
import 'package:notes/screens/assistant_panel.dart';
import 'package:notes/screens/folder_view.dart';

import 'note_sorting_test.dart' show FakeEmbedder;
import 'support/fake_model.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late NoteKnowledge knowledge;
  late String folder, biology, law;

  Future<void> library(WidgetTester tester) => tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('sourcesui');
        addTearDown(() => deleteTree(dir));
        final db = await AppDatabase.open(path: '${dir.path}/notes.db');
        repo = NoteRepository(db);
        final embedder = FakeEmbedder();
        knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
        Future<String> make(String title, String text) async {
          final id = await repo.createNote(title: title);
          final n = (await repo.loadNote(id))!;
          n.textBoxes[0] = [TextBoxWidgetModel(id: title, position: const Offset(10, 10), initialText: text)];
          await repo.saveNote(n);
          return id;
        }

        folder = await repo.createFolder('Science');
        biology = await make('Biology', 'Mitochondria make the energy of a cell.');
        law = await make('Contract law', 'A cell of a prison needs no consideration.');
        await repo.moveNote(biology, folder);
      }).then((_) {});

  void screen(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// Lets the database answer until [done].
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<AssistantChat> panel(WidgetTester tester, FakeModel model, {List<SelectionReading>? cards, List<SelectionReading>? links}) async {
    final ai = AiService(providers: [model]);
    final chat = AssistantChat(ai: ai, knowledge: knowledge, scoping: ScopeSource(repo, knowledge, const ScopeItem(ScopeKind.all)));
    addTearDown(chat.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AssistantPanel(ai: ai, chat: chat, flashcards: false, onAnswerCards: cards?.add, onAnswerLink: links?.add))));
    await tester.pumpAndSettle();
    return chat;
  }

  testWidgets('words selected in an answer have the actions of every selection', (tester) async {
    screen(tester, const Size(900, 1000));
    await library(tester);
    final model = FakeModel('Mitochondria are where the energy comes from.');
    final cards = <SelectionReading>[], links = <SelectionReading>[];
    final chat = await panel(tester, model, cards: cards, links: links);
    await tester.runAsync(() => chat.ask('Where does the energy of a cell come from?'));
    await tester.pumpAndSettle();

    List<ContextMenuButtonItem> menu() => tester.widget<ChatText>(find.byKey(const ValueKey('assistant-text-1'))).menu!('where the energy', () {});
    expect([for (final i in menu()) i.label], ['Ask about this', 'Explain', 'Make cards', 'Link to...', 'Copy as text']);
    ContextMenuButtonItem item(String label) => menu().firstWhere((i) => i.label == label);

    item('Make cards').onPressed!();
    item('Link to...').onPressed!();
    expect((cards.single.kind, cards.single.quote, links.single.quote), (SelectionKind.answer, 'where the energy', 'where the energy'));

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    item('Copy as text').onPressed!();
    await tester.pump();
    expect(copied, 'where the energy');

    item('Ask about this').onPressed!();
    await tester.pump();
    expect(find.byKey(const ValueKey('assistant-quote')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('assistant-quote-remove')));
    await tester.pump();

    final asked = model.prompts.length;
    item('Explain').onPressed!();
    await settle(tester, () => model.prompts.length > asked && !chat.busy);
    final sent = '${model.prompts.last.system}\n${model.prompts.last.user}';
    expect(sent, allOf(contains('where the energy'), contains('Explain this')));
  });

  testWidgets('the sources are chips that are switched, added and taken away, 44 dp on a phone', (tester) async {
    screen(tester, const Size(400, 800));
    await library(tester);
    final chat = await panel(tester, FakeModel('ok'));
    final all = find.byKey(const ValueKey('assistant-scope-all-'));
    final add = find.byKey(const ValueKey('assistant-scope-add'));
    final note = find.byKey(ValueKey('assistant-scope-note-$law'));

    Future<void> addSource() async {
      await tester.tap(add);
      final choice = find.byKey(ValueKey('scope-choice-note-$law'));
      await settle(tester, () => choice.evaluate().isNotEmpty);
      await tester.ensureVisible(choice);
      await tester.tap(choice);
      await tester.pumpAndSettle();
    }

    await addSource();
    expect([for (final i in chat.scope!.items) (i.kind, i.on)], [(ScopeKind.all, false), (ScopeKind.note, true)]);
    for (final target in [all, note, add]) {
      expect(tester.getSize(target).height, greaterThanOrEqualTo(44));
    }
    expect(tester.getSize(add).width, greaterThanOrEqualTo(44));

    await tester.tap(note);
    await tester.pumpAndSettle();
    expect(chat.scope!.items.last.on, isFalse);
    await tester.tap(note);
    await tester.pumpAndSettle();
    expect(chat.scope!.items.last.on, isTrue);

    await tester.tap(find.descendant(of: note, matching: find.byTooltip('Remove this source')));
    await tester.pumpAndSettle();
    expect(note, findsNothing);
    // (the one the conversation started with stays)
    expect(find.descendant(of: all, matching: find.byTooltip('Remove this source')), findsNothing);
  });

  testWidgets('the source chips are reached and switched with the keyboard', (tester) async {
    screen(tester, const Size(900, 1000));
    await library(tester);
    final chat = await panel(tester, FakeModel('ok'));
    final all = find.byKey(const ValueKey('assistant-scope-all-'));

    /// Tabs until what has the focus is inside [target].
    Future<bool> tabTo(Finder target) async {
      for (var i = 0; i < 40; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final at = FocusManager.instance.primaryFocus?.context;
        if (at != null && find.descendant(of: target, matching: find.byElementPredicate((e) => e == at), matchRoot: true).evaluate().isNotEmpty) return true;
      }
      return false;
    }

    expect(await tabTo(all), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(chat.scope!.items.single.on, isFalse);
    expect(await tabTo(find.byKey(const ValueKey('assistant-scope-add'))), isTrue);
  });

  for (final width in [400.0, 900.0]) {
    testWidgets('"Ask this course" hands on the course, ${width.round()} pixels wide', (tester) async {
      screen(tester, Size(width, 800));
      await library(tester);
      late CourseRepository courses;
      await tester.runAsync(() async {
        courses = CourseRepository(repo.settings);
        await courses.save(Course(folderId: folder));
        await courses.load();
      });
      final asked = <(String, String)>[];
      await tester.pumpWidget(MaterialApp(home: FolderView(repository: repo, onOpenNote: (_) {}, courses: courses, onAskCourse: (id, name) => asked.add((id, name)))));
      await settle(tester, () => find.text('Science').evaluate().isNotEmpty);
      await tester.tap(find.text('Science').first);
      final button = find.byKey(const ValueKey('course-ask'));
      await settle(tester, () => button.evaluate().isNotEmpty);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
      await tester.tap(button);
      expect(asked, [(folder, 'Science')]);

      // and what it starts with reads the notes of the course and no others
      final scope = ChatScope([ScopeItem(ScopeKind.course, id: folder, title: 'Science')]);
      await tester.runAsync(() async => expect(await scope.notes(repo), {biology}));
    });
  }
}
