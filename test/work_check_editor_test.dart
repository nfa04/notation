import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'ink_prefetch_test.dart' show FakeReader, word;
import 'support/fake_model.dart';

/// A model that takes tools: only such a one is given them for a question that asks for no change.
class _Tools extends FakeModel implements ToolCalling {
  final replies = <AiToolReply>[];
  final tools = <List<String>>[];

  @override
  int get contextChars => 48000;

  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> specs, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    tools.add([for (final s in specs) s.name]);
    return replies.removeAt(0);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('asked to, the assistant checks the work: a mark for each line, in place of the badge of the maths check', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const lines = {'a': r'2x + 3 = 11', 'b': r'2x = 8', 'c': r'x = 5'};
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = NoteRepository(db);
      await repo.settings.set('index_handwriting', '0');
      await repo.settings.set('pdf_handwriting_text', '0');
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      var y = 300.0;
      note.strokes[0] = [for (final name in lines.keys) ...word(name, 300, y += 30)];
      await repo.saveNote(note);
    });
    final model = _Tools()
      ..replies.addAll(const [
        AiToolReply('', [AiToolCall('1', 'work_check', {})]),
        AiToolReply('The mistake is in line 3.'),
        AiToolReply('What did you take from both sides?'),
      ]);
    await tester.pumpWidget(MaterialApp(
      home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, ai: AiService(providers: [model]), math: FakeReader((s) => lines[s.first.id[0]]!), inkIdle: const Duration(milliseconds: 40)),
    ));
    await settleEditor(tester);
    await letRead(tester, 900);
    expect(find.byKey(const ValueKey('math-mark-wrong')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('assistant-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('assistant-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'Check my work on this page');
    await tester.tap(find.byKey(const ValueKey('assistant-send')));
    await letRead(tester, 900);

    expect(find.byKey(const ValueKey('work-mark-2-right'), skipOffstage: false), findsOneWidget);
    expect(find.byKey(const ValueKey('work-mark-3-wrong'), skipOffstage: false), findsOneWidget);
    expect(find.byKey(const ValueKey('math-mark-wrong')), findsNothing, reason: 'only one of the two marks a line');
    // (what the check found went back to the model as the result of its call)
    expect([for (final t in model.prompts.last.history) t.text].join(), contains('Line 3: wrong'));
    // (the check the model asked for shows its list with the answer)
    expect(find.byKey(const ValueKey('work-result'), skipOffstage: false), findsOneWidget);

    // "Ask the tutor" on the mark switches the tutor on and asks about that line with what was found
    await tester.tap(find.byKey(const ValueKey('assistant-close')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('work-mark-3-wrong')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('work-ask')));
    await letRead(tester, 900);
    expect(tester.widget<Switch>(find.byKey(const ValueKey('assistant-tutor'))).value, isTrue);
    expect(model.tools.last, contains('tutor_ask'));
    expect(model.prompts.last.user, allOf(contains('Why is line 3 of my work wrong?'), contains('x = 5')));
    await closeEditor(tester);
  });
}
