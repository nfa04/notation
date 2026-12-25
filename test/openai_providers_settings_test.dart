import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/screens/advanced_section.dart';
import 'package:notes/screens/openai_providers_settings.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

void main() {
  testWidgets('adding, switching, editing and deleting services in the settings', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = OpenAiProvider(secret: _Secret(), transport: (_, _, _, _) => const Stream.empty());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: OpenAiProvidersSection(provider: p)))));

    expect(find.text('Set up a service to use it.'), findsOneWidget);

    // add one from a preset
    await tester.tap(find.byKey(const ValueKey('openai-add-service')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('openai-preset-Ollama')));
    await tester.pump();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('openai-name'))).controller!.text, 'Ollama');
    // Save waits for a model
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('openai-save'))).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('openai-model')), 'llama3.2');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('openai-save')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(p.profiles.length, 1, reason: 'the empty first service is filled in');
    expect((p.config.baseUrl, p.config.model, p.activeProfile.title), ('http://localhost:11434/v1', 'llama3.2', 'Ollama'));

    // a second one
    await tester.tap(find.byKey(const ValueKey('openai-add-service')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('openai-preset-Groq')));
    await tester.enterText(find.byKey(const ValueKey('openai-model')), 'llama-3.3');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('openai-save')));
    await tester.pumpAndSettle();
    expect((p.profiles.length, p.activeProfile.title), (2, 'Groq'));

    // switch back to the first by tapping it
    await tester.tap(find.byKey(ValueKey('openai-service-${OpenAiProvider.firstProfileId}')));
    await tester.pump();
    expect(p.activeProfile.id, OpenAiProvider.firstProfileId);

    // edit the second one without making it the one in use
    final second = p.profiles.last;
    await tester.tap(find.byKey(ValueKey('openai-edit-${second.id}')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('openai-key')), 'sk-x');
    await tester.tap(find.byKey(const ValueKey('openai-save')));
    await tester.pumpAndSettle();
    expect((p.keyOf(second.id), p.activeProfile.id), ('sk-x', OpenAiProvider.firstProfileId));

    // deleting asks twice
    await tester.tap(find.byKey(ValueKey('openai-edit-${second.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('openai-delete')));
    await tester.pump();
    expect(p.profiles.length, 2);
    await tester.tap(find.byKey(const ValueKey('openai-delete')));
    await tester.pumpAndSettle();
    expect(p.profiles.length, 1);
  });

  testWidgets('the pause between requests is an advanced setting: in the dialog only while advanced settings are shown', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = OpenAiProvider(secret: _Secret(), transport: (_, _, _, _) => const Stream.empty());
    await tester.pumpWidget(MaterialApp(home: AdvancedScope(settings: null, child: Scaffold(body: SingleChildScrollView(child: OpenAiProvidersSection(provider: p))))));
    await tester.tap(find.byKey(const ValueKey('openai-add-service')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('openai-pause')), findsNothing);
    expect(find.byType(ExpansionTile), findsNothing, reason: 'nothing to unfold');
    Navigator.of(tester.element(find.byType(AlertDialog))).pop();
    await tester.pumpAndSettle();

    // (outside the settings page's switch, as in the section on its own above: shown)
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: OpenAiProvidersSection(provider: p)))));
    await tester.tap(find.byKey(const ValueKey('openai-add-service')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('openai-pause')), findsOneWidget);
  });

  testWidgets('the context size is filled by the model picker, follows the model and is saved', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = OpenAiProvider(
      secret: _Secret(),
      transport: (_, _, _, _) => const Stream.empty(),
      get: (_, _) async => '{"data": [{"id": "big/model", "context_length": 131072}, {"id": "silent/model"}]}',
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: OpenAiProvidersSection(provider: p)))));
    String size() => tester.widget<TextField>(find.byKey(const ValueKey('openai-context'))).controller!.text;
    Future<void> pick(String model) async {
      await tester.tap(find.byKey(const ValueKey('openai-choose-model')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, model));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byKey(const ValueKey('openai-add-service')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('openai-preset-OpenRouter')));
    await tester.pump();
    await pick('big/model');
    expect(size(), '131072');
    await pick('silent/model');
    expect(size(), '', reason: 'filled in for the other model');
    await pick('big/model');
    await tester.tap(find.byKey(const ValueKey('openai-save')));
    await tester.pumpAndSettle();
    expect(p.config.contextTokens, 131072);

    await tester.tap(find.byKey(ValueKey('openai-edit-${p.activeProfile.id}')));
    await tester.pumpAndSettle();
    expect(size(), '131072');
    await tester.enterText(find.byKey(const ValueKey('openai-model')), 'typed/model');
    await tester.pump();
    expect(size(), '');
    await tester.ensureVisible(find.byKey(const ValueKey('openai-context')));
    await tester.enterText(find.byKey(const ValueKey('openai-context')), '16000');
    await tester.tap(find.byKey(const ValueKey('openai-save')));
    await tester.pumpAndSettle();
    expect((p.config.model, p.config.contextTokens), ('typed/model', 16000));
  });
}
