import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/llm/llm_service.dart';
import 'package:notes/llm/model_memory.dart';
import 'package:notes/llm/model_registry.dart';

void main() {
  test('ModelRegistry tracks entries, installed subset, diskBytes, and unloadAll', () async {
    final unloaded = <String>[];
    final memory = ModelMemoryCoordinator(usable: () async => 4096);
    final registry = ModelRegistry(
      memory: memory,
      entries: [
        ModelEntry(
          id: 'chat',
          displayName: 'Chat model',
          isInstalled: () => true,
          diskBytes: () => 1000,
          estimatedMemoryBytes: () => 1300,
          unload: () async {
            unloaded.add('chat');
          },
        ),
        ModelEntry(
          id: 'speech',
          displayName: 'Speech model',
          isInstalled: () => false,
          diskBytes: () => 500,
          estimatedMemoryBytes: () => 650,
          unload: () async {
            throw StateError('boom');
          },
        ),
        ModelEntry(
          id: 'embed',
          displayName: 'Sentence model',
          isInstalled: () => true,
          diskBytes: () => 250,
          estimatedMemoryBytes: () => 325,
          unload: () async {
            unloaded.add('embed');
          },
        ),
      ],
    );

    expect(registry.memory, same(memory));
    expect(registry.entries.length, 3);
    expect(registry.installed.map((e) => e.id).toList(), ['chat', 'embed']);
    expect(registry.totalDiskBytes(), 1250);

    await registry.unloadAll();
    expect(unloaded, ['chat', 'embed']);
  });

  test('LlmService uses fallbackTitle when dedicated title model is not installed and validates with acceptTitle', () async {
    final tmp = await Directory.systemTemp.createTemp('llm_fallback_test');
    addTearDown(() => tmp.delete(recursive: true));

    final prompts = <String>[];
    final llm = LlmService(
      modelDirectory: () async => tmp,
      fallbackTitle: (input) async {
        prompts.add(input);
        return '"Linear algebra lecture notes"';
      },
    );
    await llm.load();
    expect(llm.installed, isFalse);

    final title = await llm.shortTitle('Linear algebra lecture notes about eigenvalues and vectors');
    expect(title, 'Linear algebra lecture notes');
    expect(prompts.length, 1);

    // Rejects hallucinated title unrelated to input via acceptTitle.
    final badLlm = LlmService(
      modelDirectory: () async => tmp,
      fallbackTitle: (_) async => 'Completely unrelated cooking recipe',
    );
    await badLlm.load();
    expect(await badLlm.shortTitle('Quantum mechanics wave equation derivation'), isNull);

    // Short <=3-word inputs skip fallback.
    final skipped = <String>[];
    final shortLlm = LlmService(
      modelDirectory: () async => tmp,
      fallbackTitle: (input) async {
        skipped.add(input);
        return input;
      },
    );
    await shortLlm.load();
    expect(await shortLlm.shortTitle('Buy milk now'), isNull);
    expect(skipped, isEmpty);

    // Without fallbackTitle returns null.
    final noneLlm = LlmService(modelDirectory: () async => tmp);
    await noneLlm.load();
    expect(await noneLlm.shortTitle('Linear algebra lecture notes about eigenvalues'), isNull);
  });
}
