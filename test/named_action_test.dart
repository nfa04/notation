import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/extensions/extension_host.dart';

class _Api extends ExtensionApi {
  @override
  Future<String?> noteName(String id) async => const {'n1': 'Old\ndraft'}[id];
  @override
  Future<List<Map<String, Object?>>> listTasks({bool? done}) async => [{'id': 't1', 'title': 'Buy milk'}];
  @override
  Future<List<Map<String, Object?>>> listReminders() async => [{'id': 'r1', 'text': 'Water the plants'}];
  @override
  Future<List<Map<String, Object?>>> listStudyPlans() async => [{'id': 'p1', 'name': 'Biology'}];
  @override
  Future<List<Map<String, Object?>>> images() async => [{'id': 'i1', 'page': 2}];
}

void main() {
  Future<String> said(String tool, Map<String, Object?> args) async {
    final t = agentTools.firstWhere((t) => t.name == tool);
    return (await namedAction(_Api(), tool, args, t.describe(args))).summary;
  }

  test('what the person is asked to allow is called by its name, not by its id', () async {
    expect(await said('notes.trash', {'id': 'n1'}), 'Put the note "Old draft" in the trash');
    expect(await said('tasks.remove', {'id': 't1'}), 'Delete the task "Buy milk"');
    expect(await said('tasks.complete', {'id': 't1'}), 'Tick off the task "Buy milk"');
    expect(await said('reminders.remove', {'id': 'r1'}), 'Remove the reminder "Water the plants"');
    expect(await said('study.replan', {'id': 'p1'}), endsWith(': "Biology"'));
    expect(await said('images.delete', {'id': 'i1'}), 'Delete the picture (page 2)');
  });

  test('a name that is not known leaves the id, and nothing fails', () async {
    expect(await said('notes.trash', {'id': 'x'}), 'Put the note x in the trash');
    expect(await said('textBoxes.delete', {'id': 'b'}), 'Delete the text box b');
  });
}
