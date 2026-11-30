import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/bookmark_repository.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/reminder_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/mcp/mcp_approvals.dart';
import 'package:notes/mcp/mcp_notes.dart';
import 'package:notes/mcp/mcp_protocol.dart';
import 'package:notes/reminders/notification_sink.dart';
import 'package:notes/reminders/reminder.dart';
import 'package:notes/reminders/reminder_service.dart';
import 'package:notes/sync/calendar_access.dart';
import 'package:notes/sync/caldav_remote.dart' show CalendarInfo;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Sink implements NotificationSink {
  @override
  bool get supportsScheduling => false;
  @override
  Future<bool> init(void Function(String? payload) onTap) async => true;
  @override
  Future<bool> isPermitted() async => true;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<void> show({required int id, required String title, required String body, required String payload}) async {}
  @override
  Future<void> schedule({required int id, required DateTime at, required String title, required String body, required String payload}) async {}
  @override
  Future<void> cancelScheduled() async {}
}

/// An approver that waits for the test to answer.
class _FakeApprover implements McpApprover {
  final asked = <McpApprovalRequest>[];
  final _open = <Completer<McpDecision>>[];

  /// Answers the oldest question that is waiting.
  void answer(McpDecision d) => _open.removeAt(0).complete(d);

  @override
  Future<McpDecision> ask(McpApprovalRequest request) {
    asked.add(request);
    final c = Completer<McpDecision>();
    _open.add(c);
    return c.future;
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late NoteRepository repo;
  late TaskRepository tasks;
  late ReminderRepository reminderRepo;
  late McpNotes notes;
  late _FakeApprover approver;
  var deletions = false;
  var now = DateTime(2030, 1, 1, 12);
  var next = 0;

  McpProtocol makeProtocol({McpApprover? asks, Duration timeout = const Duration(minutes: 2)}) => McpProtocol(
        tools: () => notes.tools,
        canChange: () => true,
        approver: asks,
        allowDeletions: () => deletions,
        approvalTimeout: timeout,
        clock: () => now,
      );
  late McpProtocol protocol;

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['notes', 'folders', 'tasks', 'reminders']) {
      await db.delete(t);
    }
    repo = NoteRepository(db);
    tasks = TaskRepository(db);
    reminderRepo = ReminderRepository(db);
    notes = McpNotes(
      repository: repo,
      tasks: tasks,
      cards: CardRepository(db),
      bookmarks: BookmarkRepository(db),
      calendar: CalendarAccess(events: (from, to) async => [], writable: () async => const <CalendarInfo>[], create: (target, event) async {}),
      reminders: ReminderService(reminders: reminderRepo, tasks: tasks, sink: _Sink(), read: (k) async => null, write: (k, v) async {}),
    );
    approver = _FakeApprover();
    deletions = false;
    now = DateTime(2030, 1, 1, 12);
    protocol = makeProtocol(asks: approver);
  });

  /// An agent that says who it is, as one does with `initialize`; answers its session.
  Future<String> connect(String name, [McpProtocol? on]) async {
    final r = await (on ?? protocol).handle({
      'jsonrpc': '2.0',
      'id': ++next,
      'method': 'initialize',
      'params': {'protocolVersion': '2025-06-18', 'clientInfo': {'name': name, 'version': '1'}},
    });
    return r!.headers['Mcp-Session-Id']!;
  }

  Future<(String, bool)> call(String session, String name, [Map<String, Object?> args = const {}, McpProtocol? on]) async {
    final r = await (on ?? protocol).handle(
      {'jsonrpc': '2.0', 'id': ++next, 'method': 'tools/call', 'params': {'name': name, 'arguments': args}},
      McpHeaders(version: '2025-06-18', session: session),
    );
    final result = r!.body['result'] as Map;
    return (((result['content'] as List).single as Map)['text'] as String, result['isError'] == true);
  }

  Future<String> addTask(String title) => tasks.createTask(title);
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

  test('every tool is classified, and the destructive ones are the ones that remove or overwrite whole content', () {
    final names = notes.tools.map((t) => t.name).toSet();
    expect(mcpToolKinds.keys.toSet(), names, reason: 'a tool missing from mcpToolKinds (or one in it that is not offered)');
    for (final t in notes.tools) {
      expect(t.kind, mcpToolKinds[t.name], reason: t.name);
    }
    expect({for (final e in mcpToolKinds.entries) if (e.value == McpKind.destructive) e.key},
        {'set_note_text', 'delete_page', 'delete_text_box', 'delete_image', 'delete_folder', 'delete_task', 'remove_reminder'});
    expect(names.where((n) => n.startsWith('delete_') || n == 'set_note_text' || n == 'remove_reminder').every((n) => mcpToolKinds[n] == McpKind.destructive), isTrue);
    expect(mcpToolKinds['list_notes'], McpKind.read);
    expect(mcpToolKinds['append_to_note'], McpKind.write);
  });

  test('a destructive call waits for the person, names the agent, the tool and the target, then goes ahead on Allow once', () async {
    final id = await addTask('Buy milk');
    final session = await connect('Claude Code');
    var done = false;
    final pending = call(session, 'delete_task', {'id': id}).then((r) {
      done = true;
      return r;
    });
    await settle();
    expect(done, isFalse, reason: 'it must wait for the answer');
    expect(approver.asked, hasLength(1));
    expect(approver.asked.single.client, 'Claude Code');
    expect(approver.asked.single.tool, 'delete_task');
    expect(approver.asked.single.target, contains('Buy milk'));
    expect((await tasks.listTasks()).map((t) => t.id), contains(id), reason: 'nothing happens before the answer');
    approver.answer(McpDecision.once);
    final (text, failed) = await pending;
    expect(failed, isFalse, reason: text);
    expect(await tasks.listTasks(), isEmpty);
  });

  test('a denial is an error for the agent and nothing is deleted', () async {
    final id = await addTask('Keep me');
    final session = await connect('Claude Code');
    final pending = call(session, 'delete_task', {'id': id});
    await settle();
    approver.answer(McpDecision.deny);
    final (text, failed) = await pending;
    expect(failed, isTrue);
    expect(text, contains('did not allow'));
    expect((await tasks.listTasks()).map((t) => t.id), [id]);
    expect(await tasks.trashedTasks(), isEmpty);
  });

  test('no answer in time is a denial, and an app with no window to ask in refuses at once', () async {
    final id = await addTask('Slow');
    final quick = makeProtocol(asks: approver, timeout: const Duration(milliseconds: 40));
    final s = await connect('Claude Code', quick);
    final (text, failed) = await call(s, 'delete_task', {'id': id}, quick);
    expect(failed, isTrue);
    expect(text, contains('did not allow'));
    expect(await tasks.listTasks(), hasLength(1));

    final blind = makeProtocol();
    final t = await connect('Claude Code', blind);
    final (text2, failed2) = await call(t, 'delete_task', {'id': id}, blind);
    expect(failed2, isTrue);
    expect(text2, contains('no window'));
    expect(await tasks.listTasks(), hasLength(1));
  });

  test('"allow for this agent" covers its next destructive calls, but not another agent\'s', () async {
    final a = await addTask('One'), b = await addTask('Two'), c = await addTask('Three');
    final first = await connect('Agent A'), second = await connect('Agent B');
    final pending = call(first, 'delete_task', {'id': a});
    await settle();
    approver.answer(McpDecision.forClient);
    expect((await pending).$2, isFalse);
    expect(approver.asked, hasLength(1));

    expect((await call(first, 'delete_task', {'id': b})).$2, isFalse, reason: 'the same agent is not asked again');
    expect(approver.asked, hasLength(1));

    final other = call(second, 'delete_task', {'id': c});
    await settle();
    expect(approver.asked, hasLength(2), reason: 'another agent is asked');
    expect(approver.asked.last.client, 'Agent B');
    approver.answer(McpDecision.deny);
    expect((await other).$2, isTrue);
    expect(await tasks.listTasks(), hasLength(1));

    // disconnecting (the server stopped, the token changed) takes the permission away
    protocol.disconnectAll();
    final again = await connect('Agent A');
    final last = call(again, 'delete_task', {'id': c});
    await settle();
    expect(approver.asked, hasLength(3));
    approver.answer(McpDecision.once);
    await last;
  });

  test('"Allow deletions without asking" skips the approver; the other kinds never ask', () async {
    final id = await addTask('Gone');
    final session = await connect('Claude Code');
    expect((await call(session, 'add_task', {'title': 'New'})).$2, isFalse);
    expect((await call(session, 'list_tasks')).$2, isFalse);
    expect(approver.asked, isEmpty);
    deletions = true;
    expect((await call(session, 'delete_task', {'id': id})).$2, isFalse);
    expect(approver.asked, isEmpty);
    expect((await tasks.listTasks()).map((t) => t.title), ['New']);
  });

  test('destructive calls are limited to 5 a minute for each agent: the 6th is told to slow down, another agent is not', () async {
    deletions = true;
    final ids = [for (var i = 0; i < 8; i++) await addTask('T$i')];
    final session = await connect('Claude Code'), other = await connect('Other');
    for (var i = 0; i < 5; i++) {
      expect((await call(session, 'delete_task', {'id': ids[i]})).$2, isFalse, reason: 'call ${i + 1}');
    }
    final (text, failed) = await call(session, 'delete_task', {'id': ids[5]});
    expect(failed, isTrue);
    expect(text, contains('Slow down'));
    expect(await tasks.listTasks(), hasLength(3));
    expect((await call(other, 'delete_task', {'id': ids[5]})).$2, isFalse);
    now = now.add(const Duration(minutes: 1));
    expect((await call(session, 'delete_task', {'id': ids[6]})).$2, isFalse, reason: 'a minute later the bucket has filled again');
  });

  test('writes are limited to 30 a minute', () async {
    final session = await connect('Claude Code');
    for (var i = 0; i < 30; i++) {
      expect((await call(session, 'add_task', {'title': 'T$i'})).$2, isFalse, reason: 'call ${i + 1}');
    }
    final (text, failed) = await call(session, 'add_task', {'title': 'too many'});
    expect(failed, isTrue);
    expect(text, contains('Slow down'));
    expect((await call(session, 'list_tasks')).$2, isFalse, reason: 'reading is not limited');
  });

  test('a deleted task or reminder is hidden, can be restored, and is purged after 30 days', () async {
    deletions = true;
    final session = await connect('Claude Code');
    final task = await addTask('Trash me');
    final reminder = await reminderRepo.add(kind: ReminderKind.custom, title: 'Ring me', at: DateTime(2099, 1, 1, 9));

    expect((await call(session, 'delete_task', {'id': task})).$2, isFalse);
    expect((await call(session, 'remove_reminder', {'id': reminder})).$2, isFalse);
    expect(await tasks.listTasks(), isEmpty);
    expect(await reminderRepo.all(), isEmpty);
    expect((await call(session, 'list_tasks')).$1, isNot(contains('Trash me')));
    expect((await call(session, 'list_reminders')).$1, isNot(contains('Ring me')));
    expect((await tasks.trashedTasks()).single.title, 'Trash me');
    expect((await reminderRepo.trashed()).single.title, 'Ring me');
    expect(await tasks.listForSync(), isEmpty, reason: 'a task in the trash is not offered to the server');

    // restorable
    await tasks.restoreTask(task);
    await reminderRepo.restore(reminder);
    expect((await tasks.listTasks()).single.title, 'Trash me');
    expect((await reminderRepo.all()).single.title, 'Ring me');

    // not purged while young, purged after 30 days
    await tasks.trashTask(task);
    await reminderRepo.trash(reminder);
    expect(await tasks.purgeTrashed(now: DateTime.now().add(const Duration(days: 29))), 0);
    expect(await reminderRepo.purgeTrashed(now: DateTime.now().add(const Duration(days: 29))), 0);
    expect(await tasks.trashedTasks(), hasLength(1));
    expect(await tasks.purgeTrashed(now: DateTime.now().add(const Duration(days: 31))), 1);
    expect(await reminderRepo.purgeTrashed(now: DateTime.now().add(const Duration(days: 31))), 1);
    expect(await tasks.trashedTasks(), isEmpty);
    expect(await reminderRepo.trashed(), isEmpty);
    expect(await db.query('tasks'), isEmpty);
    expect(await db.query('reminders'), isEmpty);
  });
}
