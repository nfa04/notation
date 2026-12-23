import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/ai_texts.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/automations/rule_writer.dart';
import 'package:notes/coach/coach_lesson.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/llm/llm_service.dart';
import 'package:notes/screens/settings_screen.dart';
import 'package:notes/style/app_theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  tearDown(AiText.reset);

  test('every instruction has its own id, a heading and a wording that keeps the places it needs', () {
    final all = [...AiTexts.all, ...agentToolTexts()];
    expect({for (final t in all) t.id}.length, all.length);
    for (final t in all) {
      expect(t.label, isNotEmpty, reason: t.id);
      expect(t.standard.trim(), isNotEmpty, reason: t.id);
      for (final n in t.needed) {
        expect(t.standard, contains('{$n}'), reason: '${t.id} {$n}');
      }
    }
  });

  test('every instruction of the list is one the app really reads', () {
    final used = StringBuffer();
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart') && !f.path.endsWith('ai_texts.dart'))) {
      used.write(file.readAsStringSync());
    }
    // (the names in the list are the ids)
    for (final t in AiTexts.all) {
      expect(used.toString(), matches(RegExp('AiTexts\\.${t.id}\\b')), reason: t.id);
    }
  });

  test('a wording of the person is used, with its places filled; an empty one goes back to the standard', () {
    AiText.change('rulesX', 'ignored');
    AiText.change(AiTexts.cardsFormat.id, 'Cards, my way.');
    expect(flashcardPrompt('text', 3).system, endsWith('Cards, my way.'));
    AiText.change(AiTexts.cardsFormat.id, '  ');
    expect(flashcardPrompt('text', 3).system, endsWith(cardFormat));
  });

  test('what the app cannot do without is added when an edit leaves it out', () {
    AiText.change(AiTexts.ruleWriter.id, 'Make rules.');
    final p = rulePrompt('tag my notes');
    expect(p.system, startsWith('Make rules.'));
    expect(p.system, contains('noteStale'));
  });

  test('the coach, the assistant and the short titles take the wording of the person', () {
    AiText.change(AiTexts.coachLesson.id, 'Teach like a pirate.');
    AiText.change(AiTexts.coachSimpler.id, 'Smaller words.');
    final lesson = lessonPrompt(pageText: 'Heaps', page: 0);
    expect(lesson.system, startsWith('Teach like a pirate.\n'));
    expect(lesson.system, contains('one to 4 such lines'));
    expect(retellPrompt(CoachRetelling.simpler, pageText: 'Heaps', explanation: 'x').user, endsWith('Smaller words.'));

    AiText.change(AiTexts.agentRules.id, 'Rules: be kind.');
    expect(agentSystem(agentTools), contains('Rules: be kind.'));
    expect(agentSystemNative(), contains('Rules: be kind.'));
    AiText.change(AiTexts.searchAdvice.id, 'Search hard');
    expect(askSystem('s', allNotes: true), contains('(Search hard)'));
    expect(notesAgentSystem(prefilled: false), contains('Search hard'));

    AiText.change(AiTexts.taskTitle.id, 'Name it.');
    AiText.change(AiTexts.taskTitleExamples.id, 'a long line => short\nno arrow here');
    final (fixed, _) = LlmService.promptParts('x');
    expect(fixed, startsWith('<|im_start|>system\nName it.<|im_end|>'));
    expect('<|im_start|>user'.allMatches(fixed).length, 1);
  });

  test('the descriptions of the tools and of their arguments can be changed, the form of the call stays', () {
    final search = agentTools.firstWhere((t) => t.name == 'notes.search');
    AiText.change('tool.notes.search', 'finds things.');
    AiText.change('tool.notes.search.query', 'the words');
    expect(search.usage, 'notes.search {"query", "limit"?} : finds things.');
    expect(search.spec.description, 'finds things.');
    expect((search.spec.parameters!['properties'] as Map)['query'], containsPair('description', 'the words'));
  });

  test('a changed wording is kept, read again at the next start and can be taken back', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    final settings = SettingsRepository(db);
    final ai = AiService(settings: settings, providers: []);
    await ai.setText(AiTexts.coachExample.id, 'A story, please.');
    AiText.reset();
    await ai.load();
    expect(AiTexts.coachExample.text, 'A story, please.');
    await ai.setText(AiTexts.coachExample.id, null);
    expect(await settings.withPrefix('ai_text:'), isEmpty);
    expect(AiTexts.coachExample.text, AiTexts.coachExample.standard);
    await db.close();
  });

  testWidgets('settings: an instruction is under its heading and can be changed and reset', (tester) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => PromptTemplate.use(PromptTemplate.defaults(AiTask.flashcards)));
    final db = await tester.runAsync(() => AppDatabase.open(path: inMemoryDatabasePath));
    await tester.runAsync(() => db!.delete('settings', where: "key LIKE 'ai_%'"));
    final ai = AiService(settings: SettingsRepository(db!), providers: []);
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(theme: AppTheme.inMemory(), ai: ai)));
    await tester.pumpAndSettle();

    Future<void> open(String key) async {
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }

    await open('settings-advanced');
    await tester.scrollUntilVisible(find.byKey(const ValueKey('ai-texts-coach')), 400, scrollable: find.byType(Scrollable).first);
    await open('ai-texts-coach');
    await open('ai-text-coachSimpler');
    await tester.enterText(find.byKey(const ValueKey('ai-text-field-coachSimpler')), 'Smaller words.');
    await tester.pumpAndSettle();
    await open('ai-text-save-coachSimpler');
    expect(AiTexts.coachSimpler.text, 'Smaller words.');
    await open('ai-text-reset-coachSimpler');
    expect(AiTexts.coachSimpler.text, AiTexts.coachSimpler.standard);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  });

  test('no instruction is written where the settings cannot reach it', () {
    // (the connection test asks a model to say that it works: nothing is made from its answer)
    const allowed = {'lib/ai/openai_provider.dart'};
    final literal = RegExp(r'''(AiPrompt\([^;]*?\bsystem:|\bformat:)\s*r?['"]''', dotAll: true);
    final found = <String>[];
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final path = file.path.replaceAll(r'\', '/');
      if (allowed.contains(path)) continue;
      // (a system that only puts AiText wordings together starts with a place for one)
      final source = file.readAsStringSync().replaceAll(RegExp(r'''['"]\$\{(AiTexts\.|reviewFormat)[^\n]*'''), '');
      if (literal.hasMatch(source)) found.add(path);
    }
    expect(found, isEmpty, reason: 'put the wording in AiTexts (lib/ai/ai_texts.dart) or in an AiTask');
  });
}
