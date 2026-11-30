import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/screens/assistant_panel.dart';

import 'support/fake_model.dart';

/// An API that only searches notes, adds events and copies.
class _Api extends ExtensionApi {
  final searches = <String>[];
  final events = <String>[];
  String? copied;
  @override
  Future<List<Map<String, Object?>>> searchNotes(String query, {int limit = 10}) async {
    searches.add(query);
    return [];
  }

  @override
  Future<void> addEvent(String title, String start, {String? end, bool allDay = false, String? calendar, String? description}) async => events.add('$title|$description');
  @override
  Future<void> copy(String text) async => copied = text;
}

/// A model in the cloud: it says so, as a service of the person's choice does.
class _CloudModel extends FakeModel implements OffDevice {
  @override
  bool get sendsOffDevice => true;
  @override
  String get destination => 'Acme Cloud';
}

String _call(String name, String args) => '<tool>{"name":"$name","args":$args}</tool>';

String _quote(String s) => '"${s.replaceAll('\n', '\\n')}"';

void main() {
  (AssistantChat, _Api, List<String>) setUp(FakeModel model) {
    final api = _Api();
    final replies = <String>[];
    model.respond = (_) => replies.removeAt(0);
    final chat = AssistantChat(ai: AiService(providers: [model]), index: () async => DocumentIndex([]), agent: NoteAgent(api: api))..acting = true;
    return (chat, api, replies);
  }

  /// Asks, and says [choice] to each question until the answer is there; how many questions there were.
  Future<int> run(AssistantChat chat, AgentChoice choice) async {
    final done = chat.ask('Go');
    var asked = 0;
    var finished = false;
    done.whenComplete(() => finished = true);
    for (var i = 0; i < 20 && !finished; i++) {
      await pumpEventQueue();
      if (chat.messages.last.steps.any((s) => s.state == AgentStepState.asking)) {
        asked++;
        chat.decide(choice);
      }
    }
    await done;
    return asked;
  }

  test('with the AI in the cloud, "for this chat" does not carry reading other notes to the next question', () async {
    final (chat, api, replies) = setUp(_CloudModel());
    replies.addAll([_call('notes.search', '{"query":"one"}'), 'First.']);
    expect(await run(chat, AgentChoice.always), 1);
    replies.addAll([_call('notes.search', '{"query":"two"}'), 'Second.']);
    expect(await run(chat, AgentChoice.deny), 1, reason: 'asked again');
    expect(api.searches, ['one'], reason: 'the second search was not allowed');
  });

  test('with the AI in the cloud, allowing once covers the rest of that question only', () async {
    final (chat, api, replies) = setUp(_CloudModel());
    replies.addAll([_call('notes.search', '{"query":"one"}'), _call('notes.search', '{"query":"two"}'), 'Done.']);
    expect(await run(chat, AgentChoice.once), 1);
    expect(api.searches, ['one', 'two']);
  });

  test('with the AI on the device, "for this chat" still carries over', () async {
    final (chat, api, replies) = setUp(FakeModel());
    replies.addAll([_call('notes.search', '{"query":"one"}'), 'First.']);
    expect(await run(chat, AgentChoice.always), 1);
    replies.addAll([_call('notes.search', '{"query":"two"}'), 'Second.']);
    expect(await run(chat, AgentChoice.deny), 0, reason: 'not asked again');
    expect(api.searches, ['one', 'two']);
  });

  testWidgets('the card of an event shows all of it, the card of the clipboard all the text, and a cloud card offers no "for this chat"', (tester) async {
    final model = _CloudModel();
    final (chat, _, replies) = setUp(model);
    final long = List.generate(60, (i) => 'line $i of text').join('\n');
    replies.addAll([
      _call('calendar.addEvent', '{"title":"Dentist","start":"2026-12-24T09:30","end":"2026-12-24T10:30","calendar":"Home","description":"Bring the insurance card and the x-rays"}'),
      _call('clipboard.write', '{"text":${_quote(long)}}'),
      _call('notes.search', '{"query":"one"}'),
      'Done.',
    ]);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AssistantPanel(ai: AiService(providers: [model]), chat: chat))));
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump();
      }
    }

    chat.ask('Go');
    await settle();
    expect(find.textContaining('Dentist'), findsWidgets);
    expect(find.textContaining('Until 2026-12-24T10:30'), findsOneWidget);
    expect(find.textContaining('Calendar: Home'), findsOneWidget);
    expect(find.textContaining('Bring the insurance card and the x-rays'), findsOneWidget);
    expect(find.byKey(const ValueKey('agent-allow-chat')), findsOneWidget);
    chat.decide(AgentChoice.once);
    await settle();
    // (the whole text is in the card, in a box that scrolls)
    expect(find.textContaining('line 59 of text', findRichText: true), findsOneWidget);
    expect(find.textContaining('line 0 of text', findRichText: true), findsOneWidget);
    chat.decide(AgentChoice.once);
    await settle();
    expect(find.byKey(const ValueKey('agent-allow-chat')), findsNothing);
    expect(find.text('Your other notes would be sent to Acme Cloud'), findsOneWidget);
    expect(find.text('Allow once'), findsOneWidget);
    chat.decide(AgentChoice.deny);
    await settle();
  });
}
