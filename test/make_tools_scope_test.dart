import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/chat_scope.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/study_makers.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/extension_manifest.dart';

import 'note_sorting_test.dart' show FakeEmbedder;
import 'support/temp_dir.dart';

class _Model extends ChangeNotifier implements TextModelProvider, ContextSized, ToolCalling {
  final calls = [const AiToolCall('1', 'quiz_make', {})];

  @override
  int get contextChars => 48000;
  @override
  String get id => 'fake';
  @override
  String get label => 'Fake';
  @override
  String get description => '';
  @override
  ProviderState get state => ProviderState.ready;
  @override
  String? get reason => null;
  @override
  Future<void> prepare() async {}
  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async => 'Done.';
  @override
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async =>
      calls.isEmpty ? const AiToolReply('Done.') : AiToolReply('', [calls.removeAt(0)]);
}

class _Makers implements StudyMakers {
  final calls = <MakerCall>[];

  @override
  Future<Made> make(MakerCall call, {AiCancel? cancel, void Function(String progress)? onProgress}) async {
    calls.add(call);
    return Made(kind: MadeKind.quiz, noteIds: call.noteIds, text: 'Done.');
  }

  @override
  Future<bool> undo(Made made) async => true;

  @override
  Future<Set<String>> readable(Set<String> noteIds) async => noteIds;
}

class _Api extends ExtensionApi {}

void main() {
  setUpAll(AppDatabase.initFfi);

  test('in a chat over all notes, without names the sources are all notes that are not locked', () async {
    final dir = await Directory.systemTemp.createTemp('maketools');
    final db = await AppDatabase.open(path: '${dir.path}/notes.db');
    addTearDown(() async {
      await db.close();
      await deleteTree(dir);
    });
    final repo = NoteRepository(db);
    final embedder = FakeEmbedder();
    final knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    final biology = await repo.createNote(title: 'Biology'), law = await repo.createNote(title: 'Law'), secret = await repo.createNote(title: 'Diary');
    await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [secret]);
    final makers = _Makers();
    final chat = AssistantChat(
      ai: AiService(providers: [_Model()]),
      knowledge: knowledge,
      scoping: ScopeSource(repo, knowledge, const ScopeItem(ScopeKind.all)),
      agent: NoteAgent(api: _Api(), tools: const []),
      makers: makers,
      granted: const {ExtensionPermission.notesReadAll},
    );
    addTearDown(chat.dispose);
    await chat.ask('Make a quiz of my notes');
    expect(makers.calls.single.noteIds, {biology, law});
  });
}
