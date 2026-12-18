import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/mcp/mcp_notes.dart';
import 'package:notes/mcp/mcp_protocol.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late McpProtocol protocol;
  late McpProtocol bare;
  var canChange = true;
  var next = 0;

  setUp(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['notes', 'folders', 'tasks', 'note_tags']) {
      await db.delete(t);
    }
    repo = NoteRepository(db);
    canChange = true;
    final notes = McpNotes(repository: repo, tasks: TaskRepository(db), tags: TagRepository(db));
    protocol = McpProtocol(tools: () => notes.tools, canChange: () => canChange, resources: notes);
    bare = McpProtocol(tools: () => notes.tools, canChange: () => canChange);
  });

  Future<Map<String, Object?>> rpc(String method, [Map<String, Object?> params = const {}, McpProtocol? on]) async =>
      ((await (on ?? protocol).handle({'jsonrpc': '2.0', 'id': ++next, 'method': method, 'params': params}))!.body).cast<String, Object?>();

  Future<Map<String, Object?>> ok(String method, [Map<String, Object?> params = const {}]) async {
    final r = await rpc(method, params);
    expect(r['error'], isNull, reason: '$r');
    return (r['result'] as Map).cast<String, Object?>();
  }

  Map<String, Object?> err(Map<String, Object?> r) => (r['error'] as Map).cast<String, Object?>();

  Future<String> make(String title, String text) async {
    final (name, _) = ('create_note', 0);
    final r = await protocol.handle({'jsonrpc': '2.0', 'id': ++next, 'method': 'tools/call', 'params': {'name': name, 'arguments': {'title': title, 'text': text}}});
    final reply = (((r!.body['result'] as Map)['content'] as List).single as Map)['text'] as String;
    return RegExp(r'Its id is (\S+)\.').firstMatch(reply)!.group(1)!;
  }

  test('initialize announces resources and prompts only when the server has them', () async {
    final caps = (await ok('server/discover'))['capabilities'] as Map;
    expect(caps.keys, containsAll(['tools', 'resources', 'prompts']));
    expect(((await rpc('initialize', {'protocolVersion': '2025-06-18'}, bare))['result'] as Map)['capabilities'], {'tools': {'listChanged': false}});
    expect(err(await rpc('resources/list', {}, bare))['code'], -32601);
  });

  test('notes are listed as markdown resources, a page at a time, without locked notes', () async {
    final ids = [for (var i = 0; i < 53; i++) await repo.createNote(title: 'Note $i')];
    final secret = await repo.createNote(title: 'Secret');
    await repo.locks.putLock(secret, LockRow(mode: 1, salt: Uint8List(16), iterations: 1));
    final first = await ok('resources/list');
    final firstList = first['resources'] as List;
    expect(firstList, hasLength(50));
    expect(first['nextCursor'], isA<String>());
    final second = await ok('resources/list', {'cursor': first['nextCursor']});
    final all = [...firstList, ...second['resources'] as List];
    expect(all, hasLength(53));
    expect(second.containsKey('nextCursor'), isFalse);
    final one = (all.first as Map);
    expect(one['mimeType'], 'text/markdown');
    expect(one['uri'], startsWith('notation://note/'));
    expect({for (final r in all) (r as Map)['uri']}, {for (final id in ids) McpNotes.uriOf(id)});
    expect(err(await rpc('resources/list', {'cursor': 'nonsense'}))['code'], -32602);
  });

  test('a note is read with its text, locked and missing ones are refused, and it works when changes are off', () async {
    final id = await make('Maths', 'the derivative of x squared is 2x');
    canChange = false;
    final read = await ok('resources/read', {'uri': McpNotes.uriOf(id)});
    final content = (read['contents'] as List).single as Map;
    expect(content['mimeType'], 'text/markdown');
    expect(content['text'], allOf(contains('# Maths'), contains('derivative of x squared')));
    await repo.locks.putLock(id, LockRow(mode: 1, salt: Uint8List(16), iterations: 1));
    repo.locks.unlocked.add(id);
    final locked = err(await rpc('resources/read', {'uri': McpNotes.uriOf(id)}));
    expect(locked['code'], -32002);
    expect(locked['message'], contains('locked'));
    expect(err(await rpc('resources/read', {'uri': 'notation://note/nope'}))['code'], -32002);
    expect(err(await rpc('resources/read', {'uri': 'file:///etc/passwd'}))['code'], -32002);
    expect(err(await rpc('resources/read'))['code'], -32602);
  });

  test('there is a template for note addresses', () async {
    final t = ((await ok('resources/templates/list'))['resourceTemplates'] as List).single as Map;
    expect(t['uriTemplate'], 'notation://note/{id}');
  });

  test('prompts take a note, embed its text, and refuse a missing argument or a locked note', () async {
    final names = [for (final p in (await ok('prompts/list'))['prompts'] as List) (p as Map)['name']];
    expect(names, containsAll(['summarise_note', 'quiz_me_on_note', 'find_related_notes']));
    final id = await make('Biology', 'mitochondria make energy');
    final got = await ok('prompts/get', {'name': 'quiz_me_on_note', 'arguments': {'note_id': id}});
    final messages = got['messages'] as List;
    expect(messages, hasLength(2));
    expect(((messages.last as Map)['content'] as Map)['resource'], containsPair('uri', McpNotes.uriOf(id)));
    expect((((messages.last as Map)['content'] as Map)['resource'] as Map)['text'], contains('mitochondria'));
    // the address of the resource works as the argument too
    expect(err(await rpc('prompts/get', {'name': 'summarise_note', 'arguments': {}}))['code'], -32602);
    expect(err(await rpc('prompts/get', {'name': 'nope', 'arguments': {}}))['code'], -32602);
    await repo.locks.putLock(id, LockRow(mode: 1, salt: Uint8List(16), iterations: 1));
    expect(err(await rpc('prompts/get', {'name': 'summarise_note', 'arguments': {'note_id': McpNotes.uriOf(id)}}))['message'], contains('locked'));
  });
}
