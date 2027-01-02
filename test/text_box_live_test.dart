import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/rich_text_controller.dart';
import 'package:notes/markdown/live_markdown.dart';
import 'package:notes/markdown/markdown_view.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/assistant_panel.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The spans of [span] whose text is exactly [text] (the style they are drawn in, merged with their parents').
TextStyle? styleOf(InlineSpan span, String text) {
  TextStyle? found;
  span.visitChildren((s) {
    if (s is TextSpan && s.text == text) found = s.style;
    return true;
  });
  return found;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('a text box is written in live Markdown: styled as it is typed, stored as Markdown, undone', (tester) async {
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
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'a', position: const Offset(100, 200), initialText: 'first')];
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();

    // at rest the box is read through the live renderer
    expect(find.byType(LiveMarkdownView), findsOneWidget);
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(origin + const Offset(130, 215));
    await tester.pumpAndSettle();
    // being edited it is a text field of the same live controller (no raw text, no preview)
    final field = find.byWidgetPredicate((w) => w is EditableText && w.controller is LiveMarkdownController);
    expect(field, findsOneWidget);
    final controller = tester.widget<EditableText>(field).controller;
    expect(controller, isA<LiveMarkdownController>());

    await tester.enterText(field, '# Title\nsome **bold** word');
    await tester.pump(const Duration(milliseconds: 600)); // (the undo history takes a step now and then)
    // the stored text is the Markdown, as typed
    expect(controller.text, '# Title\nsome **bold** word');
    // and it is drawn styled at once: the heading big and bold, the word bold
    final span = controller.buildTextSpan(context: tester.element(field), withComposing: false);
    final title = styleOf(span, 'Title');
    expect(title?.fontWeight, FontWeight.bold);
    expect(title?.fontSize ?? 0, greaterThan(16));
    expect(styleOf(span, 'bold')?.fontWeight, FontWeight.bold);

    // undo takes the typing back
    await tester.enterText(field, '# Title\nsome **bold** word, and more words');
    await tester.pump(const Duration(milliseconds: 600));
    Actions.invoke(tester.element(find.descendant(of: field, matching: find.byType(Focus)).first), const UndoTextIntent(SelectionChangedCause.keyboard)); // (what Ctrl+Z and the menu's Undo send)
    await tester.pump();
    expect(tester.widget<EditableText>(field).controller.text, '# Title\nsome **bold** word');

    // saved as it is
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
    final saved = (await tester.runAsync(() => repo.loadNote(id)))!;
    expect(saved.textBoxes[0]!.single.text, startsWith('# Title\nsome **bold** word'));
  });

  testWidgets('MarkdownView is the live renderer, read only', (tester) async {
    final c = RichInlineTextController()..text = '# Head\n\nsome **bold** and a [link](note:1)\n\n- one\n- two';
    String? opened;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: MarkdownView(controller: c, fontSize: 16, onLink: (l) => opened = l))));
    expect(find.byType(LiveMarkdownView), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
    final plain = tester.widgetList<RichText>(find.byType(RichText)).map((r) => r.text.toPlainText()).join('\n');
    expect(plain, isNot(contains('#'))); // (no marks: it is only read)
    expect(plain, isNot(contains('**')));
    final head = tester.widgetList<RichText>(find.byType(RichText)).map((r) => styleOf(r.text, 'Head')).whereType<TextStyle>().single;
    expect(head.fontWeight, FontWeight.bold);
    await tester.tap(find.byKey(const ValueKey('link-note:1')));
    expect(opened, 'note:1');
    // an assistant's answer (a former user of it) goes through it too
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ChatText('An **answer**', color: Colors.black))));
    expect(find.byType(LiveMarkdownView), findsOneWidget);
  });
}
