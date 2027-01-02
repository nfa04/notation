import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/extension_manifest.dart';

/// Answers with [replies], one a request, and keeps which tools it was given.
class _Model extends ChangeNotifier implements TextModelProvider, ContextSized, ToolCalling {
  _Model(this.replies);
  final List<AiToolReply> replies;
  final prompts = <AiPrompt>[];
  final given = <Set<String>>[];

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
  Future<AiToolReply> completeWithTools(AiPrompt prompt, List<AiToolSpec> tools, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    prompts.add(prompt);
    given.add({for (final t in tools) t.name});
    return replies.isEmpty ? const AiToolReply('Done.') : replies.removeAt(0);
  }
}

class _Api extends ExtensionApi {
  final did = <String>[];

  @override
  Future<Map<String, Object?>> note() async => {'title': 'Cells', 'text': 'A cell is small.'};
  @override
  Future<List<Map<String, Object?>>> listReminders() async => [{'id': 'r1', 'text': 'Water the plants', 'at': '2030-01-02T18:00', 'repeat': 'once'}];
  @override
  Future<void> updateReminder(String id, {String? text, String? at, String? repeat}) async => did.add('move $id $at');
  @override
  Future<void> removeReminder(String id) async => did.add('unremind $id');
  @override
  Future<void> addTags(List<String> tags) async => did.add('tag ${tags.join(',')}');
  @override
  Future<String> addReminder(String text, String at, {String repeat = 'once', bool aboutNote = false}) async {
    did.add('remind $text $at');
    return 'r';
  }

  @override
  Future<String?> noteName(String id) async => const {'id-old': 'Old draft', 'id-cells': 'Cells'}[id];
  @override
  Future<void> trashNote(String id) async => did.add('trash $id');
  @override
  Future<void> restoreNote(String id) async => did.add('restore $id');

  @override
  Future<List<Map<String, Object?>>> searchNotes(String query, {int limit = 10}) async => [{'id': 'h', 'title': 'French Revolution', 'text': 'The king was executed in 1793.'}];

  @override
  Future<List<Map<String, Object?>>> listTasks({bool? done}) async => [{'id': 't', 'title': 'Buy milk', 'due': null, 'done': false}];

  @override
  Future<void> favoriteNote(String id, bool on) async => did.add('star $id $on');
  @override
  Future<void> moveNoteTo(String id, String? folder) async => did.add('move $id');
  @override
  Future<void> tagNote(String id, List<String> tags) async => did.add('tag $id');
  @override
  Future<List<Map<String, Object?>>> listNotes({String? folder, int limit = 20}) async => [{'id': 'a', 'title': 'Cell biology'}, {'id': 'b', 'title': 'Biology exercises'}];

  @override
  Future<void> addTask(String title, {String? due}) async => did.add('task $title');
}

AiToolReply _c(String name, [Map<String, Object?> args = const {}]) => AiToolReply('', [AiToolCall('1', name.replaceAll('.', '_'), args)]);

(AssistantChat, _Api, _Model) _chat(List<AiToolReply> replies) {
  final model = _Model(replies), api = _Api();
  final chat = AssistantChat(
    ai: AiService(providers: [model]),
    index: () async => DocumentIndex(chunkText('Page 1', 0, 'A cell is small.')),
    agent: NoteAgent(api: api),
    openNote: 'open',
    granted: const {ExtensionPermission.remindersManage, ExtensionPermission.tasks, ExtensionPermission.tasksManage, ExtensionPermission.noteWrite, ExtensionPermission.calendarManage, ExtensionPermission.notesManage, ExtensionPermission.notesDelete},
  );
  return (chat, api, model);
}

void main() {
  test('what the request names is at hand from the first round; the rest stays in its group', () async {
    final (chat, api, model) = _chat([_c('reminders.add', {'text': 'Lab coat', 'at': '2030-01-02T08:00'})]);
    await chat.ask('Remind me tomorrow at 8 to bring my lab coat.');
    expect(model.given.first, contains('reminders_add'));
    expect(model.given.last, isNot(contains('pages_delete')));
    expect(model.given.last, isNot(contains('clipboard_write')), reason: 'using it does not open the whole group');
    expect(api.did, ['remind Lab coat 2030-01-02T08:00']);
  });

  test('a task is not taken for the reminder that was asked for', () async {
    final (chat, api, _) = _chat([
      _c('tasks.add', {'title': 'Lab coat', 'due': '2030-01-02'}),
      _c('reminders.add', {'text': 'Lab coat', 'at': '2030-01-02T08:00'}),
    ]);
    await chat.ask('Remind me tomorrow at 8 to bring my lab coat.');
    expect(api.did, ['remind Lab coat 2030-01-02T08:00']);
  });

  test('of two things, the one that was forgotten is done after all', () async {
    final (chat, api, model) = _chat([
      _c('note.addTags', {'tags': ['exam']}),
      const AiToolReply('Done.'),
      _c('reminders.add', {'text': 'Go through it', 'at': '2030-01-04T17:00'}),
      const AiToolReply('The note is tagged and the reminder is set.'),
    ]);
    await chat.ask('Tag this note with exam, and remind me on Friday at 5 pm to go through it.');
    expect(api.did, hasLength(2));
    expect(model.prompts[2].user, contains('reminders.add'));
    expect(chat.messages.last.text, 'The note is tagged and the reminder is set.');
  });

  test('a question about the own tasks and calendar has the tools that read them', () async {
    final (chat, _, model) = _chat([const AiToolReply('Nothing.')]);
    await chat.ask('What is in my calendar tomorrow?');
    expect(model.given.first, contains('calendar_events'));
    final (other, _, plain) = _chat([const AiToolReply('Small.')]);
    await other.ask('What is a cell?');
    expect(plain.given.first, isNot(contains('calendar_events')));
  });

  test('a task goes to the tasks of the app, not twice', () async {
    final (chat, api, _) = _chat([
      _c('note.insertText', {'text': '- [ ] buy pens', 'at': 'end'}),
      _c('tasks.add', {'title': 'buy pens'}),
      _c('note.insertText', {'text': '- [ ] buy pens', 'at': 'end'}),
    ]);
    await chat.ask('Add a task to buy pens.');
    expect(api.did, ['task buy pens']);
    expect(chat.messages.last.steps.where((s) => s.state == AgentStepState.done), hasLength(1));
  });

  test('"bring it back" is the note that was put away, and the step says its name', () async {
    final (chat, api, model) = _chat([
      _c('notes.trash', {'id': 'id-old'}),
      const AiToolReply('It is in the trash.'),
      _c('notes.restore', {'id': 'id-cells'}),
      _c('notes.restore', {'id': 'id-old'}),
      const AiToolReply('It is back.'),
    ]);
    await chat.ask('Delete my note called Old draft.');
    expect(chat.messages.last.steps.single.action.summary, 'Put the note "Old draft" in the trash');
    await chat.ask('Oh no, I still need it. Bring it back.');
    expect(model.prompts.last.history.map((t) => t.text).join(), contains('(id id-old)'));
    expect(api.did, ['trash id-old', 'restore id-old']);
  });

  test('a question about another note is not answered before it was looked for', () async {
    final (chat, _, model) = _chat([
      const AiToolReply('This note does not mention a king.'),
      _c('notes.search', {'query': 'French Revolution king'}),
      const AiToolReply('The king was executed in 1793.'),
    ]);
    final asked = chat.ask('What does my note about the French Revolution say about the king?');
    for (var i = 0; i < 40 && chat.messages.lastOrNull?.steps.any((s) => s.state == AgentStepState.asking) != true; i++) {
      await pumpEventQueue();
    }
    // (other notes are read only when the person says so)
    expect(chat.messages.last.steps.single.permission, ExtensionPermission.notesReadAll);
    chat.decide(AgentChoice.once);
    await asked;
    expect(model.prompts.first.user, contains('notes.search'));
    expect(model.given.first, containsAll(['notes_search', 'notes_read', 'notes_list']));
    expect(chat.messages.last.text, 'The king was executed in 1793.');
    expect(model.prompts, hasLength(3));
  });

  test('asked twice at most: what was answered then stands', () async {
    final (chat, _, model) = _chat([const AiToolReply('I cannot tell.'), const AiToolReply('There is no such note.')]);
    await chat.ask('Which of my notes mention a year?');
    expect(chat.messages.last.text, 'There is no such note.');
    expect(model.prompts, hasLength(2));
  });

  test('a day nobody named is not made up for a task', () async {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final (chat, api, _) = _chat([_c('tasks.add', {'title': 'Print the sheet', 'due': today}), _c('tasks.add', {'title': 'Print the sheet'}), const AiToolReply('Added.')]);
    await chat.ask('Add a task to print the sheet.');
    expect(api.did, ['task Print the sheet']);
  });

  test('a task that is not there is not added to be ticked off', () async {
    final (chat, api, _) = _chat([_c('tasks.add', {'title': 'Auto waschen'}), _c('tasks.list'), const AiToolReply('Diese Aufgabe gibt es nicht.')]);
    await chat.ask('Hak die Aufgabe "Auto waschen" ab.');
    expect(api.did, isEmpty);
    expect(chat.messages.last.text, 'Diese Aufgabe gibt es nicht.');
  });

  test('a chat that may change nothing is not told of tools it does not have', () async {
    final (chat, _, model) = _chat([const AiToolReply('This note does not mention a king.')]);
    chat.mayEdit = false;
    await chat.ask('What does my note about the French Revolution say about the king?');
    expect(model.prompts, hasLength(1));
    expect(model.prompts.single.user, isNot(contains('notes.search')));
  });

  test('all notes of a kind: it is not left at the ones that were at hand', () async {
    final (chat, api, model) = _chat([
      _c('notes.tag', {'id': 'a', 'tags': ['biology']}),
      const AiToolReply('The note is tagged.'),
      _c('notes.list'),
      _c('notes.tag', {'id': 'b', 'tags': ['biology']}),
      const AiToolReply('Both notes are tagged.'),
    ]);
    await _allowing(chat, () => chat.ask('Tag all my notes about biology with biology.'));
    expect(api.did, ['tag a', 'tag b']);
    expect(chat.messages.last.text, 'Both notes are tagged.');
    expect(model.prompts[2].user, contains('notes.list'));
  });

  test('a search tells which words no note has, and to try the language of the notes', () async {
    final (chat, _, model) = _chat([
      _c('notes.search', {'query': 'French bees'}),
      const AiToolReply('Nothing about bees.'),
    ]);
    await _allowing(chat, () => chat.ask('Which of my notes is about French bees?'));
    expect('${model.prompts[1].history.map((t) => t.text)} ${model.prompts[1].user}', allOf(contains('None of these has: bees.'), contains('"Cell biology"')));
  });

  test('a question is not answered with "Done." or a piece of JSON after a look', () async {
    for (final said in const ['Done.', '', '{"id":"h"}']) {
      final (chat, _, model) = _chat([_c('notes.search', {'query': 'year'}), AiToolReply(said), const AiToolReply('The French Revolution note: 1793.')]);
      await _allowing(chat, () => chat.ask('Which of my notes mention a year, and which years?'));
      expect(chat.messages.last.text, 'The French Revolution note: 1793.', reason: said);
      expect(model.replies, isEmpty);
    }
  });

  test('a task is added without asking for a day, and named so that it can be read later', () async {
    final (chat, api, _) = _chat([
      const AiToolReply('When would you like this to be due?'),
      _c('tasks.add', {'title': 'Draw an animal cell'}),
      const AiToolReply('Added, without a day.'),
      const AiToolReply('At pH 2.'),
      _c('tasks.add', {'title': 'learn that'}),
      _c('tasks.add', {'title': 'Learn that pepsin works at pH 2'}),
      const AiToolReply('Added.'),
    ]);
    await _allowing(chat, () => chat.ask('Make a task of exercise 4.'));
    await _allowing(chat, () => chat.ask('At which pH does pepsin work?'));
    await _allowing(chat, () => chat.ask('Add a task to learn that.'));
    expect(api.did, ['task Draw an animal cell', 'task Learn that pepsin works at pH 2']);
  });

  test('another note is named: the open one is not tagged for it', () async {
    final (chat, api, _) = _chat([
      _c('note.addTags', {'tags': ['exam']}),
      _c('notes.tag', {'id': 'h', 'tags': ['exam']}),
      const AiToolReply('Tagged.'),
    ]);
    await _allowing(chat, () => chat.ask('Tag my note about the French Revolution with exam.'));
    expect(api.did, ['tag h']);
  });

  test('a reminder that is moved is changed and never taken away', () async {
    final (chat, api, _) = _chat([
      _c('reminders.remove', {'id': 'r1'}),
      _c('reminders.update', {'id': 'r1', 'at': '2030-01-02T20:00'}),
      const AiToolReply('Moved.'),
      _c('reminders.remove', {'id': 'r2'}),
      const AiToolReply('Cancelled.'),
    ]);
    await _allowing(chat, () => chat.ask('Move the reminder about the plants to 8 pm.'));
    expect(api.did, ['move r1 2030-01-02T20:00']);
    await _allowing(chat, () => chat.ask('Cancel the reminder about the milk.'));
    expect(api.did.last, 'unremind r2');
  });

  test('a reminder that is moved to another hour keeps its day', () async {
    final (chat, api, model) = _chat([
      _c('reminders.list'),
      _c('reminders.update', {'id': 'r1', 'at': '2030-01-01T20:00'}),
      _c('reminders.update', {'id': 'r1', 'at': '2030-01-02T20:00'}),
      const AiToolReply('Moved.'),
    ]);
    await _allowing(chat, () => chat.ask('Move the reminder about the plants to 8 pm.'));
    expect(api.did, ['move r1 2030-01-02T20:00']);
    expect(model.replies, isEmpty);
  });

  test('two notes fit what was said: none is put in the trash before the user said which', () async {
    final (chat, api, model) = _chat([_c('notes.trash', {'id': 'b'}), _c('notes.trash', {'id': 'a'}), const AiToolReply('Which one: Biology exercises or Cell biology?'), _c('notes.trash', {'id': 'b'}), const AiToolReply('Deleted.')]);
    await _allowing(chat, () => chat.ask('Delete my biology note.'));
    expect(api.did, isEmpty);
    expect(model.prompts[1].history.map((t) => t.text).join() + model.prompts[1].user, contains('"Biology exercises", "Cell biology"'));
    await _allowing(chat, () => chat.ask('The first one.'));
    expect(api.did, ['trash b']);
  });

  test('three tasks were asked for and one was made: the others are made too, also when the answer ends with a question', () async {
    final (chat, api, model) = _chat([
      _c('tasks.add', {'title': 'Read chapter 4'}),
      const AiToolReply('I added the tasks. Would you like a day for the lab sheet?'),
      _c('tasks.add', {'title': 'Print the lab sheet'}),
      _c('tasks.add', {'title': 'Email Mr Keller'}),
      const AiToolReply('All three are on your list.'),
    ]);
    await _allowing(chat, () => chat.ask('Add three tasks: read chapter 4, print the lab sheet, and email Mr Keller.'));
    expect(model.prompts[2].user, allOf(contains('only 1 was made'), contains('Read chapter 4')));
    expect(api.did, hasLength(3));
  });

  test('the other note was meant: what was done for the wrong one is named, with its id', () async {
    final (chat, _, model) = _chat([_c('notes.favorite', {'id': 'a'}), const AiToolReply('It has a star now.'), _c('notes.list'), const AiToolReply('Done.')]);
    await _allowing(chat, () => chat.ask('Put a star on my note about cells.'));
    await _allowing(chat, () => chat.ask('No, I meant the one with the exercises. Take the star off the other.'));
    final told = model.prompts[2].user;
    expect(told, contains('another one was meant'));
    expect(told, contains('notes.favorite {"id":"a"}'));
  });

  test('what was made in this answer is not made twice, and something put off is not added anew', () async {
    final (chat, api, _) = _chat([
      _c('tasks.add', {'title': 'Buy pens', 'due': '2030-01-02'}),
      _c('tasks.add', {'due': '2030-01-02', 'title': 'buy pens'}),
      const AiToolReply('It is on your list.'),
    ]);
    await _allowing(chat, () => chat.ask('Add a task to buy pens on 2 January 2030.'));
    expect(api.did, ['task Buy pens']);
    final (ill, other, model) = _chat([_c('tasks.add', {'title': 'Milk', 'due': '2030-01-02'}), _c('tasks.list'), const AiToolReply('Done.'), const AiToolReply('Done.')]);
    await _allowing(ill, () => ill.ask('Push the milk back by a week.'));
    expect(other.did, isEmpty);
    expect(model.prompts[1].user + model.prompts[1].history.map((t) => t.text).join(), contains('there already'));
  });

  test('a due day that nobody named is asked about once', () async {
    final (chat, api, _) = _chat([_c('tasks.add', {'title': 'Draw a cell', 'due': '2030-01-09'}), _c('tasks.add', {'title': 'Draw a cell'}), const AiToolReply('It is on your list.')]);
    await _allowing(chat, () => chat.ask('Make a task of exercise four.'));
    expect(api.did, ['task Draw a cell']);
    expect(chat.messages.last.steps.where((s) => s.tool?.name == 'tasks.add' && s.state == AgentStepState.done).single.args['due'], isNull);
  });

  test('the task that is to get a new name is pointed out in the list', () async {
    final (chat, _, model) = _chat([_c('tasks.list'), const AiToolReply('Which one?')]);
    await _allowing(chat, () => chat.ask('Call the task to buy milk "Buy oat milk".'));
    expect(model.prompts[1].history.map((t) => t.text).join() + model.prompts[1].user, contains('The user speaks of "Buy milk", id'));
  });

  test('a task that is not there is not written into the note as ticked off', () async {
    final (chat, api, model) = _chat([_c('note.insertText', {'text': '- [x] Auto waschen'}), _c('tasks.list'), const AiToolReply('There is no such task; the nearest is "Buy milk".')]);
    await _allowing(chat, () => chat.ask('Hak die Aufgabe "Auto waschen" ab.'));
    expect(api.did, isEmpty);
    expect(model.prompts[1].user + model.prompts[1].history.map((t) => t.text).join(), contains('tasks.list'));
  });

  test('what was to be done for all notes is done for each of them in both ways', () async {
    final (chat, api, model) = _chat([
      _c('notes.list'),
      _c('notes.move', {'id': 'a', 'folder': 'School'}),
      _c('notes.tag', {'id': 'a', 'tags': ['biology']}),
      _c('notes.move', {'id': 'b', 'folder': 'School'}),
      const AiToolReply('Done.'),
      _c('notes.tag', {'id': 'b', 'tags': ['biology']}),
      const AiToolReply('Both notes are in School and tagged.'),
    ]);
    await _allowing(chat, () => chat.ask('Put all my notes about biology into the School folder and tag them with biology.'));
    expect(model.prompts[5].user, allOf(contains('notes.tag, id b'), isNot(contains('id a'))));
    expect(api.did, contains('tag b'));
  });

  test('a model that says there is no text box, or asks for the exam date, is sent to look first', () async {
    final (chat, _, model) = _chat([const AiToolReply('There is no text box on page 3 to remove.'), const AiToolReply('There is none.')]);
    await chat.ask('Remove the text box on page 3.');
    expect(model.prompts[1].user, contains('textBoxes.list'));
    final (plan, _, other) = _chat([const AiToolReply('I need the exam date. When is the exam?'), const AiToolReply('You have no such plan.')]);
    await plan.ask('I missed the last sessions. Plan the sessions of my biology study plan again.');
    expect(other.prompts[1].user, contains('study.list'));
  });

  test('a day the user never gave is left out when the model insists on it, unless they spoke of today', () async {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    var (chat, api, _) = _chat([_c('tasks.add', {'title': 'Print the sheet', 'due': today}), _c('tasks.add', {'title': 'Print the sheet', 'due': today}), const AiToolReply('Added.')]);
    await _allowing(chat, () => chat.ask('Add a task: print the lab sheet.'));
    Object? due() => chat.messages.last.steps.lastWhere((s) => s.tool?.name == 'tasks.add' && s.state == AgentStepState.done).args['due'];
    expect((api.did.length, due()), (1, null));
    (chat, api, _) = _chat([const AiToolReply('Fine.'), _c('tasks.add', {'title': 'Print the sheet', 'due': today}), _c('tasks.add', {'title': 'Print the sheet', 'due': today}), const AiToolReply('Added.')]);
    await _allowing(chat, () => chat.ask('I want to get some things done today.'));
    await _allowing(chat, () => chat.ask('Add a task: print the lab sheet.'));
    expect((api.did.length, due()), (1, today));
  });

  test('wanted back right after it was deleted: the model is told which note', () async {
    final (chat, api, model) = _chat([_c('notes.trash', {'id': 'id-old'}), const AiToolReply('Deleted.'), _c('notes.restore', {'id': 'id-old'}), const AiToolReply('It is back.')]);
    await _allowing(chat, () => chat.ask('Delete my note called Old draft.'));
    await _allowing(chat, () => chat.ask('Oh no, I still need it. Bring it back.'));
    expect(model.prompts[2].user, contains('(id id-old)'));
    expect(api.did, ['trash id-old', 'restore id-old']);
  });
}

/// Does [what] and allows every card on the way.
Future<void> _allowing(AssistantChat chat, Future<void> Function() what) async {
  var over = false;
  final done = what().whenComplete(() => over = true);
  for (var i = 0; i < 400 && !over; i++) {
    await pumpEventQueue();
    if (chat.messages.lastOrNull?.steps.any((s) => s.state == AgentStepState.asking) ?? false) chat.decide(AgentChoice.once);
  }
  await done;
}
